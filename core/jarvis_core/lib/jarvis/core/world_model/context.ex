defmodule Jarvis.Core.WorldModel.Context do
  @moduledoc """
  Compile a deliberately small local-brief context from retained records.
  Live heartbeat changes, job reservation and receipt settlement do not change
  this context. Changes to selected evidence or scan freshness invalidate it.
  """

  alias Jarvis.Core.WorldModel.{Continuity, History}

  @optional_budget 16_000

  def compile(view) do
    summaries = Map.get(view, "continuity_summaries", List.wrap(view["latest_history_summary"]))

    recent =
      view
      |> Map.get("interpretations", [])
      |> Enum.filter(fn row ->
        row["status"] == "accepted" and is_nil(row["correction"]) and
          row["context"]["purpose"] != "summarize_history"
      end)

    primary = Enum.take(summaries, 1)
    base = assemble(view, primary ++ Enum.take(recent, 3 - length(primary)))

    case summaries do
      [_, _] ->
        expanded = assemble(view, summaries ++ Enum.take(recent, 1))
        if fits?(expanded), do: expanded, else: base

      _ ->
        base
    end
  end

  defp assemble(view, interpretations) do
    scan = Enum.find(view["assertions"], &(&1["predicate"] == "project.scan"))
    current_scan = Enum.filter(view["evidence"], &(&1["id"] in scan["evidence_ids"]))

    selected =
      for kind <-
            ~w(enrollment activity_episode review_session checkpoint reminder task_selection user_goal user_task user_question user_correction model_question_answer resource_metadata resource_excerpt resource_focus resource_revision),
          row = latest(view["evidence"], kind),
          do: row

    selected = selected ++ current_scan ++ List.wrap(selected_plan(view))

    supporting = Enum.flat_map(interpretations, & &1["context"]["evidence"])

    questions =
      view["questions"]
      |> Continuity.compact_questions(Map.get(view, "question_groups", []))
      |> Enum.sort_by(fn question ->
        {if(question["kind"] in ~w(user_question model_question), do: 0, else: 1),
         if(question["status"] == "open", do: 0, else: 1)}
      end)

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
    selected = Enum.uniq_by(selected ++ supporting ++ progress, & &1["id"])

    base = %{
      "scan_freshness" => scan["freshness"],
      "project_id" => view["project_id"],
      "evidence" => selected,
      "consolidation" => History.summarize(selected),
      "task_plans" =>
        Enum.map(
          plans,
          &Map.take(&1, ~w(task_id readiness waiting_for readiness_evidence_ids readiness_basis))
        ),
      "interpretations" => Enum.map(interpretations, &commentary/1),
      "questions" => []
    }

    base
    |> add_packet(view, "task_resume")
    |> add_packet(view, "task_questions")
    |> add_questions(questions, view["evidence"])
  end

  # Each task packet and all its citations enter together or not at all.
  defp add_packet(base, view, key) do
    case view[key] do
      %{"evidence_ids" => refs} = packet ->
        index = Map.new(view["evidence"] ++ base["evidence"], &{&1["id"], &1})

        if Enum.all?(refs, &Map.has_key?(index, &1)) do
          evidence = Enum.uniq_by(base["evidence"] ++ Enum.map(refs, &index[&1]), & &1["id"])

          candidate =
            base
            |> Map.put(key, packet)
            |> Map.put("evidence", evidence)
            |> Map.put("consolidation", History.summarize(evidence))

          fit_packet(candidate, base)
        else
          base
        end

      _ ->
        base
    end
  end

  # Questions must carry all referenced evidence, not orphan IDs. Add each
  # question atomically with its support. Do not truncate its evidence links.
  # The final Cognition request still enforces its existing 24 KB hard limit.
  defp add_questions(base, questions, available) do
    index = Map.new(available ++ base["evidence"], &{&1["id"], &1})

    Enum.reduce_while(questions, base, fn question, acc ->
      if length(acc["questions"]) >= 8 do
        {:halt, acc}
      else
        refs =
          Map.get(question, "evidence_ids", []) ++
            Map.get(question, "resolution_evidence_ids", []) ++
            Enum.map(Map.get(question, "acquired_evidence", []), & &1["evidence_id"])

        add_question_evidence(refs, index, acc, question)
      end
    end)
  end

  defp fits?(context), do: byte_size(JSON.encode!(context)) <= @optional_budget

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

  defp fit_packet(candidate, base) do
    if fits?(candidate), do: candidate, else: base
  end

  defp add_question_evidence(refs, index, acc, question) do
    if Enum.all?(refs, &Map.has_key?(index, &1)) do
      evidence = Enum.uniq_by(acc["evidence"] ++ Enum.map(refs, &index[&1]), & &1["id"])

      candidate = %{
        acc
        | "questions" => acc["questions"] ++ [question],
          "evidence" => evidence,
          "consolidation" => History.summarize(evidence)
      }

      {:cont, if(fits?(candidate), do: candidate, else: acc)}
    else
      {:cont, acc}
    end
  end
end
