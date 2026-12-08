defmodule Jarvis.Core.WorldModel.Assistance do
  @moduledoc "Deterministic unresolved questions and non-executing next-step suggestions."
  alias Jarvis.{Contract, Proposal}
  alias Jarvis.Core.WorldModel.Graph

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
