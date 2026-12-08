defmodule Jarvis.Core.WorldModel do
  @moduledoc """
  Bounded project-scoped world-model projection over the existing committed
  ledger and live deterministic source state. No second persistence layer,
  model-written facts, raw capture, or inferred file/task identity.
  """
  alias Jarvis.Contract
  alias Jarvis.Core.World
  alias Jarvis.Core.WorldModel.{Assistance, Evidence, Graph, Knowledge, Temporal}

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
    interpretations = Knowledge.records(ledger, project_id, limit)

    scan_question =
      Assistance.scan_question(ledger, project_id, freshness, List.wrap(scan_evidence))

    supporting = Enum.flat_map(interpretations, & &1["context"]["evidence"])

    evidence =
      Enum.uniq_by(
        [enrollment] ++ List.wrap(scan_evidence) ++ live ++ history ++ scans ++ supporting,
        & &1["id"]
      )

    {entities, relations, record_assertions} = graph(project, live ++ history)
    focus = focus_state(live)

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
      ] ++ record_assertions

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
      "interpretations" =>
        Enum.map(interpretations, &Map.put(&1, "basis", "model_interpretation")),
      "questions" => Assistance.questions(freshness, scan_question),
      "scan_question" => scan_question,
      "suggestions" =>
        if(scan_question["status"] == "acquiring",
          do: [],
          else: Assistance.suggestions(freshness, List.wrap(scan_evidence))
        ),
      "truncated" => %{
        "episodes" => episodes_truncated,
        "sessions" => sessions_truncated,
        "checkpoints" => checkpoints_truncated,
        "reminders" => reminders_truncated,
        "receipts" => receipts_truncated,
        "scan_history" => scans_truncated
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
       ~w(projects episodes review_sessions checkpoints reminders outbox jobs receipts world_knowledge scan_history)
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
        ledger["scan_history"]
      ]
      |> Enum.map(fn collection -> Enum.group_by(collection, & &1["project_id"]) end)

    operations =
      ledger["jobs"]
      |> Enum.filter(fn {id, job} -> ledger["receipts"][id] || job["world_question"] end)
      |> Enum.group_by(fn {_, job} -> job["project_id"] end, fn {id, job} ->
        {id, Map.take(job, ~w(type status world_question created_at_ms)), ledger["receipts"][id]}
      end)

    Map.new(world.projects, fn project ->
      row = ledger["projects"][project]
      reminders = Enum.at(rows, 3)[project] || []
      outbox = Map.take(ledger["outbox"], Enum.map(reminders, & &1["id"]))

      {project,
       {world.mode, row, Temporal.scan_freshness(row["scan"], row["scan_stale"], now),
        Enum.sort(Map.get(streams, project, [])),
        Enum.map(rows, &Enum.sort_by(Map.get(&1, project, []), fn r -> r["id"] end)),
        Enum.sort(Map.get(operations, project, [])), outbox}}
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
          "observing_focus" => s.started_at_ms != nil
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
          if e["kind"] == "live_activity",
            do: source,
            else: Graph.entity(e["kind"], scope, e["record_id"])

        links = [Graph.relation(project, predicate(e["kind"]), entity, [e])]

        links =
          if source && source != entity,
            do: [Graph.relation(entity, "observed_by", source, [e]) | links],
            else: links

        assertion = record_assertion(entity, e)

        {List.wrap(source) ++ [entity | entities], links ++ relations,
         List.wrap(assertion) ++ assertions}
      end)

    {entities |> Enum.uniq_by(& &1["id"]) |> Enum.sort_by(& &1["id"]),
     relations |> Enum.uniq_by(& &1["id"]) |> Enum.sort_by(& &1["id"]),
     assertions |> Enum.uniq_by(& &1["id"]) |> Enum.sort_by(& &1["id"])}
  end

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

  defp record_assertion(_, _), do: nil
end
