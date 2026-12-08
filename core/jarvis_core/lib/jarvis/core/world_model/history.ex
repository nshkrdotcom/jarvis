defmodule Jarvis.Core.WorldModel.History do
  @moduledoc "Deterministic continuation over a bounded retained evidence window, not a model-written biography."
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.{Knowledge, Resources, Temporal}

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

  @doc "Count only supplied records; overlapping source intervals are not deduplicated."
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
          "resource_ids" => resources,
          "evidence_ids" => Enum.sort(Enum.map(rows, & &1["id"]))
        }
      end)
      |> Enum.sort_by(& &1["task_id"])

    %{
      "basis" => "retained_window_only",
      "record_counts" => Enum.frequencies_by(evidence, & &1["kind"]),
      "observed_source_ms" => duration(relevant),
      "tasks" => tasks
    }
  end

  defp duration(rows) do
    rows
    |> Enum.filter(&(&1["kind"] == "activity_episode"))
    |> Enum.reduce(0, &(&1["data"]["duration_ms"] + &2))
  end
end
