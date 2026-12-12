defmodule Jarvis.Core.WorldModel.Knowledge do
  @moduledoc "Bounded durable interpretation lifecycle and material scan history. No model output grants authority."
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.{Evidence, History, Intent, Interpretation, Resources}

  @limit 1024
  @scan_limit 128
  # The row store removes the full-history snapshot byte ceiling. Keep an
  # explicit bound on the current in-VM projection until indexed paging lands.
  @work_limit 1024
  @statuses ~w(running accepted failed cancelled interrupted)

  @doc false
  def work_capacity, do: @work_limit

  @doc false
  def interpretation_capacity, do: @limit

  def normalize(ledger) do
    ledger
    |> Map.put_new("world_knowledge", %{})
    |> Map.put_new("scan_history", [])
    |> Map.put_new("work_samples", [])
    |> Map.put_new("checkout_frontiers", %{})
    |> Map.put_new("checkout_progress", %{})
    |> Map.put_new("checkout_reconciliations", %{})
    |> Map.put_new("checkout_older", %{})
    |> Jarvis.Core.WorldModel.CheckoutWorkspace.normalize()
    |> Jarvis.Core.WorldModel.Archive.normalize()
    |> Jarvis.Core.WorldModel.Investigation.normalize()
  end

  def valid?(ledger) do
    rows = ledger["world_knowledge"]
    scans = ledger["scan_history"]

    valid_knowledge?(ledger, rows, scans) and
      is_list(ledger["work_samples"]) and length(ledger["work_samples"]) <= @work_limit and
      Enum.all?(ledger["work_samples"], fn row ->
        valid_evidence?(row, "work_sample") and
          Map.has_key?(ledger["projects"], row["project_id"])
      end) and Enum.uniq_by(ledger["work_samples"], & &1["id"]) == ledger["work_samples"]
  end

  defp valid_reconciliations?(ledger) do
    is_map(ledger["checkout_reconciliations"]) and
      Enum.all?(ledger["checkout_reconciliations"], fn {project, row} ->
        Map.has_key?(ledger["projects"], project) and
          Contract.keys?(row, ~w(previous base head at_ms count)) and
          Enum.all?([row["previous"], row["base"], row["head"]], &Jarvis.Observation.revision?/1) and
          row["previous"] != row["base"] and row["previous"] != row["head"] and
          Contract.utc_ms?(row["at_ms"]) and Contract.sequence?(row["count"])
      end)
  end

  defp valid_progress?(ledger) do
    is_map(ledger["checkout_progress"]) and
      Enum.all?(ledger["checkout_progress"], fn {project, page} ->
        valid_progress_fields?(ledger, project, page) and
          is_integer(page["paths"]) and page["paths"] in 2..1_000_000 and
          is_integer(page["next"]) and page["next"] > 0 and page["next"] < page["paths"]
      end)
  end

  @doc false
  def valid_record?(id, row) do
    valid_record_fields?(row, id) and row["status"] in @statuses and
      Contract.utc_ms?(row["created_at_ms"]) and
      if(row["status"] == "running",
        do: is_nil(row["settled_at_ms"]),
        else: Contract.utc_ms?(row["settled_at_ms"])
      ) and
      (is_nil(row["reason"]) or Contract.id?(row["reason"])) and
      valid_acceptance?(row)
  end

  defp question_candidates(row) do
    row["result"]
    |> Map.get("questions", [])
    |> Enum.map(fn candidate ->
      {Contract.digest({:model_question, row["id"], candidate}), candidate}
    end)
  end

  defp valid_answers?(row) do
    answers = Map.get(row, "question_answers", %{})
    ids = Enum.map(question_candidates(row), &elem(&1, 0))

    is_map(answers) and not is_struct(answers) and map_size(answers) <= 3 and
      Enum.all?(answers, fn {id, answer} ->
        id in ids and Contract.keys?(answer, ~w(status resolution revision updated_at_ms)) and
          Contract.sequence?(answer["revision"]) and Contract.utc_ms?(answer["updated_at_ms"]) and
          valid_answer?(answer["status"], answer["resolution"])
      end)
  end

  defp valid_answer?("resolved", resolution), do: Contract.text?(resolution, 512)
  defp valid_answer?(status, nil) when status in ~w(open deferred), do: true
  defp valid_answer?(_, _), do: false

  defp candidate_questions(row) do
    Enum.map(question_candidates(row), fn {id, candidate} ->
      answer = get_in(row, ["question_answers", id])

      resolution_evidence = if answer, do: answer_evidence(row, id, answer), else: nil

      %{
        "id" => id,
        "question_id" => id,
        "kind" => "model_question",
        "basis" => "model_interpretation",
        "interpretation_id" => row["id"],
        "text" => candidate["text"],
        "evidence_ids" => candidate["evidence_ids"],
        "status" => if(answer, do: answer["status"], else: "open"),
        "resolution" => if(answer, do: answer["resolution"], else: nil),
        "resolution_basis" => if(answer, do: "user_asserted", else: nil),
        "resolution_evidence_ids" =>
          if(resolution_evidence, do: [resolution_evidence["id"]], else: []),
        "revision" => if(answer, do: answer["revision"], else: 0),
        "updated_at_ms" => if(answer, do: answer["updated_at_ms"], else: row["settled_at_ms"])
      }
    end)
  end

  defp answer_evidence(row, id, answer) do
    Evidence.new("model_question_answer", row["project_id"], id, answer["updated_at_ms"], answer)
  end

  def answer_evidence(rows) do
    for row <- rows,
        row["status"] == "accepted",
        {id, answer} <- Map.get(row, "question_answers", %{}) do
      answer_evidence(row, id, answer)
    end
  end

  def questions(ledger, project, limit) do
    ledger
    |> records(project, limit)
    |> Enum.filter(fn row ->
      row["status"] == "accepted" and not Map.has_key?(ledger["intent"]["corrections"], row["id"])
    end)
    |> Enum.flat_map(&candidate_questions/1)
    |> Enum.take(limit)
  end

  @doc "Explicit user resolution or deferral of an evidence-bound model question."
  def revise_question(ledger, project, id, expected, fields, now) do
    rows = records(ledger, project, @limit)

    found =
      Enum.find_value(rows, fn row ->
        revise_accepted_question(row, ledger, id)
      end)

    case found do
      {row, question} ->
        cond do
          not is_integer(expected) or expected != question["revision"] ->
            {:error, :stale_question_revision}

          not Contract.keys?(fields, ~w(status resolution)) or
              not valid_answer?(fields["status"], fields["resolution"]) ->
            {:error, :invalid_question_answer}

          Map.take(question, ~w(status resolution)) == fields ->
            {:ok, ledger, question}

          true ->
            answer = Map.merge(fields, %{"revision" => expected + 1, "updated_at_ms" => now})
            answers = Map.put(Map.get(row, "question_answers", %{}), id, answer)
            next = Map.put(row, "question_answers", answers)
            value = Enum.find(candidate_questions(next), &(&1["id"] == id))
            {:ok, put_in(ledger, ["world_knowledge", row["id"]], next), value}
        end

      nil ->
        {:error, :unknown_model_question}
    end
  end

  @doc false
  def valid_evidence?(row, kind) do
    Contract.keys?(row, ~w(id kind project_id record_id observed_at_ms data)) and
      row["kind"] == kind and Contract.id?(row["project_id"]) and
      Contract.id?(row["record_id"]) and Contract.utc_ms?(row["observed_at_ms"]) and
      valid_data?(kind, row["data"], row["project_id"]) and
      (kind != "work_sample" or row["record_id"] == row["data"]["resource_id"]) and
      row["id"] == Contract.digest(Map.delete(row, "id"))
  end

  defp valid_data?("project_scan", data, _project),
    do: Contract.keys?(data, ["facts"]) and Jarvis.Core.Ledger.valid_scan?(data["facts"])

  defp valid_data?("work_sample", data, _project) do
    is_map(data) and Contract.id?(data["source_id"]) and
      Jarvis.Observation.work_sample?(Map.delete(data, "source_id"))
  end

  defp valid_data?("activity_episode", data, project) do
    valid_data_fields?(data, project) and
      Contract.utc_ms?(data["ended_at_ms"]) and data["ended_at_ms"] >= data["started_at_ms"] and
      is_integer(data["duration_ms"]) and data["duration_ms"] >= 0 and
      data["reason"] in ~w(idle session_inactive workspace_changed task_changed)
  end

  defp valid_context?(%{"purpose" => "summarize_history"} = context),
    do: History.valid_summary_context?(context)

  defp valid_context?(context) do
    valid_context_fields?(context) and
      Enum.uniq_by(context["evidence"], & &1["id"]) == context["evidence"] and
      hd(context["evidence"])["id"] == context["anchor_id"] and
      (context["purpose"] != "interpret_work" or
         (hd(context["evidence"])["data"]["source_id"] == "checkout" and
            Enum.all?(context["evidence"], &(&1["data"]["source_id"] == "checkout"))) or
         Enum.all?(
           context["evidence"],
           &(&1["record_id"] == hd(context["evidence"])["record_id"])
         )) and
      valid_prior?(context) and context["id"] == Contract.digest(Map.delete(context, "id"))
  end

  defp valid_prior?(context) do
    case Map.fetch(context, "prior_interpretation") do
      :error ->
        true

      {:ok, prior} ->
        prior_supported?(context, prior) and
          is_list(prior["summary"]["evidence_ids"]) and
          Enum.at(context["evidence"], 1)["id"] in prior["summary"]["evidence_ids"] and
          Enum.all?(prior["summary"]["evidence_ids"], fn id ->
            Enum.any?(tl(context["evidence"]), &(&1["id"] == id))
          end)
    end
  end

  def episode_evidence(row) do
    Evidence.new(
      "activity_episode",
      row["project_id"],
      row["id"],
      row["ended_at_ms"],
      Map.take(row, ~w(source_id started_at_ms ended_at_ms duration_ms reason task_context))
    )
  end

  def scan_evidence(project, scan) do
    Evidence.new("project_scan", project, project, scan["scanned_at_ms"], %{
      "facts" => Map.take(scan, ~w(branch staged modified untracked conflicted))
    })
  end

  @doc "Retain only material changes, not repeated identical scans."
  def record_scan(ledger, project, scan, previous) do
    evidence = scan_evidence(project, scan)

    prior_material = Enum.find(ledger["scan_history"], &(&1["project_id"] == project))

    if previous && prior_material && scan_evidence(project, previous)["data"] == evidence["data"] do
      ledger
    else
      update_in(ledger, ["scan_history"], fn history ->
        Enum.take(Enum.uniq_by([evidence | history], & &1["id"]), @scan_limit)
      end)
    end
  end

  @doc "Admit a material trusted sample, not every repeated poll."
  def record_work(ledger, project, sample, source, now) do
    next = append_material_work(ledger, project, sample, source, now)
    update_in(next, ["work_samples"], &Enum.take(&1, @work_limit))
  end

  defp append_material_work(ledger, project, sample, source, now) do
    sample = Map.put(sample, "source_id", source)
    previous = latest_work(ledger, project, sample["resource_id"])

    # The first material observation has no previous row. Keep this value
    # boolean so the clean-epoch predicate never receives nil via strict and.
    same_material? =
      case previous do
        nil ->
          false

        row ->
          if is_binary(sample["representation"]) do
            Map.delete(row["data"], "scan") == Map.delete(sample, "scan")
          else
            row["data"] == sample
          end
      end

    if same_material? and
         not (source == "checkout" and
                sample["representation"] != "git_commit" and
                Jarvis.Core.WorldModel.CheckoutWorkspace.repeat_after_clean?(
                  ledger,
                  project,
                  previous
                )) do
      ledger
    else
      # Duplicate durable evidence identities are never inserted.
      evidence = Evidence.new("work_sample", project, sample["resource_id"], now, sample)

      if Enum.any?(ledger["work_samples"], &(&1["id"] == evidence["id"])) do
        ledger
      else
        update_in(ledger, ["work_samples"], &[evidence | &1])
      end
    end
  end

  def semantic_work?(row) do
    data = row["data"]

    data["representation"] in ~w(git_diff file_excerpt git_context) or
      (data["representation"] == "git_commit" and data["coverage"]["included"] > 0)
  end

  # Checkout evidence is longitudinal, not a disposable recent-event window.
  # Stop admission explicitly at the current bounded ledger limit rather than
  # silently destroying already retained work, even after interpretation.
  def record_checkout_work(ledger, project, sample, source, now) do
    next = append_material_work(ledger, project, sample, source, now)

    if length(next["work_samples"]) > @work_limit,
      do: {:error, :checkout_history_full},
      else: {:ok, next}
  end

  # Keep the legacy rolling window, but do not let a legacy source evict
  # independently retained checkout evidence. Reject that admission instead.
  def record_legacy_work(ledger, project, sample, source, protected_source, now) do
    next = record_work(ledger, project, sample, source, now)
    removed = ledger["work_samples"] -- next["work_samples"]

    if Enum.any?(removed, &(&1["data"]["source_id"] in ["checkout", protected_source])),
      do: {:error, :checkout_history_full},
      else: {:ok, next}
  end

  @doc "Retained coverage of the in-progress commit, or the completed frontier. Not an ancestry proof."
  def checkout_coverage(ledger, project, source, route \\ nil, now \\ 0) do
    target =
      get_in(ledger, ["checkout_progress", project, "commit"]) ||
        ledger["checkout_frontiers"][project]

    rows = commit_rows(ledger, project, source, target)
    {pages, modern, paths, examined, included, withheld} = path_coverage(rows)

    semantic = Enum.filter(pages, &semantic_work?/1)
    states = Enum.map(semantic, &checkout_page_state(ledger, &1, route, now))
    accepted = Enum.count(states, &(&1["status"] == "accepted"))

    %{
      "target" => target,
      "retained_pages" => length(pages),
      "paths" => paths,
      "contiguous_examined" => examined,
      "included_in_prefix" => included,
      "withheld_in_prefix" => withheld,
      "legacy_sampling" => rows != [] and modern == [],
      "path_coverage_complete" => is_integer(paths) and examined == paths,
      "semantic_pages" => length(semantic),
      "accepted_pages" => accepted,
      "page_states" => states,
      "complete_text" => match?([%{"data" => %{"complete" => true}}], pages)
    }
  end

  defp commit_rows(ledger, project, source, target) do
    Enum.filter(ledger["work_samples"], fn row ->
      data = row["data"]

      is_binary(target) and is_binary(source) and row["project_id"] == project and
        data["source_id"] == source and data["representation"] == "git_commit" and
        data["commit"] == target
    end)
  end

  defp path_coverage(rows) do
    # Replays can leave multiple observations of one offset. Count the newest
    # retained version only. Never add legacy sampled-path totals to page totals.
    modern = Enum.filter(rows, &is_integer(get_in(&1, ["data", "coverage", "offset"])))

    pages =
      if modern == [] do
        Enum.take(rows, 1)
      else
        modern
        |> Enum.uniq_by(&get_in(&1, ["data", "coverage", "offset"]))
        |> Enum.sort_by(&get_in(&1, ["data", "coverage", "offset"]))
      end

    counts = Enum.map(pages, & &1["data"]["coverage"])

    paths =
      case counts do
        [first | _] -> first["paths"]
        [] -> nil
      end

    # Count only a contiguous prefix. Eviction, inconsistent totals or legacy
    # sampling cannot be mistaken for complete retained path coverage.
    {examined, included, withheld} =
      if modern == [] do
        case pages do
          [%{"data" => %{"complete" => true, "coverage" => %{"included" => n, "paths" => n}}}] ->
            {n, n, 0}

          _ ->
            {nil, nil, nil}
        end
      else
        retained_prefix(counts, paths)
      end

    {pages, modern, paths, examined, included, withheld}
  end

  @doc false
  def complete_commit?(rows) do
    {_, _, paths, examined, _, _} = path_coverage(rows)
    is_integer(paths) and examined == paths
  end

  @doc false
  def archive_settled?(ledger, anchor) do
    if semantic_work?(anchor) do
      {status, _, _} = checkout_decision(ledger, anchor, nil, 0)
      status in [:accepted, :terminal, :corrected, :ambiguous_context]
    else
      true
    end
  end

  # An immutable page may be reached again after reconciliation or reverse
  # traversal. Reuse only a matching position and parent; preserve the original.
  def record_immutable_page(ledger, project, sample, source, now) do
    rows = commit_rows(ledger, project, source, sample["commit"])
    coverage = sample["coverage"]

    exact =
      Enum.find(rows, fn row ->
        row["data"]["parent"] == sample["parent"] and
          row["data"]["coverage"] == coverage
      end)

    if exact, do: {:ok, ledger}, else: record_checkout_work(ledger, project, sample, source, now)
  end

  @doc "Retained gaps only; no authority to discover or replay forgotten commits."
  def checkout_backfill(ledger, project, source) do
    groups =
      ledger["work_samples"]
      |> Enum.filter(fn row ->
        data = row["data"]

        row["project_id"] == project and data["source_id"] == source and
          data["representation"] == "git_commit"
      end)
      |> Enum.group_by(& &1["data"]["commit"])

    gaps =
      groups
      |> Enum.flat_map(fn {commit, rows} -> backfill_candidate(rows, commit) end)
      # Stable immutable identity order permits fair host rotation, even if
      # one retained object is missing or no longer on the first-parent chain.
      |> Enum.sort_by(& &1["commit"])

    used = length(ledger["work_samples"])

    status =
      backfill_status(gaps, ledger, project, used)

    %{
      "status" => status,
      "incomplete_commits" => length(gaps),
      "work_samples" => used,
      "capacity" => @work_limit,
      "interpretation_count" => map_size(ledger["world_knowledge"]),
      "interpretation_capacity" => @limit,
      "candidate" => if(status == "pending", do: hd(gaps), else: nil),
      "candidates" => if(status == "pending", do: gaps, else: [])
    }
  end

  @doc "Admit a missing retained page without changing the live frontier or evicting evidence."
  def record_backfill(ledger, project, sample, source, frontier, now) do
    repair = checkout_backfill(ledger, project, source)
    coverage = sample["coverage"]

    expected = %{
      "commit" => sample["commit"],
      "parent" => sample["parent"],
      "paths" => coverage["paths"],
      "next" => coverage["offset"]
    }

    cond do
      ledger["checkout_frontiers"][project] != frontier ->
        {:error, :checkout_frontier_changed}

      repair["status"] == "retention_full" ->
        {:error, :checkout_history_full}

      expected not in repair["candidates"] ->
        {:error, :checkout_backfill_changed}

      true ->
        # Keep the page beside its original commit, not ahead of newer
        # work. Existing evidence IDs and interpretation contexts survive.
        evidence =
          Evidence.new(
            "work_sample",
            project,
            sample["resource_id"],
            now,
            Map.put(sample, "source_id", source)
          )

        {newer, older} =
          split_samples(ledger, project, source, sample)

        next = Map.put(ledger, "work_samples", newer ++ [evidence | older])

        {_, _, _, examined, _, _} =
          path_coverage(commit_rows(next, project, source, sample["commit"]))

        # Inconsistent/overlapping historical page metadata must not create
        # an endless sequence of admissions at one offset.
        if is_integer(examined) and examined > coverage["offset"],
          do: {:ok, next},
          else: {:error, :checkout_backfill_no_progress}
    end
  end

  @doc "Completed, retained commit identities usable as a verified recovery base."
  def recovery_bases(ledger, project, source) do
    ledger["work_samples"]
    |> Enum.filter(fn row ->
      data = row["data"]

      row["project_id"] == project and data["source_id"] == source and
        data["representation"] == "git_commit" and Map.get(data["coverage"], "remaining", 0) == 0
    end)
    |> Enum.map(& &1["data"]["commit"])
    |> Enum.uniq()
  end

  @doc "Atomically record a trusted chain reconciliation without deleting retained work."
  def reconcile_checkout(ledger, project, previous, base, head, source, now) do
    cond do
      ledger["checkout_frontiers"][project] != previous ->
        {:error, :checkout_frontier_changed}

      not is_nil(ledger["checkout_progress"][project]) ->
        {:error, :checkout_page_in_progress}

      base not in recovery_bases(ledger, project, source) ->
        {:error, :checkout_recovery_base_unretained}

      true ->
        count = get_in(ledger, ["checkout_reconciliations", project, "count"]) || 0

        row = %{
          "previous" => previous,
          "base" => base,
          "head" => head,
          "at_ms" => now,
          "count" => count + 1
        }

        {:ok,
         ledger
         |> put_in(["checkout_reconciliations", project], row)
         |> put_in(["checkout_frontiers", project], base)}
    end
  end

  @doc "Commit pages and their acquisition position atomically; advance HEAD only on the last page."
  def record_commit(ledger, project, sample, source, previous, now) do
    coverage = sample["coverage"]
    progress = ledger["checkout_progress"][project]

    cond do
      ledger["checkout_frontiers"][project] != previous ->
        {:error, :checkout_frontier_changed}

      not page_current?(progress, sample, coverage) ->
        {:error, :checkout_page_changed}

      true ->
        with {:ok, next} <- record_immutable_page(ledger, project, sample, source, now) do
          advance_page(coverage, sample, next, project)
        end
    end
  end

  defp page_current?(nil, _sample, coverage), do: Map.get(coverage, "offset", 0) == 0

  defp page_current?(progress, sample, coverage) do
    progress["commit"] == sample["commit"] and progress["parent"] == sample["parent"] and
      progress["paths"] == coverage["paths"] and progress["next"] == coverage["offset"]
  end

  @doc false
  def checkout_attention_priority(ledger, row) do
    data = row["data"]
    project = row["project_id"]

    target =
      get_in(ledger, ["checkout_progress", project, "commit"]) ||
        ledger["checkout_frontiers"][project]

    target? = is_binary(target) and data["commit"] == target

    attention_tier(data, ledger, project, row, target?)
  end

  def latest_work(ledger, project, resource) do
    Enum.find(ledger["work_samples"], fn row ->
      row["project_id"] == project and row["record_id"] == resource
    end)
  end

  def work_context(
        %{"data" => %{"representation" => "git_context", "anchor_id" => id}} = anchor,
        ledger
      ) do
    original =
      Enum.find(
        ledger["work_samples"],
        &(&1["id"] == id and &1["project_id"] == anchor["project_id"])
      )

    context("interpret_work", [anchor | List.wrap(original)])
  end

  def work_context(anchor, ledger) do
    related =
      ledger["work_samples"]
      |> Enum.drop_while(&(&1["id"] != anchor["id"]))
      |> Enum.drop(1)
      |> Enum.filter(fn row ->
        row["project_id"] == anchor["project_id"] and
          if anchor["data"]["source_id"] == "checkout" do
            checkout_related?(anchor, row)
          else
            row["record_id"] == anchor["record_id"]
          end
      end)

    related =
      if anchor["data"]["source_id"] == "checkout" do
        # A synthetic checkout-history resource ID is not a file identity.
        # Prefer complementary pages, then successive observations of one file.
        {pages, other} = Enum.split_with(related, &same_commit?(anchor, &1))

        {same, others} =
          Enum.split_with(other, fn row ->
            anchor["data"]["representation"] != "git_commit" and
              row["data"]["representation"] != "git_commit" and
              row["record_id"] == anchor["record_id"]
          end)

        pages ++ same ++ others
      else
        related
      end

    previous = List.first(related)
    base = context("interpret_work", [anchor | List.wrap(previous)])

    prior =
      earlier_interpretations(previous, ledger, anchor, related)

    if prior do
      summary = prior["result"]["summary"]
      support = Enum.filter(related, &(&1["id"] in summary["evidence_ids"]))

      if length(support) in 1..2 and length(support) == length(summary["evidence_ids"]) do
        body =
          base
          |> Map.delete("id")
          |> Map.put("evidence", [anchor | support])
          |> Map.put("prior_interpretation", %{
            "id" => prior["id"],
            "model" => prior["route"]["model"],
            "summary" => summary
          })

        Map.put(body, "id", Contract.digest(body))
      else
        base
      end
    else
      base
    end
  end

  @doc "Check the relevance of a retained checkout context without rewriting its evidence."
  def checkout_context_related?(%{"purpose" => "interpret_work", "evidence" => [anchor | rest]}) do
    get_in(anchor, ["data", "source_id"]) == "checkout" and
      Enum.all?(rest, &checkout_related?(anchor, &1))
  end

  def checkout_context_related?(_), do: false

  defp checkout_related?(
         %{"data" => %{"representation" => "git_context", "anchor_id" => id}} = anchor,
         row
       ),
       do:
         row["project_id"] == anchor["project_id"] and row["id"] == id and
           row["data"]["source_id"] == "checkout"

  defp checkout_related?(_, %{"data" => %{"representation" => "git_context"}}), do: false

  defp checkout_related?(anchor, row) do
    a = anchor["data"]
    b = row["data"]

    row["project_id"] == anchor["project_id"] and b["source_id"] == "checkout" and
      semantic_work?(row) and
      (same_commit?(anchor, row) or
         (a["representation"] != "git_commit" and b["representation"] != "git_commit" and
            row["record_id"] == anchor["record_id"]) or
         not MapSet.disjoint?(observed_paths(a), observed_paths(b)))
  end

  defp same_commit?(anchor, row) do
    a = anchor["data"]
    b = row["data"]

    a["representation"] == "git_commit" and b["representation"] == "git_commit" and
      is_binary(a["commit"]) and a["commit"] == b["commit"]
  end

  # The host writes a Resource header before each included patch. Git hunk
  # contents start with a space, plus or minus, so an exact header is not a
  # path mention inside a diff. Missing/clipped headers prove no relationship.
  defp observed_paths(%{"representation" => "git_commit", "text" => text}) do
    ~r/^Resource: ([A-Za-z0-9_-][A-Za-z0-9_.\/ -]{0,127})\r?$/m
    |> Regex.scan(text, capture: :all_but_first)
    |> List.flatten()
    |> MapSet.new()
  end

  defp observed_paths(%{"label" => label}) when is_binary(label), do: MapSet.new([label])
  defp observed_paths(_), do: MapSet.new()

  def episode_context(row), do: context("interpret_episode", [episode_evidence(row)])

  def resource_context(evidence), do: context("interpret_resource", [evidence])

  def scan_context(anchor, history) do
    previous =
      Enum.find(history, &(&1["project_id"] == anchor["project_id"] and &1["id"] != anchor["id"]))

    context("interpret_scan", [anchor | List.wrap(previous)])
  end

  defp context(purpose, [anchor | _] = evidence) do
    body = %{
      "project_id" => anchor["project_id"],
      "purpose" => purpose,
      "anchor_id" => anchor["id"],
      "evidence" => evidence
    }

    Map.put(body, "id", Contract.digest(body))
  end

  @doc "A context is retained only while every underlying evidence record exists."
  def retained?(ledger, context) do
    project = context["project_id"]

    Map.has_key?(ledger["projects"], project) and
      Enum.all?(context["evidence"], fn e ->
        retained_evidence?(e, ledger)
      end)
  end

  @validation_retry_reasons ~w(invalid_interpretation_reference invalid_interpretation_anchor
    invalid_interpretation_text invalid_interpretation_shape invalid_interpretation_json
    invalid_completion invalid_interpretation invalid_interpretation_comparison output_limit)
  @transient_retry_reasons ~w(inference_failed interpretation_provider_error deadline_elapsed worker_failed)
  @safe_attempt_reasons @validation_retry_reasons ++
                          @transient_retry_reasons ++
                          ~w(runtime_restarted context_invalidated worker_unavailable context_limit
                            invalid_evidence_reference invalid_interpretation_evidence unexpected_tool_calls
                            structured_output_unavailable store_write_failed paused scope_changed
                            local_route_required remote_endpoint_disallowed unqualified_route checkout_interpretation_full)

  # The same selection policy drives both scheduling and durable diagnostics.
  # Never regenerate a context merely because earlier commentary changed.
  def checkout_candidate(ledger, anchor, route, now) do
    {_, context, _} = checkout_decision(ledger, anchor, route, now)
    context
  end

  defp checkout_page_state(ledger, anchor, route, now) do
    {status, candidate, records} = checkout_decision(ledger, anchor, route, now)

    retry_due_at =
      if status == :retry_wait do
        records
        |> Enum.filter(fn row ->
          checkout_context_related?(row["context"]) and checkout_retry_pending?(row)
        end)
        |> Enum.map(&retry_due/1)
        |> Enum.min(fn -> nil end)
      end

    %{
      "anchor" => anchor["id"],
      "offset" => get_in(anchor, ["data", "coverage", "offset"]),
      "status" => Atom.to_string(status),
      "recovered" =>
        status == :accepted and
          Enum.any?(records, fn row ->
            checkout_context_related?(row["context"]) and standalone_recovery?(anchor, row)
          end) and
          Enum.any?(records, fn row ->
            row["status"] == "accepted" and row["context"]["evidence"] == [anchor]
          end),
      "candidate" => if(candidate, do: candidate["id"]),
      "retry_due_at_ms" => retry_due_at,
      "attempts" =>
        Enum.map(records, fn row ->
          %{
            "context" => row["id"],
            "status" => row["status"],
            "attempts" => Map.get(row, "attempts", 1),
            "reason" => safe_attempt_reason(row["reason"]),
            "created_at_ms" => row["created_at_ms"],
            "settled_at_ms" => row["settled_at_ms"],
            "evidence_count" => length(row["context"]["evidence"]),
            "related" => checkout_context_related?(row["context"])
          }
        end)
    }
  end

  defp safe_attempt_reason(nil), do: nil
  defp safe_attempt_reason(reason) when reason in @safe_attempt_reasons, do: reason
  defp safe_attempt_reason(_), do: "unclassified"

  defp checkout_decision(ledger, anchor, route, now) do
    records =
      ledger["world_knowledge"]
      |> Map.values()
      |> Enum.filter(&(&1["context"]["anchor_id"] == anchor["id"]))
      |> Enum.sort_by(&{&1["created_at_ms"], &1["id"]})

    relevant = Enum.filter(records, &checkout_context_related?(&1["context"]))

    {status, candidate} =
      cond do
        Enum.any?(relevant, &(&1["status"] == "accepted")) ->
          {:accepted, nil}

        Enum.any?(records, &(&1["status"] == "running")) ->
          {:running, nil}

        corrected?(records, relevant, ledger) ->
          {:corrected, nil}

        relevant == [] ->
          candidate_decision(ledger, work_context(anchor, ledger), route, :ready)

        length(relevant) == 1 ->
          [row] = relevant

          if standalone_recovery?(anchor, row) do
            candidate_decision(
              ledger,
              context("interpret_work", [anchor]),
              route,
              :recovery_ready
            )
          else
            retry_decision(ledger, row, route, now)
          end

        length(relevant) == 2 ->
          # Only this exact two-context shape permits a retry of the fallback.
          # Multiple unrelated historical versions are not an open retry budget.
          standalone = context("interpret_work", [anchor])

          standalone_decision(relevant, standalone, anchor, ledger, route, now)

        true ->
          {:ambiguous_context, nil}
      end

    {status, candidate, records}
  end

  # A single bounded recovery identity for a committed page only: interpret its
  # original anchor without optional supporting observations after two failed
  # structured attempts. Never simplify a successive working comparison. Keep
  # both durable outcomes and require normal anchor validation for the fallback.
  defp standalone_recovery?(anchor, row) do
    anchor["data"]["representation"] == "git_commit" and
      length(row["context"]["evidence"]) > 1 and
      row["status"] == "failed" and Map.get(row, "attempts", 1) == 2 and
      row["reason"] in @validation_retry_reasons
  end

  defp candidate_decision(ledger, context, route, ready) do
    cond do
      not retained?(ledger, context) -> {:evidence_expired, nil}
      is_nil(route) -> {:route_unavailable, nil}
      map_size(ledger["world_knowledge"]) >= @limit -> {:interpretation_capacity, nil}
      true -> {ready, context}
    end
  end

  defp retry_decision(ledger, row, route, now) do
    cond do
      not retained?(ledger, row["context"]) -> {:evidence_expired, nil}
      not checkout_retry_pending?(row) -> {:terminal, nil}
      is_nil(route) -> {:route_unavailable, nil}
      checkout_retry?(row, route, now) -> {:retry_ready, row["context"]}
      true -> {:retry_wait, nil}
    end
  end

  @doc false
  def checkout_retry_pending?(row) do
    row["context"]["purpose"] == "interpret_work" and
      get_in(row, ["context", "evidence", Access.at(0), "data", "source_id"]) == "checkout" and
      Map.get(row, "attempts", 1) < 2 and
      row["status"] in ~w(interrupted cancelled failed) and
      (row["status"] != "failed" or
         row["reason"] in (@transient_retry_reasons ++ @validation_retry_reasons)) and
      is_integer(row["settled_at_ms"])
  end

  defp retry_due(row) do
    delay = if row["reason"] in @validation_retry_reasons, do: 10_000, else: 60_000
    row["settled_at_ms"] + delay
  end

  defp checkout_retry?(row, route, now) do
    checkout_retry_pending?(row) and
      (row["status"] == "interrupted" or retry_due(row) <= now or
         row["route"]["model"] != route.client.model)
  end

  def start(ledger, context, route, now) do
    id = context["id"]
    rows = ledger["world_knowledge"]

    cond do
      Map.has_key?(rows, id) and not checkout_retry?(rows[id], route, now) ->
        {:error, :already_attempted}

      not retained?(ledger, context) ->
        {:error, :evidence_expired}

      true ->
        with {:ok, rows} <- interpretation_room(rows, id, context) do
          row = %{
            "id" => id,
            "project_id" => context["project_id"],
            "context" => context,
            "route" => %{"id" => route.id, "model" => route.client.model},
            "status" => "running",
            "created_at_ms" => now,
            "settled_at_ms" => nil,
            "result" => nil,
            "reason" => nil,
            "attempts" => if(rows[id], do: Map.get(rows[id], "attempts", 1) + 1, else: 1)
          }

          {:ok, Map.put(ledger, "world_knowledge", Map.put(rows, id, row))}
        end
    end
  end

  defp checkout_work_context?(context) do
    context["purpose"] == "interpret_work" and
      get_in(context, ["evidence", Access.at(0), "data", "source_id"]) == "checkout"
  end

  # Checkout attempts, including failed contexts and corrections, cannot be
  # displaced by unrelated rolling interpretation admissions.
  defp interpretation_room(rows, id, context) do
    cond do
      Map.has_key?(rows, id) or map_size(rows) < @limit ->
        {:ok, rows}

      checkout_work_context?(context) ->
        {:error, :checkout_interpretation_full}

      true ->
        candidate =
          rows
          |> Enum.reject(fn {_, row} ->
            row["status"] == "running" or checkout_work_context?(row["context"])
          end)
          |> Enum.min_by(fn {key, row} -> {row["created_at_ms"], key} end, fn -> nil end)

        case candidate do
          {key, _} -> {:ok, Map.delete(rows, key)}
          nil -> {:error, :checkout_interpretation_full}
        end
    end
  end

  def settle(ledger, id, status, value, now) do
    case ledger["world_knowledge"][id] do
      %{"status" => "running"} = row ->
        row =
          Map.merge(row, %{
            "status" => status,
            "settled_at_ms" => now,
            "result" => if(status == "accepted", do: value, else: nil),
            "reason" => if(status == "accepted", do: nil, else: reason(value))
          })

        put_in(ledger, ["world_knowledge", id], row)

      _ ->
        ledger
    end
  end

  defp reason(value) do
    text = if is_atom(value), do: Atom.to_string(value), else: "inference_failed"
    if Contract.id?(text), do: text, else: "inference_failed"
  end

  def recover(ledger, now) do
    Enum.reduce(ledger["world_knowledge"], ledger, fn {id, _}, acc ->
      settle(acc, id, "interrupted", :runtime_restarted, now)
    end)
  end

  def prune(ledger) do
    update_in(ledger, ["world_knowledge"], fn rows ->
      Map.filter(rows, fn {_, row} -> retained?(ledger, row["context"]) end)
    end)
  end

  def forget(ledger, project) do
    ledger
    |> update_in(
      ["world_knowledge"],
      &Map.reject(&1, fn {_, row} -> row["project_id"] == project end)
    )
    |> update_in(["scan_history"], &Enum.reject(&1, fn row -> row["project_id"] == project end))
    |> update_in(["work_samples"], &Enum.reject(&1, fn row -> row["project_id"] == project end))
    |> update_in(["checkout_frontiers"], &Map.delete(&1, project))
    |> update_in(["checkout_progress"], &Map.delete(&1, project))
    |> update_in(["checkout_reconciliations"], &Map.delete(&1, project))
    |> update_in(["checkout_older"], &Map.delete(&1, project))
    |> update_in(["checkout_workspace"], &Map.delete(&1, project))
    |> Jarvis.Core.WorldModel.Archive.forget(project)
    |> Jarvis.Core.WorldModel.Investigation.forget(project)
  end

  @doc false
  def public_record(ledger, record) do
    case ledger["intent"]["corrections"][record["id"]] do
      nil ->
        record
        |> Map.put("basis", "model_interpretation")
        |> Map.put("user_correction", ledger["memory_corrections"][record["id"]])

      correction ->
        record
        |> Map.put("basis", "superseded_model_interpretation")
        |> Map.put("status", "superseded")
        |> Map.put("correction", correction)
    end
  end

  @doc false
  def history_records(ledger, project, limit) do
    ledger
    |> records(project, @limit)
    |> Enum.filter(&(&1["context"]["purpose"] == "summarize_history"))
    |> Enum.take(limit)
    |> Enum.map(&public_record(ledger, &1))
  end

  @doc false
  def latest_history_summary(ledger, project) do
    ledger
    |> history_records(project, @limit)
    |> Enum.find(&(&1["status"] == "accepted"))
  end

  @doc "Select the newest accepted window and one older window adding cited evidence."
  def continuity_summaries(ledger, project) do
    accepted =
      ledger
      |> history_records(project, @limit)
      |> Enum.filter(&(&1["status"] == "accepted"))

    case accepted do
      [] ->
        []

      [latest | older] ->
        cited = MapSet.new(latest["result"]["summary"]["evidence_ids"])
        window = Map.take(latest["context"]["window"], ~w(from_ms until_ms))

        additional =
          Enum.find(older, fn row ->
            other_window = Map.take(row["context"]["window"], ~w(from_ms until_ms))
            refs = MapSet.new(row["result"]["summary"]["evidence_ids"])
            other_window != window and not MapSet.subset?(refs, cited)
          end)

        [latest | List.wrap(additional)]
    end
  end

  @doc false
  def summary_questions(nil), do: []
  def summary_questions(record), do: candidate_questions(record)

  def records(ledger, project, limit) do
    ledger["world_knowledge"]
    |> Map.values()
    |> Enum.filter(&(&1["project_id"] == project))
    |> Enum.sort_by(&{&1["created_at_ms"], &1["id"]}, :desc)
    |> Enum.take(limit)
  end

  defp valid_frontiers?(ledger, rows) do
    valid_frontier_rows?(ledger) and
      Jarvis.Core.WorldModel.CheckoutWorkspace.valid?(ledger) and
      Jarvis.Core.WorldModel.Archive.valid?(ledger) and
      Jarvis.Core.WorldModel.Investigation.valid?(ledger) and is_map(rows) and
      map_size(rows) <= @limit
  end

  defp valid_progress_fields?(ledger, project, page) do
    Map.has_key?(ledger["projects"], project) and
      Contract.keys?(page, ~w(commit parent paths next)) and
      Jarvis.Observation.revision?(page["commit"]) and
      (is_nil(page["parent"]) or Jarvis.Observation.revision?(page["parent"])) and
      page["parent"] != page["commit"] and
      (is_nil(ledger["checkout_frontiers"][project]) or
         page["parent"] == ledger["checkout_frontiers"][project])
  end

  defp valid_record_fields?(row, id) do
    valid_record_shape?(row, id) and
      id == row["context"]["id"] and row["project_id"] == row["context"]["project_id"] and
      Contract.keys?(row["route"], ~w(id model)) and Contract.id?(row["route"]["id"]) and
      Contract.text?(row["route"]["model"], 256)
  end

  defp revise_accepted_question(row, ledger, id) do
    if row["status"] == "accepted" and
         not Map.has_key?(ledger["intent"]["corrections"], row["id"]) do
      case Enum.find(candidate_questions(row), &(&1["id"] == id)) do
        nil -> nil
        question -> {row, question}
      end
    end
  end

  defp valid_data_fields?(data, project) do
    is_map(data) and
      Contract.keys?(
        Map.delete(data, "task_context"),
        ~w(source_id started_at_ms ended_at_ms duration_ms reason)
      ) and
      (not Map.has_key?(data, "task_context") or
         Intent.valid_context?(data["task_context"], project)) and
      Contract.id?(data["source_id"]) and Contract.utc_ms?(data["started_at_ms"])
  end

  defp valid_context_fields?(context) do
    valid_context_shape?(context) and
      Enum.all?(context["evidence"], fn e ->
        valid =
          case context["purpose"] do
            "interpret_episode" -> valid_evidence?(e, "activity_episode")
            "interpret_scan" -> valid_evidence?(e, "project_scan")
            "interpret_resource" -> Resources.valid_evidence?(e)
            "interpret_work" -> valid_evidence?(e, "work_sample")
          end

        valid and e["project_id"] == context["project_id"]
      end)
  end

  defp prior_supported?(context, prior) do
    context["purpose"] == "interpret_work" and length(context["evidence"]) >= 2 and
      Contract.keys?(prior, ~w(id model summary)) and Contract.id?(prior["id"]) and
      Contract.text?(prior["model"], 256) and
      Contract.keys?(prior["summary"], ~w(text evidence_ids)) and
      Contract.text?(prior["summary"]["text"], 512)
  end

  defp retained_prefix(counts, paths) do
    Enum.reduce_while(counts, {0, 0, 0}, fn c, {offset, included, withheld} = totals ->
      if c["paths"] == paths and c["offset"] == offset do
        {:cont, {offset + c["examined"], included + c["included"], withheld + c["withheld"]}}
      else
        {:halt, totals}
      end
    end)
  end

  defp backfill_candidate(rows, commit) do
    {_, _, paths, examined, _, _} = path_coverage(rows)

    if is_integer(paths) and paths > 0 and (is_nil(examined) or examined < paths) do
      [
        %{
          "commit" => commit,
          "parent" => hd(rows)["data"]["parent"],
          "paths" => paths,
          "next" => examined || 0
        }
      ]
    else
      []
    end
  end

  defp split_samples(ledger, project, source, sample) do
    Enum.split_while(ledger["work_samples"], fn row ->
      not (row["project_id"] == project and row["data"]["source_id"] == source and
             row["data"]["representation"] == "git_commit" and
             row["data"]["commit"] == sample["commit"])
    end)
  end

  defp advance_page(coverage, sample, next, project) do
    if Map.get(coverage, "remaining", 0) > 0 do
      page = %{
        "commit" => sample["commit"],
        "parent" => sample["parent"],
        "paths" => coverage["paths"],
        "next" => coverage["offset"] + coverage["examined"]
      }

      {:ok, put_in(next, ["checkout_progress", project], page)}
    else
      next = update_in(next, ["checkout_progress"], &Map.delete(&1, project))
      {:ok, put_in(next, ["checkout_frontiers", project], sample["commit"])}
    end
  end

  defp attention_tier(data, ledger, project, row, target?) do
    cond do
      data["representation"] in ["git_diff", "file_excerpt", "git_status"] and
          latest_work(ledger, project, row["record_id"]) == row ->
        0

      target? and data["representation"] == "git_commit" ->
        1

      target? and data["representation"] == "git_context" ->
        2

      true ->
        3
    end
  end

  defp earlier_interpretations(previous, ledger, anchor, related) do
    if previous do
      ledger["world_knowledge"]
      |> Map.values()
      |> Enum.find(fn row ->
        row["status"] == "accepted" and row["context"]["purpose"] == "interpret_work" and
          row["context"]["anchor_id"] == previous["id"] and
          not Map.has_key?(ledger["intent"]["corrections"], row["id"]) and
          (anchor["data"]["source_id"] != "checkout" or
             (checkout_context_related?(row["context"]) and
                Enum.all?(row["context"]["evidence"], &(&1 in related))))
      end)
    end
  end

  defp retained_evidence?(e, ledger) do
    case e["kind"] do
      "activity_episode" ->
        Enum.any?(
          ledger["episodes"],
          &(&1["id"] == e["record_id"] and episode_evidence(&1) == e)
        )

      "project_scan" ->
        e in ledger["scan_history"]

      "resource_excerpt" ->
        Resources.retained?(ledger, e)

      "work_sample" ->
        e in ledger["work_samples"] or
          get_in(ledger, ["archive_refs", e["id"]]) == e["project_id"]

      kind when kind in ~w(resource_focus resource_revision) ->
        e in ledger["resource_history"]

      _ ->
        false
    end
  end

  defp standalone_decision(relevant, standalone, anchor, ledger, route, now) do
    case Enum.split_with(relevant, &(&1["id"] == standalone["id"])) do
      {[fallback], [original]} ->
        if standalone_recovery?(anchor, original),
          do: retry_decision(ledger, fallback, route, now),
          else: {:ambiguous_context, nil}

      _ ->
        {:ambiguous_context, nil}
    end
  end

  defp valid_knowledge?(ledger, rows, scans) do
    valid_frontiers?(ledger, rows) and
      Enum.all?(rows, fn {id, row} -> valid_record?(id, row) end) and
      is_list(scans) and length(scans) <= @scan_limit and
      Enum.all?(scans, &valid_evidence?(&1, "project_scan")) and
      Enum.uniq_by(scans, & &1["id"]) == scans
  end

  defp valid_acceptance?(row) do
    if(row["status"] == "accepted",
      do:
        match?({:ok, _}, Interpretation.validate_result(row["context"], row["result"])) and
          valid_answers?(row),
      else: is_nil(row["result"]) and not Map.has_key?(row, "question_answers")
    )
  end

  defp backfill_status(gaps, ledger, project, used) do
    cond do
      gaps == [] ->
        "no_retained_gaps"

      is_nil(ledger["checkout_frontiers"][project]) or
          not is_nil(ledger["checkout_progress"][project]) ->
        "forward_pending"

      used >= @work_limit ->
        "retention_full"

      true ->
        "pending"
    end
  end

  defp valid_frontier_rows?(ledger) do
    is_map(ledger["checkout_frontiers"]) and
      Enum.all?(ledger["checkout_frontiers"], fn {project, revision} ->
        Map.has_key?(ledger["projects"], project) and Jarvis.Observation.revision?(revision)
      end) and valid_progress?(ledger) and valid_reconciliations?(ledger) and
      Jarvis.Core.WorldModel.OlderHistory.valid?(ledger)
  end

  defp valid_record_shape?(row, id) do
    Contract.keys?(
      if(is_map(row), do: Map.drop(row, ~w(question_answers attempts)), else: row),
      ~w(id project_id context route status created_at_ms settled_at_ms result reason)
    ) and
      Map.get(row, "attempts", 1) in 1..2 and
      id == row["id"] and Contract.id?(id) and valid_context?(row["context"])
  end

  defp valid_context_shape?(context) do
    is_map(context) and
      Contract.keys?(
        Map.delete(context, "prior_interpretation"),
        ~w(id project_id purpose anchor_id evidence)
      ) and
      Contract.id?(context["project_id"]) and
      context["purpose"] in ~w(interpret_episode interpret_scan interpret_resource interpret_work) and
      is_list(context["evidence"]) and context["evidence"] != [] and
      length(context["evidence"]) <= if(context["purpose"] == "interpret_work", do: 3, else: 2)
  end

  defp corrected?(records, relevant, ledger) do
    Enum.any?(records, &Map.has_key?(ledger["intent"]["corrections"], &1["id"])) or
      Enum.any?(relevant, fn row ->
        Map.has_key?(
          ledger["intent"]["corrections"],
          get_in(row, ["context", "prior_interpretation", "id"])
        )
      end)
  end
end
