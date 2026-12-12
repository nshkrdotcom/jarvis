defmodule Jarvis.Core.WorldModel.Archive do
  @moduledoc "Lossless cold history selection. The store owns the atomic movement, not a rolling deletion policy."
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.{CheckoutWorkspace, Knowledge, OlderHistory}
  @high 384
  @low 256
  @batch 128

  def normalize(ledger) do
    ledger
    |> Map.put_new("archive_counts", %{})
    |> Map.put_new("archive_refs", %{})
    |> Map.put_new("memory_corrections", %{})
  end

  def valid?(ledger) do
    valid_archive_counts?(ledger) and
      map_size(ledger["archive_refs"]) <= Knowledge.interpretation_capacity() * 6 and
      Enum.all?(ledger["archive_refs"], fn {id, project} ->
        Contract.id?(id) and Map.has_key?(ledger["archive_counts"], project)
      end) and
      Enum.all?(ledger["memory_corrections"], fn {id, row} ->
        Contract.id?(id) and Contract.keys?(row, ~w(project_id text at_ms)) and
          Map.has_key?(ledger["projects"], row["project_id"]) and
          Contract.text?(row["text"], 512) and Contract.utc_ms?(row["at_ms"])
      end)
  end

  def counts(ledger, project),
    do: Map.get(ledger["archive_counts"], project, %{"work" => 0, "interpretation" => 0})

  def forget(ledger, project) do
    ledger
    |> update_in(["archive_counts"], &Map.delete(&1, project))
    |> update_in(["archive_refs"], &Map.reject(&1, fn {_, p} -> p == project end))
    |> update_in(
      ["memory_corrections"],
      &Map.reject(&1, fn {_, row} -> row["project_id"] == project end)
    )
  end

  # Pending and retryable contexts remain hot; cold records are settled.
  # No accepted row is dropped.
  def plan(ledger, pinned \\ [], high \\ @high, low \\ @low) do
    works = ledger["work_samples"]
    records = ledger["world_knowledge"]

    if length(works) < high and map_size(records) < high do
      {refresh_refs(ledger), []}
    else
      ledger = OlderHistory.remember(ledger)
      by_anchor = records |> Map.values() |> Enum.group_by(& &1["context"]["anchor_id"])

      fragment_anchors =
        for row <- works,
            row["data"]["representation"] == "git_context",
            not Knowledge.archive_settled?(ledger, row),
            do: row["data"]["anchor_id"]

      protected = MapSet.new(pinned ++ fragment_anchors)
      active_plan_ids = JSON.encode!(Map.get(ledger, "acquisition_plans", %{}))

      targets =
        Map.new(ledger["projects"], fn {project, _} ->
          {project,
           MapSet.new([
             ledger["checkout_frontiers"][project],
             get_in(ledger, ["checkout_progress", project, "commit"])
           ])}
        end)

      latest =
        works
        |> Enum.filter(
          &(&1["data"]["representation"] in ["git_diff", "file_excerpt", "git_status"])
        )
        |> Enum.uniq_by(&{&1["project_id"], &1["record_id"]})
        |> Enum.filter(&CheckoutWorkspace.active?(ledger, &1))
        |> Enum.map(& &1["id"])
        |> MapSet.new()

      recent =
        works
        |> Enum.group_by(& &1["project_id"])
        |> Map.values()
        |> Enum.flat_map(&Enum.take(&1, 24))
        |> Enum.map(& &1["id"])
        |> MapSet.new()

      wanted = min(@batch, max(length(works) - low, map_size(records) - low))

      excluded = protected |> MapSet.union(latest) |> MapSet.union(recent)

      eligible = &eligible?(&1, ledger, by_anchor, excluded, targets, active_plan_ids)

      # Never strand a prefix or fragment of a retained immutable revision.
      # Move complete commit groups atomically; other observations are individual.
      groups =
        group_works(works)

      candidates =
        works
        |> Enum.reverse()
        |> Enum.map(fn row ->
          archive_key(row)
        end)
        |> Enum.uniq()
        |> Enum.reduce_while([], fn key, acc ->
          group = Map.fetch!(groups, key)

          select_archive_group(acc, wanted, group, eligible, key)
        end)

      ids = MapSet.new(candidates, & &1["id"])

      moved =
        Enum.flat_map(candidates, fn row ->
          associated = Map.get(by_anchor, row["id"], [])
          [{"work", row, false} | Enum.map(associated, &{"interpretation", &1, false})]
        end)

      moved_ids = for {"interpretation", row, _} <- moved, do: row["id"]

      next =
        ledger
        |> update_in(
          ["work_samples"],
          &Enum.reject(&1, fn row -> MapSet.member?(ids, row["id"]) end)
        )
        |> update_in(["world_knowledge"], &Map.drop(&1, moved_ids))

      next =
        Enum.reduce(moved, next, fn {kind, row, _}, acc ->
          add_count(acc, row["project_id"], kind, 1)
        end)

      refs =
        Enum.reduce(candidates, next["archive_refs"], fn row, acc ->
          Map.put(acc, row["id"], row["project_id"])
        end)

      next = next |> Map.put("archive_refs", refs) |> refresh_refs()
      {next, moved}
    end
  end

  def refresh_refs(ledger) do
    needed =
      ledger["world_knowledge"]
      |> Map.values()
      |> Enum.flat_map(& &1["context"]["evidence"])
      |> Enum.map(& &1["id"])
      |> MapSet.new()

    update_in(
      ledger,
      ["archive_refs"],
      &Map.filter(&1, fn {id, _} -> MapSet.member?(needed, id) end)
    )
  end

  def add_count(ledger, project, kind, delta) do
    row = counts(ledger, project)
    row = Map.update!(row, kind, &(&1 + delta))

    if Enum.sum(Map.values(row)) == 0,
      do: update_in(ledger, ["archive_counts"], &Map.delete(&1, project)),
      else: put_in(ledger, ["archive_counts", project], row)
  end

  def restore(ledger, rows) do
    # Promotion of a bounded queue entry and all its original attempts. No
    # change of IDs, timestamps, order of frozen citations or attempt budget.
    Enum.reduce(rows, ledger, fn {kind, row}, acc ->
      acc = add_count(acc, row["project_id"], kind, -1)

      case kind do
        "work" ->
          restore_work(acc, row)

        "interpretation" ->
          put_in(acc, ["world_knowledge", row["id"]], row)
      end
    end)
  end

  defp valid_archive_counts?(ledger) do
    is_map(ledger["archive_counts"]) and is_map(ledger["archive_refs"]) and
      is_map(ledger["memory_corrections"]) and
      Enum.all?(ledger["archive_counts"], fn {project, row} ->
        Map.has_key?(ledger["projects"], project) and Contract.keys?(row, ~w(work interpretation)) and
          Enum.all?(Map.values(row), &(is_integer(&1) and &1 >= 0)) and
          Enum.sum(Map.values(row)) > 0
      end)
  end

  defp select_archive_group(acc, wanted, group, eligible, key) do
    if length(acc) >= wanted do
      {:halt, acc}
    else
      if Enum.all?(group, eligible) and
           (not is_tuple(key) or Knowledge.complete_commit?(group)),
         do: {:cont, acc ++ group},
         else: {:cont, acc}
    end
  end

  defp restore_work(acc, row) do
    acc
    |> update_in(["work_samples"], fn existing ->
      [row | existing] |> Enum.sort_by(&{&1["observed_at_ms"], &1["id"]}, :desc)
    end)
    |> update_in(["archive_refs"], &Map.delete(&1, row["id"]))
  end

  defp archive_key(row) do
    if row["data"]["representation"] == "git_commit",
      do: {row["project_id"], row["data"]["commit"]},
      else: row["id"]
  end

  defp group_works(works) do
    Enum.group_by(works, fn row ->
      if row["data"]["representation"] == "git_commit",
        do: {row["project_id"], row["data"]["commit"]},
        else: row["id"]
    end)
  end

  defp archivable?(r, ledger, active_plan_ids) do
    r["context"]["purpose"] == "interpret_work" and r["status"] != "running" and
      not Map.has_key?(ledger["intent"]["corrections"], r["id"]) and
      not String.contains?(active_plan_ids, r["id"]) and
      not Knowledge.checkout_retry_pending?(r)
  end

  defp current_target?(row, targets) do
    data = row["data"]

    data["representation"] == "git_commit" and
      MapSet.member?(targets[row["project_id"]], data["commit"])
  end

  defp eligible?(row, ledger, by_anchor, excluded, targets, active_plan_ids) do
    data = row["data"]
    related = Map.get(by_anchor, row["id"], [])

    data["source_id"] == "checkout" and not MapSet.member?(excluded, row["id"]) and
      not current_target?(row, targets) and
      not Jarvis.Core.WorldModel.Investigation.protected?(ledger, row) and
      Knowledge.archive_settled?(ledger, row) and
      Enum.all?(related, &archivable?(&1, ledger, active_plan_ids))
  end
end
