defmodule Jarvis.Core.WorldModel.Resumption do
  @moduledoc "Evidence-bound task continuation from retained records, never inferred work or authority."
  alias Jarvis.Core.WorldModel.{Acquisition, Evidence, Intent, Knowledge, Planning, Resources}

  @episode_limit 2
  @resource_limit 3
  @question_limit 3

  @doc false
  def selected(ledger, project) do
    case Intent.context(ledger, project) do
      %{"task" => %{"id" => id}} ->
        {:ok, packet} = project(ledger, project, id)
        packet

      nil ->
        nil
    end
  end

  @doc "Return a bounded task-specific packet independently of the general project page."
  def project(ledger, project, id) do
    case ledger["intent"]["tasks"][id] do
      %{"project_id" => ^project} = task -> {:ok, build(ledger, project, task)}
      _ -> {:error, :unknown_task}
    end
  end

  defp build(ledger, project, task) do
    id = task["id"]
    revision = task["revision"]
    task_record = user_record("user_task", project, task)
    goal = ledger["intent"]["goals"][task["goal_id"]]
    goal_record = if goal, do: user_record("user_goal", project, goal)

    plan = Planning.for_task(ledger, project, id)
    plan_records = Planning.evidence(ledger, project, List.wrap(plan))

    plan_ref = Enum.find(plan_records, &(&1["kind"] == "task_plan"))

    plan_view =
      plan_summary(plan, plan_ref)

    episodes =
      ledger["episodes"]
      |> Enum.filter(fn row ->
        row["project_id"] == project and get_in(row, ["task_context", "task", "id"]) == id
      end)
      |> Enum.map(&Knowledge.episode_evidence/1)
      |> newest()

    recent_episodes = Enum.take(episodes, @episode_limit)

    resources = Resources.rows(ledger, project)
    excerpts = Enum.flat_map(resources, &List.wrap(&1["excerpt"]))

    associations =
      (ledger["resource_history"] ++ excerpts)
      |> Enum.filter(fn row ->
        row["project_id"] == project and row["kind"] in ~w(resource_focus resource_excerpt) and
          task_id(row) == id
      end)
      |> newest()
      |> Enum.uniq_by(& &1["record_id"])

    {resource_views, resource_records} =
      associations
      |> Enum.take(@resource_limit)
      |> Enum.map_reduce([], fn association, evidence ->
        resource = ledger["resources"][association["record_id"]]
        {view, rows} = resource_view(resource, association, task)
        {view, rows ++ evidence}
      end)

    questions =
      ledger["intent"]["questions"]
      |> Map.values()
      |> Enum.filter(fn row ->
        row["project_id"] == project and row["task_id"] == id and row["status"] == "open"
      end)
      |> Enum.sort_by(&{&1["updated_at_ms"], &1["id"]}, :desc)

    {question_views, question_records} =
      questions
      |> Enum.take(@question_limit)
      |> Enum.map_reduce([], fn question, evidence ->
        record = user_record("user_question", project, question)

        view = %{
          "question_id" => Acquisition.user_id(project, question["id"]),
          "revision" => question["revision"],
          "evidence_id" => record["id"]
        }

        {view, [record | evidence]}
      end)

    evidence =
      Enum.uniq_by(
        [task_record] ++
          List.wrap(goal_record) ++
          plan_records ++
          recent_episodes ++
          resource_records ++ question_records,
        & &1["id"]
      )

    %{
      "project_id" => project,
      "task_id" => id,
      "task_revision" => revision,
      "task_status" => task["status"],
      "task_evidence_id" => task_record["id"],
      "goal_evidence_id" => if(goal_record, do: goal_record["id"], else: nil),
      "goal_status" => if(goal, do: goal["status"], else: nil),
      "basis" => "retained_task_context_and_user_status",
      "plan" => plan_view,
      "episodes" => Enum.map(recent_episodes, &historical_ref(&1, revision)),
      "resources" => resource_views,
      "open_user_questions" => question_views,
      "retained_counts" => %{
        "episodes" => length(episodes),
        "associated_resources" => length(associations),
        "open_user_questions" => length(questions)
      },
      "truncated" => %{
        "episodes" => length(episodes) > @episode_limit,
        "resources" => length(associations) > @resource_limit,
        "open_user_questions" => length(questions) > @question_limit
      },
      "evidence_ids" => Enum.map(evidence, & &1["id"]),
      "evidence" => evidence
    }
  end

  defp task_id(row), do: get_in(row, ~w(data task_context task id))

  defp newest(rows), do: Enum.sort_by(rows, &{&1["observed_at_ms"], &1["id"]}, :desc)

  defp user_record(kind, project, row),
    do: Evidence.new(kind, project, row["id"], row["updated_at_ms"], row)

  defp historical_ref(row, revision) do
    observed_revision = get_in(row, ~w(data task_context task revision))

    %{
      "evidence_id" => row["id"],
      "kind" => row["kind"],
      "observed_at_ms" => row["observed_at_ms"],
      "task_revision_at_observation" => observed_revision,
      "task_revision_matches" => observed_revision == revision
    }
  end

  defp resource_view(resource, association, task) do
    [metadata | excerpts] = Resources.evidence(resource)
    excerpt = Enum.find(excerpts, &(task_id(&1) == task["id"]))

    view = %{
      "resource_id" => resource["id"],
      "association" => historical_ref(association, task["revision"]),
      "associated_revision" => association["data"]["revision"],
      "last_reported_revision" => resource["revision"],
      "revision_matches_last_reported" => association["data"]["revision"] == resource["revision"],
      "metadata_evidence_id" => metadata["id"],
      "task_excerpt_evidence_id" => if(excerpt, do: excerpt["id"], else: nil),
      "task_excerpt_revision_matches" =>
        if(excerpt,
          do: historical_ref(excerpt, task["revision"])["task_revision_matches"],
          else: nil
        )
    }

    {view, [association, metadata] ++ List.wrap(excerpt)}
  end

  defp plan_summary(plan, plan_ref) do
    if plan do
      plan
      |> Map.take(~w(readiness waiting_for readiness_evidence_ids readiness_basis))
      |> Map.put("evidence_id", plan_ref["id"])
      |> Map.put("progress_evidence_ids", get_in(plan, ["progress", "evidence_ids"]) || [])
    end
  end
end
