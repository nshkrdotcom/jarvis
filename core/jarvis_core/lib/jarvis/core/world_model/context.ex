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
            ~w(enrollment activity_episode review_session checkpoint reminder task_selection user_goal user_task user_question user_correction model_question_answer resource_metadata resource_excerpt resource_focus resource_revision),
          row = latest(view["evidence"], kind),
          do: row

    selected = selected ++ current_scan ++ List.wrap(selected_plan(view))

    # Include a small number of accepted historical interpretations, labelled
    # as model commentary. Include their original evidence rather than using
    # commentary as evidence for a new fact.
    summary = List.wrap(view["latest_history_summary"])

    interpretations =
      view
      |> Map.get("interpretations", [])
      |> Enum.filter(fn row ->
        row["status"] == "accepted" and is_nil(row["correction"]) and
          row["context"]["purpose"] != "summarize_history"
      end)
      |> Enum.take(3 - length(summary))

    interpretations = summary ++ interpretations

    supporting = Enum.flat_map(interpretations, & &1["context"]["evidence"])

    questions =
      view["questions"]
      |> Enum.sort_by(fn question ->
        {if(question["kind"] in ~w(user_question model_question), do: 0, else: 1),
         if(question["status"] == "open", do: 0, else: 1)}
      end)
      |> Enum.take(8)

    acquired_ids =
      questions
      |> Enum.flat_map(&Map.get(&1, "acquired_evidence", []))
      |> Enum.map(& &1["evidence_id"])
      |> Enum.uniq()
      |> Enum.take(2)

    acquired = Enum.filter(view["evidence"], &(&1["id"] in acquired_ids))

    progress_ids =
      selected
      |> Enum.filter(&(&1["kind"] == "task_plan"))
      |> Enum.flat_map(&(get_in(&1, ["data", "progress", "evidence_ids"]) || []))

    plans =
      view
      |> Map.get("task_plans", [])
      |> Enum.filter(fn row ->
        Enum.any?(selected, &(&1["kind"] == "task_plan" and &1["record_id"] == row["task_id"]))
      end)

    readiness_ids = Enum.flat_map(plans, & &1["readiness_evidence_ids"])
    progress = Enum.filter(view["evidence"], &(&1["id"] in (progress_ids ++ readiness_ids)))
    selected = Enum.uniq_by(selected ++ supporting ++ acquired ++ progress, & &1["id"])

    %{
      "scan_freshness" => scan["freshness"],
      "project_id" => view["project_id"],
      "evidence" => selected,
      "consolidation" => Jarvis.Core.WorldModel.History.summarize(selected),
      "task_plans" =>
        Enum.map(
          plans,
          &Map.take(&1, ~w(task_id readiness waiting_for readiness_evidence_ids readiness_basis))
        ),
      "interpretations" => Enum.map(interpretations, &commentary/1),
      "questions" =>
        Enum.map(questions, fn question ->
          if Map.has_key?(question, "acquired_evidence") do
            Map.update!(question, "acquired_evidence", fn links ->
              Enum.filter(
                links,
                &(&1["evidence_id"] in Enum.map(selected, fn row -> row["id"] end))
              )
            end)
          else
            question
          end
        end)
    }
  end

  defp commentary(record) do
    record
    |> Map.take(~w(id basis route result settled_at_ms))
    |> Map.merge(Map.take(record["context"], ~w(purpose window)))
  end

  defp selected_plan(view) do
    task = get_in(view, ["intent", "selected", "task", "id"])

    Enum.find(view["evidence"], &(&1["kind"] == "task_plan" and &1["record_id"] == task)) ||
      latest(view["evidence"], "task_plan")
  end

  defp latest(evidence, kind) do
    evidence
    |> Enum.filter(&(&1["kind"] == kind))
    |> Enum.max_by(&{&1["observed_at_ms"], &1["id"]}, fn -> nil end)
  end
end
