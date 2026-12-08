defmodule Jarvis.Core.WorldModel.History do
  @moduledoc "Deterministic continuation over a bounded retained evidence window, not a model-written biography."
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.{Knowledge, Resources, Temporal}

  @complete_boundaries ~w(idle session_inactive workspace_changed task_changed)

  def project(ledger, project, from, until_ms, limit) do
    if Contract.utc_ms?(from) and Contract.utc_ms?(until_ms) and from < until_ms do
      rows =
        ledger["episodes"]
        |> Enum.filter(&(&1["project_id"] == project))
        |> Enum.map(&Knowledge.episode_evidence/1)

      resources = Resources.rows(ledger, project) |> Enum.flat_map(&Resources.evidence/1)

      dated =
        (rows ++ ledger["scan_history"] ++ ledger["resource_history"] ++ resources)
        |> Enum.filter(fn row ->
          row["project_id"] == project and row["observed_at_ms"] >= from and
            row["observed_at_ms"] < until_ms
        end)
        |> Enum.uniq_by(& &1["id"])

      {evidence, truncated} = Temporal.recent(dated, "observed_at_ms", limit)

      {:ok,
       %{
         "project_id" => project,
         "from_ms" => from,
         "until_ms" => until_ms,
         "matched_retained" => length(dated),
         "truncated" => truncated,
         "evidence" => evidence,
         "consolidation" => summarize(evidence)
       }}
    else
      {:error, :invalid_history_range}
    end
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
end
