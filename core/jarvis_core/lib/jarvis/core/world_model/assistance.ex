defmodule Jarvis.Core.WorldModel.Assistance do
  @moduledoc "Deterministic unresolved questions and non-executing next-step suggestions."
  alias Jarvis.{Contract, Proposal}
  alias Jarvis.Core.WorldModel.Graph

  @doc "Stable project-scoped identity for the current-status knowledge gap."
  def scan_question_id(project), do: Contract.digest({:question, project, "project_scan"})

  @doc false
  def questions(scan_freshness) do
    base = [
      %{"id" => "task_identity", "reason" => "no_task_evidence"},
      %{"id" => "file_identity", "reason" => "no_file_evidence"}
    ]

    if scan_freshness == "current",
      do: base,
      else: [%{"id" => "project_scan", "reason" => scan_freshness} | base]
  end

  @doc "Current knowledge gap and latest reviewed acquisition outcome, derived from committed records."
  def scan_question(ledger, project, freshness, evidence) do
    id = scan_question_id(project)

    attempt =
      ledger["jobs"]
      |> Map.values()
      |> Enum.filter(&(&1["project_id"] == project and &1["world_question"] == id))
      |> Enum.max_by(&{&1["created_at_ms"], &1["id"]}, fn -> nil end)

    status =
      cond do
        freshness == "current" -> "resolved"
        attempt && attempt["status"] in ~w(pending running) -> "acquiring"
        attempt && attempt["status"] not in ~w(verified) -> "deferred"
        true -> "open"
      end

    %{
      "id" => "project_scan",
      "question_id" => id,
      "reason" => freshness,
      "status" => status,
      "last_operation_id" => if(attempt, do: attempt["id"], else: nil),
      "last_operation_status" => if(attempt, do: attempt["status"], else: nil),
      "resolution_evidence_ids" => if(status == "resolved", do: Graph.refs(evidence), else: [])
    }
  end

  def questions(freshness, scan_question) do
    questions(freshness)
    |> Enum.map(fn question ->
      if question["id"] == "project_scan", do: scan_question, else: question
    end)
  end

  @doc false
  def suggestions("current", _), do: []

  def suggestions(_, evidence) do
    [
      %{
        "capability" => "project.scan",
        "version" => 1,
        "reason" => "scan_missing_or_stale",
        "evidence_ids" => Graph.refs(evidence),
        "requires_review" => true
      }
    ]
  end

  @doc "Create a candidate from a projection. Use Jarvis.prepare_proposal/2, never execute directly."
  def propose_scan(%{"project_id" => project, "suggestions" => suggestions}, operation_id)
      when is_list(suggestions) do
    if Contract.id?(operation_id) and Contract.id?(project) and
         Enum.any?(suggestions, &match?(%{"capability" => "project.scan"}, &1)) do
      {:ok,
       %Proposal{
         request_id: operation_id,
         capability_id: "project.scan",
         capability_version: 1,
         arguments: %{"project_id" => project}
       }}
    else
      {:error, :no_scan_suggestion}
    end
  end

  def propose_scan(_, _), do: {:error, :no_scan_suggestion}
end
