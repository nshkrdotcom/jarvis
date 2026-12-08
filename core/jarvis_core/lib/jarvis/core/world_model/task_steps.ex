defmodule Jarvis.Core.WorldModel.TaskSteps do
  @moduledoc "Bounded advisory continuation steps; only saved reads can enter explicit preview review."
  alias Jarvis.Contract
  alias Jarvis.Core.WorldModel.{Acquisition, Intent, Planning, Resumption, TaskQuestions}

  @limit 6

  def project(ledger, project, task) do
    with {:ok, resume} <- Resumption.project(ledger, project, task),
         {:ok, questions} <- TaskQuestions.project(ledger, project, task) do
      {:ok, build(ledger, project, resume, questions)}
    end
  end

  @doc false
  def build(ledger, project, resume, questions) do
    task = resume["task_id"]
    selected = get_in(Intent.context(ledger, project), ~w(task id)) == task
    readiness = readiness(resume)
    task_refs = [resume["task_evidence_id"]]
    plan_refs = plan_refs(resume)
    scope_refs = Enum.uniq(task_refs ++ plan_refs ++ List.wrap(resume["goal_evidence_id"]))
    guard = guard(ledger, project, task)

    candidates =
      case readiness do
        "ready" ->
          Enum.flat_map(questions["questions"], &question_steps(&1, selected))

        "waiting_for_prerequisites" ->
          [step("review_prerequisites", %{"waiting_for" => resume["plan"]["waiting_for"]}, [])]

        _ ->
          [step("review_task_status", %{"status" => resume["task_status"]}, [])]
      end

    candidates =
      if readiness == "ready" and not selected do
        [step("select_task", %{}, []) | candidates]
      else
        candidates
      end

    steps =
      candidates
      |> Enum.take(@limit)
      |> Enum.map(fn row ->
        row = Map.update!(row, "evidence_ids", &Enum.uniq(scope_refs ++ &1))
        Map.put(row, "id", Contract.digest({:task_step, project, task, guard, row}))
      end)

    refs = Enum.uniq(scope_refs ++ Enum.flat_map(steps, & &1["evidence_ids"]))
    index = Map.new(resume["evidence"] ++ questions["evidence"], &{&1["id"], &1})

    %{
      "project_id" => project,
      "task_id" => task,
      "task_revision" => resume["task_revision"],
      "selected" => selected,
      "readiness" => readiness,
      "basis" => "advisory_retained_task_state",
      "steps" => steps,
      "truncated" => questions["truncated"] or length(candidates) > @limit,
      "evidence_ids" => refs,
      "evidence" => Enum.map(refs, &Map.fetch!(index, &1))
    }
  end

  defp readiness(%{"plan" => %{"readiness" => value}}), do: value
  defp readiness(%{"task_status" => "blocked"}), do: "user_blocked"
  defp readiness(%{"task_status" => status}) when status in ~w(accepted active), do: "ready"
  defp readiness(_), do: "inactive"

  defp plan_refs(%{"plan" => nil}), do: []

  defp plan_refs(%{"plan" => plan}),
    do: [plan["evidence_id"] | plan["readiness_evidence_ids"]]

  defp step(kind, target, refs, preparable \\ false) do
    %{
      "kind" => kind,
      "target" => target,
      "evidence_ids" => refs,
      "can_prepare_review" => preparable,
      "requires_user_action" => true
    }
  end

  defp question_steps(%{"status" => "open"} = q, selected) do
    target = %{"question_id" => q["question_id"], "question_revision" => q["revision"]}
    refs = q["evidence_ids"]

    acquired =
      Enum.filter(q["acquired_evidence"], fn row ->
        row["question_revision_matches"] and row["task_revision_matches"]
      end)

    drafts =
      Enum.map(q["read_drafts"], fn draft ->
        step(
          "review_saved_read",
          Map.merge(target, Map.take(draft, ~w(plan_id resource_id resource_revision))),
          refs ++ [draft["metadata_evidence_id"]],
          selected
        )
      end)

    suggestions =
      Enum.map(q["suggestions"], fn suggestion ->
        step(
          "consider_read_target",
          Map.merge(target, %{
            "resource_id" => suggestion["resource_id"],
            "resource_revision" => suggestion["revision"]
          }),
          refs ++ suggestion["evidence_ids"]
        )
      end)

    answer =
      if acquired == [] do
        step("ask_user", target, refs)
      else
        ids = Enum.map(acquired, & &1["evidence_id"])

        step(
          "consider_candidate_evidence",
          Map.put(target, "candidate_evidence_ids", ids),
          refs ++ ids
        )
      end

    [answer | drafts ++ suggestions]
  end

  defp question_steps(_, _), do: []

  # Frozen user context and exact prerequisite rows, not a global ledger revision.
  # Unrelated activity does not invalidate a task step.
  defp guard(ledger, project, task) do
    row = ledger["intent"]["tasks"][task]
    plan = Planning.for_task(ledger, project, task)
    goal = ledger["intent"]["goals"][row["goal_id"]]
    Contract.digest({row, goal, plan, Intent.context(ledger, project)})
  end

  @doc false
  def bind(ledger, project, task, id) do
    with {:ok, packet} <- project(ledger, project, task),
         %{"kind" => "review_saved_read", "can_prepare_review" => true, "target" => target} <-
           Enum.find(packet["steps"], &(&1["id"] == id)),
         {:ok, row} <- Acquisition.fetch_plan(ledger, project, target["plan_id"]) do
      ref = %{
        "task_id" => task,
        "step_id" => id,
        "plan_id" => row["id"],
        "guard" => guard(ledger, project, task)
      }

      {:ok, ref, row}
    else
      {:error, _} = error -> error
      _ -> {:error, :task_step_not_reviewable}
    end
  end

  @doc false
  def check(_, _, nil), do: :ok
  def check(_, _, :invalid), do: {:error, :task_step_changed}

  def check(ledger, project, ref) do
    task = ref["task_id"]

    with %{"task" => %{"id" => ^task}} <- Intent.context(ledger, project),
         true <- guard(ledger, project, task) == ref["guard"],
         {:ok, _} <- Acquisition.fetch_plan(ledger, project, ref["plan_id"]) do
      :ok
    else
      _ -> {:error, :task_step_changed}
    end
  end
end
