defmodule Jarvis.WorldLoopTest do
  use ExUnit.Case, async: true

  alias Jarvis.{Cognition.Route, Host.Stream}
  alias Jarvis.Core.{Ledger, WorldModel}
  alias Jarvis.Store.SQLite

  @now 1_700_000_000_000
  @facts %{
    "branch" => "main",
    "staged" => 0,
    "modified" => 1,
    "untracked" => 0,
    "conflicted" => 0
  }
  @response %{
    "summary" => %{
      "text" => "An observation was recorded; actual task is unknown.",
      "evidence_refs" => ["e1"]
    },
    "hypotheses" => []
  }

  defmodule Scanner do
    @behaviour Jarvis.Host.Executor
    @impl true
    def scan("work", _, agent), do: {:ok, Agent.get(agent, & &1)}
  end

  defp route(response \\ @response) do
    %Route{
      id: "mock",
      mode: :test,
      destination: "in-process fixture",
      account: "fixture",
      qualified?: true,
      structured?: true,
      client:
        Inference.Client.new!(
          adapter: Inference.Adapters.Mock,
          model: "fixture",
          adapter_opts: [response_object: response]
        )
    }
  end

  defp clock_opts do
    clock = start_supervised!({Agent, fn -> @now end})
    read = fn -> Agent.get(clock, & &1) end

    {clock,
     [
       clock: read,
       wall_clock: read,
       sources: ["desktop"],
       projects: ["work", "other"],
       source_ttl_ms: 30_000
     ]}
  end

  defp advance(clock, ms), do: Agent.update(clock, &(&1 + ms))

  defp await(fun, attempts \\ 200)
  defp await(_, 0), do: flunk("world-loop operation did not settle")

  defp await(fun, attempts) do
    case fun.() do
      {:done, result} ->
        result

      :wait ->
        Process.sleep(10)
        await(fun, attempts - 1)
    end
  end

  defp interpretations(server, count) do
    await(fn ->
      {:ok, view} = Jarvis.world_model(server, "work")
      rows = view["interpretations"]

      if length(rows) == count and Enum.all?(rows, &(&1["status"] != "running")),
        do: {:done, rows},
        else: :wait
    end)
  end

  defp episode(server, clock) do
    assert {:ok, stream} = Stream.open(server, "desktop", "work")
    assert {:ok, stream} = Stream.sample(stream, :active)
    advance(clock, 2_000)
    assert {:ok, stream} = Stream.sample(stream, :idle)
    stream
  end

  defp scan(server, id) do
    assert {:ok, preview} = Jarvis.prepare_world_scan(server, "work", id)
    assert {:error, :unknown_job} = Jarvis.job(server, id)
    assert {:ok, %{status: :accepted}} = Jarvis.confirm(server, id, preview.digest)

    await(fn ->
      case Jarvis.job(server, id) do
        {:ok, %{job: %{"status" => "verified"} = job}} ->
          {:done, job}

        {:ok, %{job: %{"status" => status}}} when status not in ["pending", "running"] ->
          flunk("scan settled unexpectedly: #{status}")

        _ ->
          :wait
      end
    end)
  end

  test "material observation changes are maintained before any world-model read" do
    {clock, opts} = clock_opts()
    server = start_supervised!({Jarvis, opts})
    assert {:ok, initial} = Jarvis.world_changes(server)
    assert {:ok, stream} = Stream.open(server, "desktop", "work")
    assert {:ok, stream} = Stream.sample(stream, :active)
    assert {:ok, first} = Jarvis.world_changes(server, initial["cursor"])
    assert [%{"project_id" => "work", "kind" => "updated"}] = first["changes"]
    assert first["projects"]["other"] == initial["projects"]["other"]
    advance(clock, 1_000)
    assert {:ok, stream} = Stream.sample(stream, :active)
    assert {:ok, same} = Jarvis.world_changes(server, first["cursor"])
    assert same["changes"] == []
    assert same["cursor"] == first["cursor"]
    advance(clock, 1_000)
    assert {:ok, _} = Stream.sample(stream, :idle)
    assert {:ok, closed} = Jarvis.world_changes(server, same["cursor"])
    assert [%{"project_id" => "work"}] = closed["changes"]
    assert {:ok, view} = Jarvis.world_model(server, "work")
    assert view["semantic_revision"] == closed["projects"]["work"]
    assert length(view["episodes"]) == 1
    assert view["interpretations"] == []
    assert {:ok, %{"reset_required" => true}} = Jarvis.world_changes(server, closed["cursor"] + 1)
  end

  test "automatic local interpretation commits evidence-linked knowledge, survives SQLite restart and is deleted with history" do
    {clock, opts} = clock_opts()

    dir =
      Path.join(
        System.tmp_dir!(),
        "jarvis-world-loop-" <> Integer.to_string(System.unique_integer([:positive]))
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    opts =
      opts ++
        [
          store: {SQLite, Path.join(dir, "profile.db")},
          routes: [route()],
          test_mode: true,
          background_route: "mock"
        ]

    {:ok, server} = Jarvis.start_link(opts)

    try do
      stream = episode(server, clock)
      assert [record] = interpretations(server, 1)
      assert record["status"] == "accepted"
      assert record["basis"] == "model_interpretation"
      assert record["context"]["purpose"] == "interpret_episode"
      assert record["result"]["summary"]["evidence_ids"] == [record["context"]["anchor_id"]]
      assert {:ok, _} = Stream.sample(stream, :idle)
      assert {:ok, view} = Jarvis.world_model(server, "work")
      assert [^record] = view["interpretations"]
      assert [brief] = WorldModel.Context.compile(view)["interpretations"]
      assert brief["id"] == record["id"]
      assert {:ok, %{"interpretations" => []}} = Jarvis.world_model(server, "other")
      assert Jarvis.world_status(server)["active"] == []
    after
      GenServer.stop(server)
    end

    {:ok, restarted} = Jarvis.start_link(opts)

    try do
      assert [%{"status" => "accepted"}] = interpretations(restarted, 1)
      assert Jarvis.world_status(restarted)["active"] == []
      assert :ok = Jarvis.pause(restarted)
      assert :ok = Jarvis.clear_history(restarted, "work")

      assert {:ok, %{"episodes" => [], "interpretations" => []}} =
               Jarvis.world_model(restarted, "work")
    after
      GenServer.stop(restarted)
    end
  end

  test "reviewed acquisition resolves a durable question and interprets material scan changes only" do
    {clock, opts} = clock_opts()
    facts = start_supervised!({Agent, fn -> @facts end}, id: :facts)

    server =
      start_supervised!(
        {Jarvis,
         opts ++
           [
             routes: [route()],
             test_mode: true,
             background_route: "mock",
             executor: {Scanner, facts},
             allow_scan_without_approval: false
           ]}
      )

    assert {:ok, initial} = Jarvis.world_model(server, "work")
    question = initial["scan_question"]["question_id"]
    assert initial["scan_question"]["status"] == "open"
    assert %{"world_question" => ^question} = scan(server, "first-scan")
    assert [%{"status" => "accepted"}] = interpretations(server, 1)
    assert {:ok, fresh} = Jarvis.world_model(server, "work")

    assert %{
             "status" => "resolved",
             "question_id" => ^question,
             "last_operation_id" => "first-scan",
             "resolution_evidence_ids" => [evidence]
           } = fresh["scan_question"]

    assert {:ok, [_]} = WorldModel.Query.resolve(fresh, [evidence])
    assert {:error, :no_scan_suggestion} = Jarvis.prepare_world_scan(server, "work", "duplicate")
    advance(clock, 300_001)
    assert :ok = Jarvis.tick(server)
    assert %{"world_question" => ^question} = scan(server, "unchanged-scan")
    assert [%{"status" => "accepted"}] = interpretations(server, 1)
    advance(clock, 300_001)
    Agent.update(facts, &Map.put(&1, "modified", 2))
    assert %{"world_question" => ^question} = scan(server, "changed-scan")
    rows = interpretations(server, 2)
    assert Enum.all?(rows, &(&1["status"] == "accepted"))
    assert length(hd(rows)["context"]["evidence"]) == 2
    assert {:ok, latest} = Jarvis.world_model(server, "work")
    assert latest["scan_question"]["status"] == "resolved"
    assert latest["scan_question"]["last_operation_id"] == "changed-scan"
  end

  test "unresolvable model citations fail closed and disabling cognition prevents new work" do
    {clock, opts} = clock_opts()
    bad = put_in(@response, ["summary", "evidence_refs"], ["e2"])

    server =
      start_supervised!(
        {Jarvis, opts ++ [routes: [route(bad)], test_mode: true, background_route: "mock"]}
      )

    _ = episode(server, clock)
    assert [%{"status" => "failed", "result" => nil}] = interpretations(server, 1)
    assert :ok = Jarvis.configure_background(server, nil)
    _ = episode(server, clock)
    assert [%{"status" => "failed"}] = interpretations(server, 1)
    assert Jarvis.world_status(server)["background_route"] == nil
    legacy = Ledger.new() |> Map.drop(~w(world_knowledge scan_history))
    assert Ledger.valid?(legacy)
    assert Ledger.normalize(legacy)["world_knowledge"] == %{}
  end

  test "explicit task changes split observed intervals and durable intent survives restart" do
    {clock, opts} = clock_opts()
    dir = Path.join(System.tmp_dir!(), "jarvis-intent-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    opts = opts ++ [store: {SQLite, Path.join(dir, "profile.db")}]
    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, %{"revision" => 1}} = Jarvis.create_goal(server, "work", "g", "Finish release")
      assert {:ok, _} = Jarvis.create_task(server, "work", "a", "Compile sources", "g")
      assert {:ok, _} = Jarvis.create_task(server, "work", "b", "Review results", "g")

      assert {:error, :invalid_intent} =
               Jarvis.create_task(server, "other", "bad", "Wrong scope", "g")

      assert {:error, :task_not_selectable} = Jarvis.select_task(server, "other", "a")
      assert {:ok, _} = Jarvis.create_question(server, "work", "q", "Did tests pass?", "a")
      assert {:ok, _} = Jarvis.select_task(server, "work", "a")
      assert {:ok, stream} = Stream.open(server, "desktop", "work")
      assert {:ok, stream} = Stream.sample(stream, :active)
      advance(clock, 2_000)
      assert {:ok, stream} = Stream.sample(stream, :active)
      advance(clock, 500)
      assert {:ok, _} = Jarvis.select_task(server, "work", "b")
      assert {:ok, [first]} = Jarvis.activity_history(server, "work")
      assert first["reason"] == "task_changed"
      assert first["duration_ms"] == 2_000
      assert first["task_context"]["task"]["id"] == "a"
      refute Jarvis.snapshot(server).sources["desktop"].observing_focus?

      advance(clock, 500)
      assert {:ok, stream} = Stream.sample(stream, :active)
      advance(clock, 2_000)
      assert {:ok, _} = Stream.sample(stream, :idle)
      assert {:ok, [second, ^first]} = Jarvis.activity_history(server, "work")
      assert second["duration_ms"] == 2_000
      assert second["task_context"]["task"]["id"] == "b"

      fields = %{
        "description" => "Review results",
        "status" => "completed",
        "progress" => "User confirmed review"
      }

      assert {:error, :stale_intent_revision} = Jarvis.revise_task(server, "work", "b", 2, fields)
      assert {:ok, %{"revision" => 2}} = Jarvis.revise_task(server, "work", "b", 1, fields)
      assert {:ok, %{"selected" => nil}} = Jarvis.intent(server, "work")

      assert {:ok, %{"revision" => 2}} =
               Jarvis.revise_question(server, "work", "q", 1, %{
                 "status" => "resolved",
                 "resolution" => "User reported passing tests"
               })

      assert {:ok, view} = Jarvis.world_model(server, "work")
      assert Enum.any?(view["relations"], &(&1["predicate"] == "user_selected_context"))

      assert {:ok, %{"intent" => %{"goals" => [], "tasks" => []}}} =
               Jarvis.world_model(server, "other")
    after
      GenServer.stop(server)
    end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, %{"selected" => nil, "questions" => [%{"status" => "resolved"}]}} =
               Jarvis.intent(server, "work")

      assert {:ok, rows} = Jarvis.activity_history(server, "work")
      assert Enum.map(rows, & &1["task_context"]["task"]["id"]) == ["b", "a"]
      assert {:ok, %{"continuation" => %{"open_questions" => []}}} = Jarvis.recall(server, "work")
      assert {:error, :pause_required} = Jarvis.forget_intent(server, "work", "tasks", "a")
      assert :ok = Jarvis.pause(server)
      assert {:error, :intent_has_dependents} = Jarvis.forget_intent(server, "work", "tasks", "a")
      assert {:ok, nil} = Jarvis.forget_intent(server, "work", "questions", "q")
      assert {:ok, nil} = Jarvis.forget_intent(server, "work", "tasks", "a")
      assert {:ok, [_, scrubbed]} = Jarvis.activity_history(server, "work")
      refute Map.has_key?(scrubbed, "task_context")
      assert :ok = Jarvis.forget_project(server, "work")
      assert {:error, :unknown_project} = Jarvis.intent(server, "work")
    after
      GenServer.stop(server)
    end
  end

  test "automatic interpretation uses frozen task evidence and corrections supersede commentary" do
    {clock, opts} = clock_opts()

    server =
      start_supervised!(
        {Jarvis, opts ++ [routes: [route()], test_mode: true, background_route: "mock"]}
      )

    assert {:ok, _} = Jarvis.create_task(server, "work", "task", "Explicit test task")
    assert {:ok, _} = Jarvis.select_task(server, "work", "task")
    _ = episode(server, clock)
    assert [record] = interpretations(server, 1)
    assert record["status"] == "accepted"
    assert [evidence] = record["context"]["evidence"]
    assert evidence["data"]["task_context"]["task"]["description"] == "Explicit test task"
    assert {:ok, before} = Jarvis.world_model(server, "work")
    assert [_] = WorldModel.Context.compile(before)["interpretations"]

    assert {:error, :unknown_interpretation} =
             Jarvis.correct_interpretation(server, "other", record["id"], "Wrong scope")

    assert {:ok, %{"revision" => 1}} =
             Jarvis.correct_interpretation(
               server,
               "work",
               record["id"],
               "User clarifies: planning, not execution"
             )

    assert {:ok, %{"revision" => 2}} =
             Jarvis.revise_correction(server, "work", record["id"], 1, "Planning only")

    assert {:ok, corrected} = Jarvis.world_model(server, "work")

    assert [%{"status" => "superseded", "correction" => %{"text" => "Planning only"}}] =
             corrected["interpretations"]

    context = WorldModel.Context.compile(corrected)
    assert context["interpretations"] == []
    assert Enum.any?(context["evidence"], &(&1["kind"] == "user_correction"))
    assert context != WorldModel.Context.compile(before)

    assert :ok = Jarvis.pause(server)
    assert {:error, :task_selected} = Jarvis.forget_intent(server, "work", "tasks", "task")
    assert {:ok, nil} = Jarvis.select_task(server, "work", nil)
    assert {:ok, nil} = Jarvis.forget_intent(server, "work", "tasks", "task")

    assert {:ok, %{"interpretations" => [], "intent" => %{"corrections" => []}}} =
             Jarvis.world_model(server, "work")

    legacy = Ledger.new() |> Map.delete("intent")
    assert Ledger.valid?(legacy)
    assert Ledger.normalize(legacy)["intent"]["tasks"] == %{}
  end
end
