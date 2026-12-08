defmodule Jarvis.Core.WorldModel.Context do
  @moduledoc """
  Compile a deliberately small local-brief context from retained records.
  Live heartbeat changes, job reservation and receipt settlement do not change
  this context. Changes to selected evidence or scan freshness invalidate it.
  """

  def compile(view) do
    scan = Enum.find(view["assertions"], &(&1["predicate"] == "project.scan"))
    current_scan = Enum.filter(view["evidence"], &(&1["id"] in scan["evidence_ids"]))

    selected =
      for kind <-
            ~w(enrollment activity_episode review_session checkpoint reminder task_selection user_goal user_task user_question user_correction model_question_answer resource_metadata resource_excerpt),
          row = latest(view["evidence"], kind),
          do: row

    selected = selected ++ current_scan

    # Include a small number of accepted historical interpretations, labelled
    # as model commentary. Include their original evidence rather than using
    # commentary as evidence for a new fact.
    interpretations =
      view
      |> Map.get("interpretations", [])
      |> Enum.filter(&(&1["status"] == "accepted" and is_nil(&1["correction"])))
      |> Enum.take(3)

    supporting = Enum.flat_map(interpretations, & &1["context"]["evidence"])
    selected = Enum.uniq_by(selected ++ supporting, & &1["id"])

    %{
      "scan_freshness" => scan["freshness"],
      "project_id" => view["project_id"],
      "evidence" => selected,
      "interpretations" =>
        Enum.map(interpretations, &Map.take(&1, ~w(id basis route result settled_at_ms))),
      "questions" =>
        view["questions"]
        |> Enum.sort_by(fn question ->
          {if(question["kind"] in ~w(user_question model_question), do: 0, else: 1),
           if(question["status"] == "open", do: 0, else: 1)}
        end)
        |> Enum.take(8)
    }
  end

  defp latest(evidence, kind) do
    evidence
    |> Enum.filter(&(&1["kind"] == kind))
    |> Enum.max_by(&{&1["observed_at_ms"], &1["id"]}, fn -> nil end)
  end
end
