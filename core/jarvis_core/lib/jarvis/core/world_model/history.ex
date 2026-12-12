defmodule Jarvis.Core.WorldModel.History do
  @moduledoc "Deterministic continuation over a bounded retained evidence window, not a model-written biography."
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.{Interpretation, Knowledge, Resources, Temporal}

  @complete_boundaries ~w(idle session_inactive workspace_changed task_changed)
  @summary_kinds ~w(activity_episode project_scan resource_focus resource_revision resource_excerpt work_sample)
  @summary_limit 6
  @summary_bytes 24_000

  def valid_range?(from, until_ms),
    do: Contract.utc_ms?(from) and Contract.utc_ms?(until_ms) and from < until_ms

  def project(ledger, project, from, until_ms, limit, work_selection \\ :all) do
    if valid_range?(from, until_ms) do
      {dated, matched} =
        case work_selection do
          :all ->
            rows = dated_evidence(ledger, project, from, until_ms)
            {rows, length(rows)}

          {work, count} ->
            other = dated_evidence(ledger, project, from, until_ms, false)
            {other ++ work, length(other) + count}
        end

      {evidence, _} = Temporal.recent(dated, "observed_at_ms", limit)

      {:ok,
       %{
         "project_id" => project,
         "from_ms" => from,
         "until_ms" => until_ms,
         "matched_retained" => matched,
         "truncated" => matched > limit,
         "evidence" => evidence,
         "consolidation" => summarize(evidence)
       }}
    else
      {:error, :invalid_history_range}
    end
  end

  defp dated_evidence(ledger, project, from, until_ms, include_work \\ true) do
    episodes =
      ledger["episodes"]
      |> Enum.filter(&(&1["project_id"] == project))
      |> Enum.map(&Knowledge.episode_evidence/1)

    resources = Resources.rows(ledger, project) |> Enum.flat_map(&Resources.evidence/1)

    work = if include_work, do: ledger["work_samples"], else: []

    (episodes ++ ledger["scan_history"] ++ ledger["resource_history"] ++ work ++ resources)
    |> Enum.filter(fn row ->
      row["project_id"] == project and row["observed_at_ms"] >= from and
        row["observed_at_ms"] < until_ms
    end)
    |> Enum.uniq_by(& &1["id"])
  end

  @doc false
  def summary_context(ledger, project, from, until_ms) do
    if Contract.utc_ms?(from) and Contract.utc_ms?(until_ms) and from < until_ms do
      eligible =
        ledger
        |> dated_evidence(project, from, until_ms)
        |> Enum.filter(&summary_evidence?/1)
        |> Enum.sort_by(&{&1["observed_at_ms"], &1["id"]}, :desc)

      window = %{
        "from_ms" => from,
        "until_ms" => until_ms,
        "eligible_at_selection" => length(eligible),
        "selection" => "newest_fitting_retained_records"
      }

      body = %{"project_id" => project, "purpose" => "summarize_history", "window" => window}

      evidence =
        select_summary_rows(eligible, body)

      case evidence do
        [first, _ | _] ->
          context = Map.merge(body, %{"anchor_id" => first["id"], "evidence" => evidence})
          {:ok, Map.put(context, "id", Contract.digest(context))}

        _ ->
          {:error, :insufficient_history_evidence}
      end
    else
      {:error, :invalid_history_range}
    end
  end

  # No current-state assertions, interrupted boundaries, or model commentary.
  # Historical resource metadata is retained separately from superseded text.
  defp summary_evidence?(row) do
    row["kind"] in @summary_kinds and
      (row["kind"] != "activity_episode" or row["data"]["reason"] in @complete_boundaries)
  end

  defp input_bytes(context), do: byte_size(JSON.encode!(Interpretation.model_input(context)))

  @doc false
  def valid_summary_context?(context) do
    valid_summary_fields?(context) and
      Enum.all?(context["evidence"], &valid_summary_row?(&1, context)) and
      Enum.uniq_by(context["evidence"], & &1["id"]) == context["evidence"] and
      Enum.sort_by(context["evidence"], &{&1["observed_at_ms"], &1["id"]}, :desc) ==
        context["evidence"] and hd(context["evidence"])["id"] == context["anchor_id"] and
      input_bytes(context) <= @summary_bytes and
      context["id"] == Contract.digest(Map.delete(context, "id"))
  end

  defp valid_window?(window) do
    # 256 episodes, 128 scans, 256 resource history and 128 excerpts,
    # plus the current work capacity. Selection is still capped at six.
    Contract.keys?(window, ~w(from_ms until_ms eligible_at_selection selection)) and
      Contract.utc_ms?(window["from_ms"]) and Contract.utc_ms?(window["until_ms"]) and
      window["from_ms"] < window["until_ms"] and
      is_integer(window["eligible_at_selection"]) and
      window["eligible_at_selection"] in 2..(768 + Knowledge.work_capacity()) and
      window["selection"] == "newest_fitting_retained_records"
  end

  defp valid_summary_row?(row, context) do
    Contract.keys?(row, ~w(id kind project_id record_id observed_at_ms data)) and
      row["project_id"] == context["project_id"] and Contract.id?(row["record_id"]) and
      Contract.utc_ms?(row["observed_at_ms"]) and is_map(row["data"]) and
      row["observed_at_ms"] >= context["window"]["from_ms"] and
      row["observed_at_ms"] < context["window"]["until_ms"] and summary_evidence?(row) and
      row["id"] == Contract.digest(Map.delete(row, "id"))
  end

  @doc "Coverage of retained closed intervals intersecting a UTC window, independent of history pagination."
  def activity_coverage(ledger, project, from, until_ms) do
    if Contract.utc_ms?(from) and Contract.utc_ms?(until_ms) and from < until_ms do
      evidence =
        ledger["episodes"]
        |> Enum.filter(fn row ->
          row["project_id"] == project and row["started_at_ms"] < until_ms and
            row["ended_at_ms"] > from and row["started_at_ms"] < row["ended_at_ms"]
        end)
        |> Enum.map(&Knowledge.episode_evidence/1)
        |> Enum.uniq_by(& &1["id"])
        |> Enum.sort_by(&{&1["observed_at_ms"], &1["id"]}, :desc)

      intervals = clipped_intervals(evidence, from, until_ms)

      {:ok,
       %{
         "project_id" => project,
         "from_ms" => from,
         "until_ms" => until_ms,
         "basis" => "retained_closed_interval_envelopes_only",
         "retained_intersections" => length(evidence),
         "excluded_boundary_count" => length(evidence) - length(intervals),
         "evidence" => evidence,
         "coverage" => metrics(intervals),
         "by_source" => group_metrics(intervals, & &1.source),
         "by_task" => group_metrics(intervals, & &1.task)
       }}
    else
      {:error, :invalid_history_range}
    end
  end

  defp clipped_intervals(evidence, from, until_ms) do
    for %{"kind" => "activity_episode", "data" => data} = row <- evidence,
        data["reason"] in @complete_boundaries,
        start = max(from, data["started_at_ms"]),
        stop = min(until_ms, data["ended_at_ms"]),
        start < stop do
      %{
        start: start,
        stop: stop,
        source: data["source_id"],
        task: get_in(data, ["task_context", "task", "id"]),
        evidence_id: row["id"]
      }
    end
  end

  defp group_metrics(intervals, key) do
    intervals
    |> Enum.group_by(key)
    |> Enum.map(fn {id, rows} -> Map.put(metrics(rows), "id", id) end)
    |> Enum.sort_by(& &1["id"])
  end

  defp metrics(intervals) do
    %{
      "interval_count" => length(intervals),
      "summed_source_ms" => Enum.reduce(intervals, 0, &(&1.stop - &1.start + &2)),
      "union_ms" => union_ms(intervals),
      "evidence_ids" => Enum.sort(Enum.map(intervals, & &1.evidence_id))
    }
  end

  defp union_ms(intervals) do
    intervals
    |> Enum.sort_by(&{&1.start, &1.stop})
    |> Enum.reduce({0, nil}, fn interval, {total, previous} ->
      case previous do
        {start, stop} when interval.start <= stop ->
          {total, {start, max(stop, interval.stop)}}

        {start, stop} ->
          {total + stop - start, {interval.start, interval.stop}}

        nil ->
          {total, {interval.start, interval.stop}}
      end
    end)
    |> case do
      {total, nil} -> total
      {total, {start, stop}} -> total + stop - start
    end
  end

  @doc "Count only supplied records; the raw source sum is not deduplicated."
  def summarize(evidence) do
    relevant =
      Enum.filter(
        evidence,
        &(&1["kind"] in ~w(activity_episode resource_focus resource_excerpt resource_revision))
      )

    tasks =
      relevant
      |> Enum.filter(&(not is_nil(get_in(&1, ["data", "task_context", "task", "id"]))))
      |> Enum.group_by(&get_in(&1, ["data", "task_context", "task", "id"]))
      |> Enum.map(fn {task, rows} ->
        resources =
          rows
          |> Enum.filter(&(&1["kind"] in ~w(resource_focus resource_excerpt)))
          |> Enum.map(& &1["record_id"])
          |> Enum.uniq()
          |> Enum.sort()

        %{
          "task_id" => task,
          "observed_source_ms" => duration(rows),
          "complete_interval_union_ms" => complete_union(rows),
          "resource_ids" => resources,
          "evidence_ids" => Enum.sort(Enum.map(rows, & &1["id"]))
        }
      end)
      |> Enum.sort_by(& &1["task_id"])

    %{
      "basis" => "retained_window_only",
      "record_counts" => Enum.frequencies_by(evidence, & &1["kind"]),
      "observed_source_ms" => duration(relevant),
      "complete_interval_union_ms" => complete_union(relevant),
      "tasks" => tasks
    }
  end

  defp complete_union(rows), do: rows |> clipped_intervals(0, 253_402_300_799_999) |> union_ms()

  defp duration(rows) do
    rows
    |> Enum.filter(&(&1["kind"] == "activity_episode"))
    |> Enum.reduce(0, &(&1["data"]["duration_ms"] + &2))
  end

  defp select_summary_rows(eligible, body) do
    Enum.reduce_while(eligible, [], fn row, selected ->
      candidate = selected ++ [row]

      cond do
        length(selected) == @summary_limit ->
          {:halt, selected}

        input_bytes(Map.put(body, "evidence", candidate)) <= @summary_bytes ->
          {:cont, candidate}

        true ->
          {:cont, selected}
      end
    end)
  end

  defp valid_summary_fields?(context) do
    Contract.keys?(context, ~w(id project_id purpose anchor_id evidence window)) and
      context["purpose"] == "summarize_history" and Contract.id?(context["project_id"]) and
      valid_window?(context["window"]) and is_list(context["evidence"]) and
      length(context["evidence"]) in 2..@summary_limit and
      length(context["evidence"]) <= context["window"]["eligible_at_selection"]
  end
end
