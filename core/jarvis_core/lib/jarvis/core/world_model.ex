defmodule Jarvis.Core.WorldModel do
  @moduledoc """
  Bounded project-scoped world-model projection over the existing committed
  ledger and live deterministic source state. No second persistence layer,
  model-written facts, raw capture, or inferred file identity. Task context
  is explicitly user-selected and recorded as such.
  """
  alias Jarvis.Contract
  alias Jarvis.Core.World

  alias Jarvis.Core.WorldModel.{
    Acquisition,
    Assistance,
    Continuity,
    Evidence,
    History,
    Graph,
    Intent,
    Knowledge,
    Planning,
    ResourceHistory,
    Resources,
    Resumption,
    TaskQuestions,
    TaskSteps,
    Temporal
  }

  @version 1
  @default_limit 16
  @max_limit 32

  def limit(opts) when is_list(opts) do
    if Keyword.keyword?(opts) and Keyword.keys(opts) in [[], [:limit]] do
      limit = Keyword.get(opts, :limit, @default_limit)

      if is_integer(limit) and limit in 1..@max_limit,
        do: {:ok, limit},
        else: {:error, :invalid_limit}
    else
      {:error, :invalid_world_query}
    end
  end

  def limit(_), do: {:error, :invalid_world_query}

  @doc false
  def project(ledger, world, project_id, now, anchor_mono, anchor_wall, limit) do
    project = Graph.entity("project", project_id, project_id)
    enrollment = Evidence.new("enrollment", project_id, project_id, nil, %{})
    row = ledger["projects"][project_id]
    scan = row["scan"]
    freshness = Temporal.scan_freshness(scan, row["scan_stale"], now)
    scan_evidence = scan_evidence(project_id, scan)
    live = live_evidence(world, project_id, anchor_mono, anchor_wall)

    {episodes, episodes_truncated} =
      select(ledger["episodes"], project_id, "ended_at_ms", limit)

    {sessions, sessions_truncated} =
      ledger["review_sessions"]
      |> Map.values()
      |> Enum.filter(&(&1["phase"] == "closed"))
      |> select(project_id, "ended_at_ms", limit)

    {checkpoints, checkpoints_truncated} =
      select(Map.values(ledger["checkpoints"]), project_id, "created_at_ms", limit)

    {reminders, reminders_truncated} =
      select(Map.values(ledger["reminders"]), project_id, "created_at_ms", limit)

    {receipts, receipts_truncated} = receipts(ledger, project_id, limit)

    history =
      Enum.map(episodes, &episode_evidence/1) ++
        Enum.map(sessions, &session_evidence/1) ++
        Enum.map(checkpoints, &checkpoint_evidence/1) ++
        Enum.map(reminders, &reminder_evidence(&1, ledger["outbox"][&1["id"]])) ++
        Enum.map(receipts, &receipt_evidence/1)

    {scans, scans_truncated} = select(ledger["scan_history"], project_id, "observed_at_ms", limit)
    intent = Intent.projection(ledger, project_id, limit)
    resource_rows = Resources.rows(ledger, project_id) |> Enum.take(limit)
    resource_evidence = Enum.flat_map(resource_rows, &Resources.evidence/1)
    resource_questions = Resources.questions(ledger, resource_rows)

    {resource_history, resource_history_truncated} =
      ResourceHistory.rows(ledger, project_id, limit)

    active_resources = ResourceHistory.active(ledger, world, project_id, anchor_mono, anchor_wall)

    interpretations =
      ledger
      |> Knowledge.records(project_id, limit)
      |> Enum.map(&Knowledge.public_record(ledger, &1))

    summaries = Knowledge.continuity_summaries(ledger, project_id)
    latest_summary = List.first(summaries)
    with_summary = Enum.uniq_by(interpretations ++ summaries, & &1["id"])

    corrections = Enum.flat_map(interpretations, &List.wrap(&1["correction"]))

    intent =
      Map.update!(intent, "corrections", &Enum.uniq_by(&1 ++ corrections, fn r -> r["id"] end))

    task_plans = Planning.view(ledger, project_id, limit)
    acquisition_plans = Acquisition.rows(ledger, project_id, limit)
    plan_evidence = Planning.evidence(ledger, project_id, task_plans)
    task_resume = Resumption.selected(ledger, project_id)
    resume_evidence = if task_resume, do: task_resume["evidence"], else: []
    task_questions = TaskQuestions.selected(ledger, project_id)
    task_question_evidence = if task_questions, do: task_questions["evidence"], else: []

    task_steps =
      if task_resume, do: TaskSteps.build(ledger, project_id, task_resume, task_questions)

    user_evidence =
      Intent.evidence(project_id, intent) ++
        Knowledge.answer_evidence(with_summary) ++
        plan_evidence

    scan_question =
      Assistance.scan_question(ledger, project_id, freshness, List.wrap(scan_evidence))

    supporting = Enum.flat_map(with_summary, & &1["context"]["evidence"])

    model_questions =
      (Knowledge.questions(ledger, project_id, limit) ++
         Enum.flat_map(summaries, &Knowledge.summary_questions/1))
      |> Enum.uniq_by(& &1["id"])

    questions =
      questions(freshness, scan_question, intent, active_resources) ++
        resource_questions ++ model_questions

    {questions, acquired} = Acquisition.decorate(ledger, project_id, questions)

    groups =
      Continuity.question_groups(project_id, questions, Acquisition.rows(ledger, project_id, 128))

    {recommended, recommendation_evidence} =
      Acquisition.recommend(ledger, project_id, questions)

    {work_samples, work_truncated} =
      select(ledger["work_samples"], project_id, "observed_at_ms", limit)

    resource_records =
      work_samples ++
        resource_evidence ++
        resource_history ++ active_resources ++ acquired ++ recommendation_evidence

    evidence =
      Enum.uniq_by(
        [enrollment] ++
          List.wrap(scan_evidence) ++
          live ++
          history ++
          scans ++
          supporting ++
          user_evidence ++
          resource_records ++
          resume_evidence ++ task_question_evidence,
        & &1["id"]
      )

    {entities, relations, record_assertions} =
      graph(
        project,
        Enum.uniq_by(live ++ history ++ user_evidence ++ resource_records, & &1["id"])
      )

    focus = focus_state(live)
    selected = Enum.filter(user_evidence, &(&1["kind"] == "task_selection"))

    assertions =
      [
        Graph.assertion(project, "project.enrolled", true, "recorded", "current", [enrollment]),
        Graph.assertion(
          project,
          "activity.focus",
          focus,
          if(focus == "unknown", do: "unknown", else: "derived"),
          focus_freshness(focus),
          live
        ),
        Graph.assertion(
          project,
          "project.scan",
          scan_value(scan),
          if(scan, do: "recorded", else: "unknown"),
          freshness,
          List.wrap(scan_evidence)
        )
      ] ++
        record_assertions ++
        [
          Graph.assertion(
            project,
            "task.selected",
            if(intent["selected"], do: intent["selected"]["task"]["id"], else: nil),
            if(selected == [], do: "unknown", else: "user_asserted"),
            if(selected == [], do: "unknown", else: "current"),
            selected
          )
        ]

    %{
      "version" => @version,
      "project_id" => project_id,
      "ledger_revision" => ledger["revision"],
      "as_of_ms" => now,
      "mode" => Atom.to_string(world.mode),
      "entities" => entities,
      "relations" => relations,
      "assertions" => assertions,
      "evidence" => evidence,
      "episodes" => refs_of(history, ["activity_episode", "review_session"]),
      "commitments" => refs_of(history, ["reminder"]),
      "receipts" => refs_of(history, ["operation_receipt"]),
      "interpretations" => interpretations,
      "latest_history_summary" => latest_summary,
      "continuity_summaries" => summaries,
      "intent" => intent,
      "task_plans" => task_plans,
      "task_resume" => if(task_resume, do: Map.delete(task_resume, "evidence"), else: nil),
      "task_questions" =>
        if(task_questions, do: Map.delete(task_questions, "evidence"), else: nil),
      "task_steps" => if(task_steps, do: Map.delete(task_steps, "evidence"), else: nil),
      "acquisition_plans" => acquisition_plans,
      "resources" => Enum.take(Resources.view(ledger, project_id), limit),
      "active_resources" => Graph.refs(active_resources),
      "resource_history" => Graph.refs(resource_history),
      "work_samples" => Graph.refs(work_samples),
      "consolidation" =>
        History.summarize(
          Enum.uniq_by(history ++ resource_history ++ resource_evidence, & &1["id"])
        ),
      "questions" => questions,
      "question_groups" => groups,
      "scan_question" => scan_question,
      "suggestions" =>
        if(scan_question["status"] == "acquiring",
          do: [],
          else: Assistance.suggestions(freshness, List.wrap(scan_evidence))
        ) ++
          resource_suggestions(resource_questions) ++
          Acquisition.suggestions(acquisition_plans) ++ recommended,
      "truncated" => %{
        "episodes" => episodes_truncated,
        "sessions" => sessions_truncated,
        "checkpoints" => checkpoints_truncated,
        "reminders" => reminders_truncated,
        "receipts" => receipts_truncated,
        "scan_history" => scans_truncated,
        "work_samples" => work_truncated,
        "resources" => length(Resources.rows(ledger, project_id)) > limit,
        "resource_history" => resource_history_truncated,
        "task_plans" => length(Planning.rows(ledger, project_id, 256)) > limit,
        "acquisition_plans" => length(Acquisition.rows(ledger, project_id, 128)) > limit
      }
    }
  end

  @doc false
  def change_key(ledger, world, now) do
    streams =
      Map.new(world.streams, fn {id, stream} ->
        {id, {World.semantic_source(stream), stream.semantic_at_ms}}
      end)

    freshness =
      Map.new(world.projects, fn id ->
        row = ledger["projects"][id]
        {id, Temporal.scan_freshness(row["scan"], row["scan_stale"], now)}
      end)

    {world.mode, world.projects, streams, freshness,
     Map.take(
       ledger,
       ~w(projects episodes review_sessions checkpoints reminders outbox jobs receipts world_knowledge scan_history work_samples intent resources resource_history task_plans acquisition_plans)
     )}
  end

  @doc false
  def scope_keys(ledger, world, now) do
    streams =
      world.streams
      |> Enum.filter(fn {_, stream} -> stream.generation && stream.project_id end)
      |> Enum.group_by(fn {_, stream} -> stream.project_id end, fn {id, stream} ->
        {id, World.semantic_source(stream), stream.semantic_at_ms}
      end)

    # Group once before rebuilding affected views. Open review progress and
    # reservation-only jobs are not part of the maintained read model.
    rows =
      [
        ledger["episodes"],
        Enum.filter(Map.values(ledger["review_sessions"]), &(&1["phase"] == "closed")),
        Map.values(ledger["checkpoints"]),
        Map.values(ledger["reminders"]),
        Map.values(ledger["world_knowledge"]),
        ledger["scan_history"],
        ledger["work_samples"],
        Map.values(ledger["resources"]),
        ledger["resource_history"],
        Map.values(ledger["task_plans"]),
        Map.values(ledger["acquisition_plans"])
      ]
      |> Enum.map(fn collection -> Enum.group_by(collection, & &1["project_id"]) end)

    operations =
      ledger["jobs"]
      |> Enum.filter(fn {id, job} ->
        ledger["receipts"][id] || job["world_question"] || job["question_ref"]
      end)
      |> Enum.group_by(fn {_, job} -> job["project_id"] end, fn {id, job} ->
        {id,
         Map.take(job, ~w(type status world_question created_at_ms question_ref resource_ref)),
         ledger["receipts"][id]}
      end)

    intent_keys = Intent.scope_keys(ledger, world.projects)

    Map.new(world.projects, fn project ->
      row = ledger["projects"][project]
      reminders = Enum.at(rows, 3)[project] || []
      outbox = Map.take(ledger["outbox"], Enum.map(reminders, & &1["id"]))

      {project,
       {world.mode, row, Temporal.scan_freshness(row["scan"], row["scan_stale"], now),
        Enum.sort(Map.get(streams, project, [])),
        Enum.map(
          rows,
          &Enum.sort_by(Map.get(&1, project, []), fn r -> r["id"] || r["task_id"] end)
        ), Enum.sort(Map.get(operations, project, [])), outbox, intent_keys[project]}}
    end)
  end

  @doc "Stable semantic identity, excluding clock and profile-wide commit bookkeeping."
  def semantic_revision(view),
    do: Contract.digest(Map.drop(view, ~w(as_of_ms ledger_revision semantic_revision)))

  defp select(rows, project, timestamp, limit) do
    rows |> Enum.filter(&(&1["project_id"] == project)) |> Temporal.recent(timestamp, limit)
  end

  defp scan_value(nil), do: nil
  defp scan_value(scan), do: Map.take(scan, ~w(branch staged modified untracked conflicted))
  defp scan_evidence(_, nil), do: nil

  defp scan_evidence(project, scan), do: Knowledge.scan_evidence(project, scan)

  defp live_evidence(%{mode: :paused}, _, _, _), do: []

  defp live_evidence(world, project, mono, wall) do
    world.streams
    |> Enum.filter(fn {_, s} ->
      s.generation != nil and s.project_id == project and s.last_seen_at_ms != nil
    end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {source, s} ->
      Evidence.new(
        "live_activity",
        project,
        source,
        max(0, wall + (s.semantic_at_ms || s.last_seen_at_ms) - mono),
        %{
          "source_id" => source,
          "session" => Atom.to_string(s.session),
          "engaged" => s.engaged,
          "observing_focus" => s.started_at_ms != nil,
          "application" => s.application
        }
      )
    end)
  end

  defp focus_state(live) do
    cond do
      Enum.any?(live, & &1["data"]["observing_focus"]) -> "observed"
      live != [] and Enum.all?(live, &(&1["data"]["engaged"] == false)) -> "not_observed"
      true -> "unknown"
    end
  end

  defp focus_freshness("unknown"), do: "unknown"
  defp focus_freshness(_), do: "current"

  defp episode_evidence(row), do: Knowledge.episode_evidence(row)

  defp session_evidence(row) do
    Evidence.new(
      "review_session",
      row["project_id"],
      row["id"],
      row["ended_at_ms"],
      Map.take(row, ~w(source_id started_at_ms ended_at_ms active_ms phase reason revision))
    )
  end

  defp checkpoint_evidence(row) do
    Evidence.new("checkpoint", row["project_id"], row["id"], row["created_at_ms"], %{})
  end

  defp reminder_evidence(row, outbox) do
    data =
      row
      |> Map.take(~w(created_at_ms due_at_ms status ready_at_ms))
      |> Map.put("delivery", if(outbox, do: outbox["delivery"], else: nil))
      |> Map.put("ack_at_ms", if(outbox, do: outbox["ack_at_ms"], else: nil))

    at = data["ack_at_ms"] || data["ready_at_ms"] || data["created_at_ms"]
    Evidence.new("reminder", row["project_id"], row["id"], at, data)
  end

  defp receipts(ledger, project, limit) do
    rows =
      for {id, job} <- ledger["jobs"],
          job["project_id"] == project,
          receipt = ledger["receipts"][id],
          do: %{
            "id" => id,
            "project_id" => project,
            "at_ms" => receipt["at_ms"],
            "status" => receipt["status"],
            "type" => job["type"]
          }

    Temporal.recent(rows, "at_ms", limit)
  end

  defp receipt_evidence(row) do
    Evidence.new(
      "operation_receipt",
      row["project_id"],
      row["id"],
      row["at_ms"],
      Map.take(row, ~w(status type))
    )
  end

  defp refs_of(rows, kinds), do: rows |> Enum.filter(&(&1["kind"] in kinds)) |> Graph.refs()

  defp graph(project, evidence) do
    {entities, relations, assertions} =
      Enum.reduce(evidence, {[project], [], []}, fn e, {entities, relations, assertions} ->
        scope = e["project_id"]
        source_id = e["data"]["source_id"]
        source = if source_id, do: Graph.entity("source", scope, source_id), else: nil

        entity =
          case e["kind"] do
            "live_activity" ->
              source

            kind when kind in ~w(resource_focus resource_revision live_resource work_sample) ->
              Graph.entity(kind, scope, e["id"])

            kind ->
              Graph.entity(kind, scope, e["record_id"])
          end

        links = [Graph.relation(project, predicate(e["kind"]), entity, [e])]

        links =
          if source && source != entity,
            do: [Graph.relation(entity, "observed_by", source, [e]) | links],
            else: links

        {linked_entities, linked_relations} = intent_links(entity, e)
        assertion = record_assertion(entity, e)

        {List.wrap(source) ++ [entity | entities] ++ linked_entities,
         links ++ relations ++ linked_relations, List.wrap(assertion) ++ assertions}
      end)

    {entities |> Enum.uniq_by(& &1["id"]) |> Enum.sort_by(& &1["id"]),
     relations |> Enum.uniq_by(& &1["id"]) |> Enum.sort_by(& &1["id"]),
     assertions |> Enum.uniq_by(& &1["id"]) |> Enum.sort_by(& &1["id"])}
  end

  defp questions(freshness, scan_question, intent, active_resources) do
    derived = Assistance.questions(freshness, scan_question)

    derived =
      if intent["selected"],
        do: Enum.reject(derived, &(&1["id"] == "task_identity")),
        else: derived

    derived =
      if active_resources == [],
        do: derived,
        else: Enum.reject(derived, &(&1["id"] == "file_identity"))

    user =
      Enum.map(intent["questions"], fn row ->
        row
        |> Map.put("basis", "user_asserted")
        |> Map.put("kind", "user_question")
        |> Map.put("question_id", Acquisition.user_id(row["project_id"], row["id"]))
      end)

    derived ++ user
  end

  defp resource_suggestions(questions) do
    for question <- questions, question["status"] in ~w(open deferred) do
      %{
        "capability" => "resource.read",
        "version" => 1,
        "reason" => "resource_excerpt_missing",
        "resource_id" => question["resource_id"],
        "revision" => question["revision"],
        "question_id" => question["question_id"],
        "evidence_ids" => question["evidence_ids"],
        "requires_review" => true
      }
    end
  end

  defp intent_links(entity, %{"kind" => kind} = e)
       when kind in ~w(resource_excerpt resource_focus resource_revision live_resource) do
    resource = Graph.entity("resource_metadata", e["project_id"], e["record_id"])
    relation = if kind == "resource_excerpt", do: "excerpt_of", else: "observation_of"
    links = [Graph.relation(entity, relation, resource, [e])]

    case get_in(e, ["data", "task_context", "task", "id"]) do
      nil ->
        {[resource], links}

      id ->
        task = Graph.entity("user_task", e["project_id"], id)
        {[resource, task], [Graph.relation(entity, "user_selected_context", task, [e]) | links]}
    end
  end

  defp intent_links(
         entity,
         %{"kind" => "activity_episode", "data" => %{"task_context" => context}} = e
       ) do
    task = Graph.entity("user_task", e["project_id"], context["task"]["id"])
    {[task], [Graph.relation(entity, "user_selected_context", task, [e])]}
  end

  defp intent_links(entity, %{"kind" => "task_selection", "data" => context} = e) do
    task = Graph.entity("user_task", e["project_id"], context["task"]["id"])
    {[task], [Graph.relation(entity, "selects_task", task, [e])]}
  end

  defp intent_links(entity, %{"kind" => "user_task", "data" => %{"goal_id" => id}} = e)
       when is_binary(id) do
    goal = Graph.entity("user_goal", e["project_id"], id)
    {[goal], [Graph.relation(entity, "contributes_to", goal, [e])]}
  end

  defp intent_links(entity, %{"kind" => "user_question", "data" => %{"task_id" => id}} = e)
       when is_binary(id) do
    task = Graph.entity("user_task", e["project_id"], id)
    {[task], [Graph.relation(entity, "concerns_task", task, [e])]}
  end

  defp intent_links(entity, %{"kind" => "task_plan", "data" => data} = e) do
    task = Graph.entity("user_task", e["project_id"], data["task_id"])

    dependencies =
      Enum.map(data["prerequisites"], &Graph.entity("user_task", e["project_id"], &1))

    links = Enum.map(dependencies, &Graph.relation(task, "requires_task", &1, [e]))
    {[task | dependencies], [Graph.relation(entity, "plans_task", task, [e]) | links]}
  end

  defp intent_links(entity, %{"kind" => "user_correction"} = e) do
    interpretation = Graph.entity("interpretation", e["project_id"], e["record_id"])
    {[interpretation], [Graph.relation(entity, "supersedes_interpretation", interpretation, [e])]}
  end

  defp intent_links(_, _), do: {[], []}

  defp predicate("work_sample"), do: "has_work_sample"
  defp predicate("model_question_answer"), do: "has_question_answer"
  defp predicate("resource_metadata"), do: "has_resource"
  defp predicate("resource_excerpt"), do: "has_resource_excerpt"
  defp predicate("resource_revision"), do: "has_resource_revision"
  defp predicate("resource_focus"), do: "has_resource_observation"
  defp predicate("live_resource"), do: "reports_active_resource"
  defp predicate("user_goal"), do: "has_goal"
  defp predicate("user_task"), do: "has_task"
  defp predicate("task_plan"), do: "has_task_plan"
  defp predicate("user_question"), do: "has_question"
  defp predicate("user_correction"), do: "has_correction"
  defp predicate("task_selection"), do: "has_task_selection"
  defp predicate("live_activity"), do: "observed_activity_from"
  defp predicate("activity_episode"), do: "has_activity_episode"
  defp predicate("review_session"), do: "has_review_session"
  defp predicate("checkpoint"), do: "has_checkpoint"
  defp predicate("reminder"), do: "has_reminder"
  defp predicate("operation_receipt"), do: "has_operation_receipt"

  defp record_assertion(entity, %{"kind" => "activity_episode"} = e),
    do: Graph.assertion(entity, "episode.boundary", e["data"], "observed", "historical", [e])

  defp record_assertion(entity, %{"kind" => "review_session"} = e),
    do: Graph.assertion(entity, "session.boundary", e["data"], "derived", "historical", [e])

  defp record_assertion(entity, %{"kind" => "checkpoint"} = e),
    do: Graph.assertion(entity, "checkpoint.recorded", true, "recorded", "current", [e])

  defp record_assertion(entity, %{"kind" => "reminder"} = e),
    do: Graph.assertion(entity, "reminder.state", e["data"], "recorded", "current", [e])

  defp record_assertion(entity, %{"kind" => "operation_receipt"} = e),
    do: Graph.assertion(entity, "operation.outcome", e["data"], "recorded", "historical", [e])

  defp record_assertion(entity, %{"kind" => kind} = e)
       when kind in ~w(user_goal user_task user_question user_correction task_selection model_question_answer task_plan),
       do: Graph.assertion(entity, "intent." <> kind, e["data"], "user_asserted", "current", [e])

  defp record_assertion(entity, %{"kind" => "work_sample"} = e),
    do:
      Graph.assertion(
        entity,
        "work.sample",
        Map.drop(e["data"], ["text"]),
        "observed",
        "historical",
        [e]
      )

  defp record_assertion(entity, %{"kind" => "resource_metadata"} = e),
    do:
      Graph.assertion(entity, "resource.last_reported", e["data"], "recorded", "historical", [e])

  defp record_assertion(entity, %{"kind" => "resource_excerpt"} = e),
    do: Graph.assertion(entity, "resource.excerpt_recorded", true, "recorded", "historical", [e])

  defp record_assertion(entity, %{"kind" => "live_resource"} = e),
    do: Graph.assertion(entity, "resource.active_report", e["data"], "observed", "current", [e])

  defp record_assertion(entity, %{"kind" => kind} = e)
       when kind in ~w(resource_focus resource_revision),
       do: Graph.assertion(entity, "resource." <> kind, e["data"], "observed", "historical", [e])

  defp record_assertion(_, _), do: nil
end
