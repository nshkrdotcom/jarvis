defmodule Jarvis.Core.WorldModel.OlderHistory do
  @moduledoc "Durable, independent reverse traversal of verified first-parent history. Never rewinds the live frontier."
  alias Jarvis.{Contract, Observation}
  alias Jarvis.Core.WorldModel.Knowledge

  def valid?(ledger) do
    is_map(ledger["checkout_older"]) and
      Enum.all?(ledger["checkout_older"], fn {project, cursor} ->
        Map.has_key?(ledger["projects"], project) and valid_cursor?(cursor)
      end)
  end

  defp valid_cursor?(row) do
    valid_position?(row) and row["offset"] >= 0 and
      if row["state"] == "pending" do
        valid_cursor_fields?(row)
      else
        is_nil(row["next"]) and row["offset"] == 0 and is_nil(row["paths"])
      end
  end

  def forgotten, do: cursor("forgotten", nil, nil)

  defp cursor(state, child, next),
    do: %{"state" => state, "child" => child, "next" => next, "offset" => 0, "paths" => nil}

  # A previously cleared legacy profile can have a frontier but no original
  # row at that frontier. Treat that as a deletion boundary, not a bootstrap.
  def position(ledger, project) do
    ledger["checkout_older"][project] || derive(ledger, project)
  end

  defp derive(ledger, project) do
    frontier = ledger["checkout_frontiers"][project]

    if is_nil(frontier) do
      nil
    else
      links =
        ledger["work_samples"]
        |> Enum.filter(
          &(&1["project_id"] == project and &1["data"]["source_id"] == "checkout" and
              &1["data"]["representation"] == "git_commit")
        )
        |> Map.new(&{&1["data"]["commit"], &1["data"]["parent"]})

      if Map.has_key?(links, frontier), do: walk(links, frontier, %{}), else: forgotten()
    end
  end

  defp walk(links, child, seen) do
    if Map.has_key?(seen, child) do
      forgotten()
    else
      walk_parent(links, child, seen)
    end
  end

  def remember(ledger) do
    Enum.reduce(Map.keys(ledger["checkout_frontiers"]), ledger, fn project, acc ->
      case position(acc, project) do
        nil -> acc
        row -> put_in(acc, ["checkout_older", project], row)
      end
    end)
  end

  # Existing immutable pages may have been reached via a different earlier
  # bootstrap. Reuse their exact admitted position, not duplicate evidence.
  def admit(ledger, project, frontier, child, sample, source, now) do
    coverage = sample["coverage"]
    current = position(ledger, project)

    cond do
      ledger["checkout_frontiers"][project] != frontier or
          ledger["checkout_progress"][project] != nil ->
        {:error, :checkout_frontier_changed}

      not match?(%{"state" => "pending"}, current) ->
        {:error, :older_history_not_pending}

      stale_backfill?(current, child, sample, coverage) ->
        {:error, :older_history_changed}

      current["paths"] != nil and current["paths"] != coverage["paths"] ->
        {:error, :older_history_changed}

      true ->
        record_sample(ledger, project, source, sample, coverage, now, current)
    end
  end

  def advance(current, sample) do
    coverage = sample["coverage"]

    if coverage["remaining"] > 0 do
      %{
        current
        | "offset" => coverage["offset"] + coverage["examined"],
          "paths" => coverage["paths"]
      }
    else
      if is_nil(sample["parent"]),
        do: cursor("complete", sample["commit"], nil),
        else: cursor("pending", sample["commit"], sample["parent"])
    end
  end

  # The old traversal may now be on another chain. Re-derive from the new
  # frontier, but never reopen an explicit forgetting boundary.
  def reconcile(ledger, project) do
    case ledger["checkout_older"][project] do
      %{"state" => state} when state in ["forgotten", "complete"] -> ledger
      _ -> update_in(ledger, ["checkout_older"], &Map.delete(&1, project))
    end
  end

  defp valid_cursor_fields?(row) do
    Observation.revision?(row["child"]) and Observation.revision?(row["next"]) and
      row["child"] != row["next"] and
      ((row["offset"] == 0 and is_nil(row["paths"])) or
         (is_integer(row["paths"]) and row["paths"] <= 1_000_000 and
            row["offset"] > 0 and row["offset"] < row["paths"]))
  end

  defp walk_parent(links, child, seen) do
    case Map.fetch(links, child) do
      {:ok, nil} ->
        cursor("complete", child, nil)

      {:ok, parent} ->
        if Map.has_key?(links, parent),
          do: walk(links, parent, Map.put(seen, child, true)),
          else: cursor("pending", child, parent)

      :error ->
        forgotten()
    end
  end

  defp record_sample(ledger, project, source, sample, coverage, now, current) do
    existing =
      Enum.find(ledger["work_samples"], fn row ->
        row["project_id"] == project and row["data"]["source_id"] == source and
          row["data"]["representation"] == "git_commit" and
          row["data"]["commit"] == sample["commit"] and
          get_in(row, ["data", "coverage", "offset"]) == coverage["offset"]
      end)

    result =
      cond do
        is_nil(existing) ->
          Knowledge.record_checkout_work(ledger, project, sample, source, now)

        existing["data"]["parent"] == sample["parent"] and
            existing["data"]["coverage"] == coverage ->
          {:ok, ledger}

        true ->
          {:error, :older_history_changed}
      end

    with {:ok, next} <- result do
      {:ok, put_in(next, ["checkout_older", project], advance(current, sample))}
    end
  end

  defp valid_position?(row) do
    Contract.keys?(row, ~w(state child next offset paths)) and
      row["state"] in ~w(pending complete forgotten) and
      (is_nil(row["child"]) or Observation.revision?(row["child"])) and
      (is_nil(row["next"]) or Observation.revision?(row["next"])) and
      is_integer(row["offset"])
  end

  defp stale_backfill?(current, child, sample, coverage) do
    current["child"] != child or current["next"] != sample["commit"] or
      current["offset"] != coverage["offset"]
  end
end
