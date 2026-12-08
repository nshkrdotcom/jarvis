defmodule Jarvis.TaskResumptionTest do
  use ExUnit.Case, async: true

  alias Jarvis.Core.WorldModel.{Context, Evidence, Query}
  alias Jarvis.Host.Stream
  alias Jarvis.Store.SQLite

  @now 1_700_000_000_000

  defmodule Reader do
    @behaviour Jarvis.Host.Executor
    @impl true
    def scan(_, _, _), do: {:error, :not_configured}

    @impl true
    def read_resource("work", "doc", revision, _, owner) do
      send(owner, {:read, revision})
      {:ok, %{"revision" => revision, "text" => "Synthetic revision #{revision}."}}
    end
  end

  defp fixture do
    dir = Path.join(System.tmp_dir!(), "jarvis-wm12-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    clock = start_supervised!({Agent, fn -> @now end})
    read = fn -> Agent.get(clock, & &1) end

    {clock,
     [
       projects: ["work", "other"],
       sources: ["desktop"],
       clock: read,
       wall_clock: read,
       store: {SQLite, Path.join(dir, "profile.db")},
       executor: {Reader, self()}
     ]}
  end

  defp advance(clock), do: Agent.update(clock, &(&1 + 1_000))

  defp interval(stream, clock, resource) do
    advance(clock)
    assert {:ok, stream} = Stream.sample(stream, :active)
    assert {:ok, stream} = Stream.resource(stream, resource, 1)
    advance(clock)
    assert {:ok, stream} = Stream.sample(stream, :idle)
    stream
  end

  defp settled(server, id, attempts \\ 200)
  defp settled(_, _, 0), do: flunk("read did not settle")

  defp settled(server, id, attempts) do
    case Jarvis.job(server, id) do
      {:ok, %{job: %{"status" => "verified"}}} ->
        :ok

      {:ok, %{job: %{"status" => status}}} when status in ~w(pending running) ->
        Process.sleep(10)
        settled(server, id, attempts - 1)

      other ->
        flunk("unexpected read outcome: #{inspect(other)}")
    end
  end

  defp read_resource(server, revision) do
    assert {:ok, preview} = Jarvis.prepare_resource_read(server, "work", "doc")

    assert {:ok, %{status: :accepted}} =
             Jarvis.confirm(server, preview.operation_id, preview.digest)

    assert_receive {:read, ^revision}, 1_000
    settled(server, preview.operation_id)
  end

  defp closed_refs(packet) do
    Enum.each(packet["evidence_ids"], fn id ->
      assert {:ok, [%{"id" => ^id}]} = Query.resolve(packet, [id])
    end)
  end

  test "resumption restores explicitly associated evidence beyond a narrow project page" do
    {clock, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, _} = Jarvis.create_goal(server, "work", "goal", "Qualify")
      assert {:ok, _} = Jarvis.create_task(server, "work", "a", "Inspect note", "goal")
      assert {:ok, _} = Jarvis.create_task(server, "work", "b", "Other work")
      assert {:ok, _} = Jarvis.create_task(server, "other", "foreign", "Other project")
      assert {:ok, _} = Jarvis.create_question(server, "work", "qa", "What changed?", "a")
      advance(clock)
      assert {:ok, _} = Jarvis.create_question(server, "work", "qb", "Other question?", "b")
      assert {:ok, _} = Jarvis.enroll_resource(server, "work", "doc", "document", "Note", 1)
      assert {:ok, _} = Jarvis.enroll_resource(server, "work", "other-doc", "file", "Other", 1)
      assert {:ok, _} = Jarvis.select_task(server, "work", "a")
      assert {:ok, stream} = Stream.open(server, "desktop", "work")
      stream = interval(stream, clock, "doc")
      assert {:ok, original} = Jarvis.task_resume(server, "work", "a")
      assert [%{"task_revision_matches" => true}] = original["episodes"]
      assert [%{"association" => %{"evidence_id" => association}}] = original["resources"]

      assert {:ok, _} =
               Jarvis.revise_task_plan(server, "work", "a", 0, %{
                 "prerequisites" => ["b"],
                 "progress" => %{"text" => "User inspected note", "evidence_ids" => [association]}
               })

      assert {:ok, _} = Jarvis.select_task(server, "work", "b")
      _stream = interval(stream, clock, "other-doc")

      assert {:ok, _} =
               Jarvis.revise_task(server, "work", "a", 1, %{
                 "description" => "Inspect updated note",
                 "status" => "active",
                 "progress" => nil
               })

      assert {:ok, packet} = Jarvis.task_resume(server, "work", "a")
      assert packet["task_revision"] == 2
      assert packet["task_status"] == "active"
      assert packet["plan"]["readiness"] == "waiting_for_prerequisites"

      assert [%{"task_revision_at_observation" => 1, "task_revision_matches" => false}] =
               packet["episodes"]

      assert [%{"resource_id" => "doc"}] = packet["resources"]
      assert [%{"revision" => 1}] = packet["open_user_questions"]
      closed_refs(packet)
      refute Enum.any?(packet["evidence"], &(&1["record_id"] in ["other-doc", "qb", "foreign"]))
      assert {:error, :unknown_task} = Jarvis.task_resume(server, "work", "foreign")
      assert {:error, :unknown_task} = Jarvis.task_resume(server, "other", "a")
      assert {:ok, %{"selected" => %{"task" => %{"id" => "b"}}}} = Jarvis.intent(server, "work")

      assert {:ok, _} = Jarvis.select_task(server, "work", "a")
      assert {:ok, view} = Jarvis.world_model(server, "work", limit: 1)
      assert view["task_resume"] == Map.delete(packet, "evidence")
      assert [%{"evidence_id" => episode}] = packet["episodes"]
      refute episode in view["episodes"]
      assert {:ok, [%{"kind" => "activity_episode"}]} = Query.resolve(view, [episode])
      context = Context.compile(view)
      assert context["task_resume"] == view["task_resume"]
      closed_refs(Map.put(context, "evidence_ids", packet["evidence_ids"]))
      refute_receive {:read, _}, 20
    after
      GenServer.stop(server)
    end
  end

  test "resource revision and history deletion invalidate task continuation across SQLite restart" do
    {clock, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    packet =
      try do
        assert {:ok, _} = Jarvis.create_task(server, "work", "a", "Inspect")
        assert {:ok, _} = Jarvis.create_task(server, "work", "b", "Read separately")
        assert {:ok, _} = Jarvis.select_task(server, "work", "a")
        assert {:ok, _} = Jarvis.enroll_resource(server, "work", "doc", "document", "Note", 1)
        assert {:ok, stream} = Stream.open(server, "desktop", "work")
        _stream = interval(stream, clock, "doc")
        assert :ok = read_resource(server, 1)
        assert {:ok, first} = Jarvis.task_resume(server, "work", "a")
        assert [%{"task_excerpt_evidence_id" => excerpt}] = first["resources"]
        assert is_binary(excerpt)

        assert {:ok, _} =
                 Jarvis.revise_task_plan(server, "work", "a", 0, %{
                   "prerequisites" => [],
                   "progress" => %{"text" => "Reviewed revision one", "evidence_ids" => [excerpt]}
                 })

        advance(clock)
        assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 2)
        assert {:ok, next} = Jarvis.task_resume(server, "work", "a")

        assert [
                 %{
                   "last_reported_revision" => 2,
                   "associated_revision" => 1,
                   "revision_matches_last_reported" => false,
                   "task_excerpt_evidence_id" => nil
                 }
               ] = next["resources"]

        assert next["plan"]["progress_evidence_ids"] == []
        assert {:error, :unknown_evidence} = Query.resolve(next, [excerpt])
        assert {:ok, _} = Jarvis.select_task(server, "work", "b")
        assert :ok = read_resource(server, 2)
        assert {:ok, ^next} = Jarvis.task_resume(server, "work", "a")
        assert {:ok, b} = Jarvis.task_resume(server, "work", "b")
        assert [%{"task_excerpt_evidence_id" => id}] = b["resources"]
        assert is_binary(id)
        next
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, ^packet} = Jarvis.task_resume(server, "work", "a")
      assert :ok = Jarvis.pause(server)
      assert :ok = Jarvis.clear_history(server, "work")
      assert {:ok, cleared} = Jarvis.task_resume(server, "work", "a")
      assert cleared["episodes"] == [] and cleared["resources"] == []
      assert cleared["plan"]["progress_evidence_ids"] == []
      assert {:ok, nil} = Jarvis.forget_intent(server, "work", "tasks", "a")
      assert {:error, :unknown_task} = Jarvis.task_resume(server, "work", "a")
    after
      GenServer.stop(server)
    end
  end

  test "task packet is bounded and the local briefing admits its complete support atomically" do
    {clock, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, _} = Jarvis.create_task(server, "work", "a", "Inspect")
      assert {:ok, _} = Jarvis.select_task(server, "work", "a")
      assert {:ok, stream} = Stream.open(server, "desktop", "work")

      Enum.reduce(1..4, stream, fn n, binding ->
        resource = "doc-#{n}"
        assert {:ok, _} = Jarvis.enroll_resource(server, "work", resource, "file", "Note", 1)
        assert {:ok, _} = Jarvis.create_question(server, "work", "q-#{n}", "What changed?", "a")
        interval(binding, clock, resource)
      end)

      assert {:ok, packet} = Jarvis.task_resume(server, "work", "a")

      assert packet["retained_counts"] == %{
               "episodes" => 4,
               "associated_resources" => 4,
               "open_user_questions" => 4
             }

      assert packet["truncated"] == %{
               "episodes" => true,
               "resources" => true,
               "open_user_questions" => true
             }

      assert length(packet["episodes"]) == 2
      assert length(packet["resources"]) == 3
      assert length(packet["open_user_questions"]) == 3
      closed_refs(packet)
    after
      GenServer.stop(server)
    end

    support =
      Evidence.new("resource_excerpt", "work", "doc", @now, %{
        "text" => String.duplicate("x", 17_000)
      })

    packet = %{"evidence_ids" => [support["id"]], "task_id" => "a"}

    view = %{
      "project_id" => "work",
      "assertions" => [
        %{"predicate" => "project.scan", "freshness" => "unknown", "evidence_ids" => []}
      ],
      "evidence" => [],
      "questions" => [],
      "task_resume" => packet
    }

    refute Map.has_key?(Context.compile(view), "task_resume")
    # Use a support kind not automatically chosen by the general brief.
    support = Evidence.new("packet_fixture", "work", "doc", @now, support["data"])

    view = %{
      view
      | "evidence" => [support],
        "task_resume" => %{"evidence_ids" => [support["id"]], "task_id" => "a"}
    }

    compiled = Context.compile(view)
    refute Map.has_key?(compiled, "task_resume")
    assert compiled["evidence"] == []
  end

  test "task questions retain reviewed drafts and candidate evidence without resolving the question" do
    {clock, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    packet =
      try do
        assert {:ok, _} = Jarvis.create_task(server, "work", "a", "Review")
        assert {:ok, _} = Jarvis.create_task(server, "work", "b", "Other")
        assert {:ok, _} = Jarvis.select_task(server, "work", "a")
        assert {:ok, _} = Jarvis.create_question(server, "work", "qa", "What changed?", "a")
        assert {:ok, _} = Jarvis.enroll_resource(server, "work", "doc", "document", "Note", 1)
        assert {:ok, stream} = Stream.open(server, "desktop", "work")
        _stream = interval(stream, clock, "doc")
        advance(clock)
        assert {:ok, _} = Jarvis.create_question(server, "work", "qb", "Other?", "b")
        assert {:ok, packet} = Jarvis.task_questions(server, "work", "a")
        assert [q] = packet["questions"]
        id = q["question_id"]
        assert q["basis"] == "explicit_user_task"
        assert [%{"requires_review" => true, "resource_id" => "doc"}] = q["suggestions"]
        closed_refs(packet)

        assert {:ok, draft} = Jarvis.plan_question_read(server, "work", id, 1, "doc", 1)
        assert {:ok, planned} = Jarvis.task_questions(server, "work", "a")
        assert [q] = planned["questions"]
        assert [%{"plan_id" => plan_id, "requires_review" => true}] = q["read_drafts"]
        assert plan_id == draft["id"]
        assert q["suggestions"] == [] and q["last_acquisition"] == nil
        refute_receive {:read, _}, 20
        assert {:ok, preview} = Jarvis.prepare_planned_read(server, "work", plan_id)
        refute_receive {:read, _}, 20

        assert {:ok, %{status: :accepted}} =
                 Jarvis.confirm(server, preview.operation_id, preview.digest)

        assert_receive {:read, 1}, 1_000
        settled(server, preview.operation_id)
        assert {:ok, acquired} = Jarvis.task_questions(server, "work", "a")
        assert [q] = acquired["questions"]
        assert q["status"] == "open" and q["resolution"] == nil and q["read_drafts"] == []

        assert [%{"evidence_id" => excerpt, "question_revision_matches" => true}] =
                 q["acquired_evidence"]

        assert q["last_acquisition"]["status"] == "verified"
        closed_refs(acquired)
        assert {:ok, view} = Jarvis.world_model(server, "work", limit: 1)
        assert view["task_questions"] == Map.delete(acquired, "evidence")
        assert Context.compile(view)["task_questions"] == view["task_questions"]
        assert {:error, :unknown_task} = Jarvis.task_questions(server, "other", "a")

        assert {:ok, %{"questions" => [%{"text" => "Other?"}]}} =
                 Jarvis.task_questions(server, "work", "b")

        advance(clock)
        assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 2)
        assert {:ok, stale} = Jarvis.task_questions(server, "work", "a")
        assert [q] = stale["questions"]
        assert q["acquired_evidence"] == []
        refute q["last_acquisition"]["resource_revision_matches"]
        assert {:error, :unknown_evidence} = Query.resolve(stale, [excerpt])
        assert {:ok, _} = Jarvis.plan_question_read(server, "work", id, 1, "doc", 2)

        assert {:ok, _} =
                 Jarvis.revise_question(server, "work", "qa", 1, %{
                   "status" => "resolved",
                   "resolution" => "User answered."
                 })

        assert {:ok, final} = Jarvis.task_questions(server, "work", "a")
        assert [q] = final["questions"]
        assert q["status"] == "resolved" and q["read_drafts"] == []
        assert q["resolution_basis"] == "user_asserted"
        refute q["last_acquisition"]["question_revision_matches"]
        closed_refs(final)
        final
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, ^packet} = Jarvis.task_questions(server, "work", "a")
      assert :ok = Jarvis.pause(server)
      assert :ok = Jarvis.clear_history(server, "work")
      assert {:ok, cleared} = Jarvis.task_questions(server, "work", "a")

      assert [%{"status" => "resolved", "acquired_evidence" => [], "read_drafts" => []}] =
               cleared["questions"]

      closed_refs(cleared)
    after
      GenServer.stop(server)
    end
  end

  test "model questions require every original citation to refer to the same explicit task" do
    alias Jarvis.Core.Ledger
    alias Jarvis.Core.WorldModel.{History, Intent, Interpretation, Knowledge, TaskQuestions}
    alias Jarvis.Cognition.Route

    ledger = Ledger.new() |> Ledger.enroll("work")

    {:ok, ledger, _} =
      Intent.apply(
        ledger,
        "work",
        {:create, "tasks", "a", %{"description" => "Review", "goal_id" => nil}},
        @now
      )

    {:ok, ledger, _} =
      Intent.apply(
        ledger,
        "work",
        {:create, "tasks", "b", %{"description" => "Other", "goal_id" => nil}},
        @now
      )

    {:ok, ledger, _} = Intent.apply(ledger, "work", {:select, "a"}, @now)
    a = Intent.context(ledger, "work")
    {:ok, ledger, _} = Intent.apply(ledger, "work", {:select, "b"}, @now + 2_000)
    b = Intent.context(ledger, "work")

    episodes =
      Enum.map([{a, 1}, {b, 2}], fn {task_context, n} ->
        %{
          "id" => "episode-#{n}",
          "project_id" => "work",
          "source_id" => "desktop",
          "started_at_ms" => @now + n * 2_000 - 1_000,
          "ended_at_ms" => @now + n * 2_000,
          "duration_ms" => 1_000,
          "reason" => "session_inactive",
          "task_context" => task_context
        }
      end)

    ledger = Map.put(ledger, "episodes", episodes)
    assert {:ok, context} = History.summary_context(ledger, "work", @now, @now + 10_000)
    assert Enum.map(context["evidence"], &get_in(&1, ~w(data task_context task id))) == ["b", "a"]

    response = %{
      "summary" => %{"text" => "Two observations", "evidence_refs" => "e1,e2"},
      "hypotheses" => [],
      "questions" => [
        %{"text" => "Only task A?", "evidence_refs" => "e2"},
        %{"text" => "Both tasks?", "evidence_refs" => "e1,e2"},
        %{"text" => "Only task B?", "evidence_refs" => "e1"}
      ]
    }

    assert {:ok, result} = Interpretation.reconcile(context, response)

    route = %Route{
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

    assert {:ok, ledger} = Knowledge.start(ledger, context, route, @now + 5_000)
    ledger = Knowledge.settle(ledger, context["id"], "accepted", result, @now + 5_001)
    assert Ledger.valid?(ledger)
    assert {:ok, a_packet} = TaskQuestions.project(ledger, "work", "a")

    assert [
             %{
               "text" => "Only task A?",
               "task_revisions_at_citation" => [1],
               "original_task_revisions_match" => true
             } = q
           ] = a_packet["questions"]

    assert {:ok, b_packet} = TaskQuestions.project(ledger, "work", "b")
    assert [%{"text" => "Only task B?"}] = b_packet["questions"]
    assert q["suggestions"] == []
    closed_refs(a_packet)

    assert {:ok, ledger, _} =
             Knowledge.revise_question(
               ledger,
               "work",
               q["question_id"],
               0,
               %{"status" => "resolved", "resolution" => "User answer"},
               @now + 6_000
             )

    assert {:ok, ledger, _} =
             Intent.apply(
               ledger,
               "work",
               {:revise, "tasks", "a", 1,
                %{"description" => "Revised", "status" => "active", "progress" => nil}},
               @now + 7_000
             )

    assert {:ok, next} = TaskQuestions.project(ledger, "work", "a")

    assert [
             %{
               "status" => "resolved",
               "original_task_revisions_match" => false,
               "resolution_evidence_ids" => [id]
             }
           ] = next["questions"]

    assert {:ok, [%{"kind" => "model_question_answer"}]} = Query.resolve(next, [id])

    assert {:ok, ledger, _} =
             Intent.apply(
               ledger,
               "work",
               {:correct, context["id"], "User correction"},
               @now + 8_000
             )

    assert {:ok, %{"questions" => []}} = TaskQuestions.project(ledger, "work", "a")
    assert {:ok, %{"questions" => []}} = TaskQuestions.project(ledger, "work", "b")
  end

  test "task question projection is bounded and independently admitted with complete support" do
    {clock, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, _} = Jarvis.create_task(server, "work", "a", "Review")
      assert {:ok, _} = Jarvis.select_task(server, "work", "a")

      for n <- 1..5 do
        advance(clock)
        assert {:ok, _} = Jarvis.create_question(server, "work", "q-#{n}", "Question #{n}?", "a")
      end

      assert {:ok, _} =
               Jarvis.revise_question(server, "work", "q-5", 1, %{
                 "status" => "deferred",
                 "resolution" => nil
               })

      assert {:ok, _} =
               Jarvis.revise_question(server, "work", "q-4", 1, %{
                 "status" => "resolved",
                 "resolution" => "Answer"
               })

      assert {:ok, packet} = Jarvis.task_questions(server, "work", "a")
      assert packet["retained_counts"] == %{"open" => 3, "deferred" => 1, "resolved" => 1}
      assert packet["truncated"]

      assert Enum.map(packet["questions"], & &1["text"]) == [
               "Question 3?",
               "Question 2?",
               "Question 1?"
             ]

      closed_refs(packet)
      assert {:ok, view} = Jarvis.world_model(server, "work", limit: 1)
      assert Context.compile(view)["task_questions"] == view["task_questions"]
      assert Context.compile(view)["task_resume"] == view["task_resume"]
      missing = put_in(view, ["task_questions", "evidence_ids"], ["absent"])
      compiled = Context.compile(missing)
      refute Map.has_key?(compiled, "task_questions")
      assert compiled["task_resume"] == view["task_resume"]
    after
      GenServer.stop(server)
    end
  end

  defmodule HeldReader do
    @behaviour Jarvis.Host.Executor
    @impl true
    def scan(_, _, _), do: {:error, :not_configured}

    @impl true
    def read_resource("work", "doc", revision, _, owner) do
      send(owner, {:held_read, self(), revision})

      receive do
        :release -> {:ok, %{"revision" => revision, "text" => "Held synthetic excerpt."}}
      after
        5_000 -> {:error, :fixture_timeout}
      end
    end
  end

  defp draft_fixture(server) do
    assert {:ok, _} = Jarvis.create_task(server, "work", "a", "Review note")
    assert {:ok, _} = Jarvis.create_task(server, "work", "b", "Prerequisite")
    assert {:ok, _} = Jarvis.select_task(server, "work", "a")
    assert {:ok, _} = Jarvis.enroll_resource(server, "work", "doc", "document", "Note", 1)
    assert {:ok, _} = Jarvis.create_question(server, "work", "qa", "What changed?", "a")
    id = Jarvis.Core.WorldModel.Acquisition.user_id("work", "qa")
    assert {:ok, _} = Jarvis.plan_question_read(server, "work", id, 1, "doc", 1)
    id
  end

  defp saved_step(server) do
    assert {:ok, packet} = Jarvis.task_steps(server, "work", "a")

    assert %{"id" => id, "can_prepare_review" => true} =
             Enum.find(packet["steps"], &(&1["kind"] == "review_saved_read"))

    closed_refs(packet)
    id
  end

  test "task steps are scoped, advisory and exact reviewed reads remain consent bound" do
    {_, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    try do
      question = draft_fixture(server)
      first = saved_step(server)
      assert {:error, :unknown_task} = Jarvis.task_steps(server, "other", "a")
      assert {:ok, packet} = Jarvis.task_steps(server, "work", "a")
      assert {:ok, view} = Jarvis.world_model(server, "work", limit: 1)
      assert view["task_steps"] == Map.delete(packet, "evidence")
      closed_refs(Map.put(view, "evidence_ids", packet["evidence_ids"]))
      assert [%{"id" => advisory}] = Enum.filter(packet["steps"], &(&1["kind"] == "ask_user"))

      assert {:error, :task_step_not_reviewable} =
               Jarvis.prepare_task_step(server, "work", "a", advisory)

      assert {:ok, _} =
               Jarvis.revise_task_plan(server, "work", "a", 0, %{
                 "prerequisites" => ["b"],
                 "progress" => nil
               })

      assert {:ok, blocked} = Jarvis.task_steps(server, "work", "a")
      assert blocked["readiness"] == "waiting_for_prerequisites"

      assert [%{"kind" => "review_prerequisites", "target" => %{"waiting_for" => ["b"]}}] =
               blocked["steps"]

      closed_refs(blocked)

      assert {:error, :task_step_not_reviewable} =
               Jarvis.prepare_task_step(server, "work", "a", first)

      assert {:ok, _} =
               Jarvis.revise_task(server, "work", "b", 1, %{
                 "description" => "Prerequisite",
                 "status" => "completed",
                 "progress" => nil
               })

      current = saved_step(server)
      refute first == current
      assert {:ok, preview} = Jarvis.prepare_task_step(server, "work", "a", current)
      assert {:error, :unknown_job} = Jarvis.job(server, preview.operation_id)
      refute_receive {:read, _}, 20

      assert {:ok, %{status: :accepted}} =
               Jarvis.confirm(server, preview.operation_id, preview.digest)

      assert_receive {:read, 1}, 1_000
      settled(server, preview.operation_id)
      assert {:ok, acquired} = Jarvis.task_steps(server, "work", "a")

      assert [
               %{
                 "kind" => "consider_candidate_evidence",
                 "can_prepare_review" => false,
                 "target" => %{"question_id" => ^question, "candidate_evidence_ids" => [excerpt]}
               }
             ] = acquired["steps"]

      assert {:ok, [%{"kind" => "resource_excerpt"}]} = Query.resolve(acquired, [excerpt])
      assert {:ok, questions} = Jarvis.task_questions(server, "work", "a")
      assert [%{"status" => "open", "resolution" => nil}] = questions["questions"]
      closed_refs(acquired)
    after
      GenServer.stop(server)
    end
  end

  test "displayed frame review requires the current scoped token and still requires confirmation" do
    alias Jarvis.Host.Presentation
    {_, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    try do
      draft_fixture(server)
      assert {:ok, cache} = Presentation.open(server, "work", 10_000)
      assert {:ok, :replace, cache} = Presentation.poll(cache)
      token = cache.token
      id = saved_step(server)
      assert {:ok, %{"token" => other}} = Jarvis.host_frame(server, "other")

      assert {:error, :stale_host_frame} =
               Jarvis.prepare_frame_step(server, "work", other, "a", id, "wrong-scope")

      assert {:ok, _} = Jarvis.create_task(server, "other", "elsewhere", "Unrelated")
      assert {:ok, :unchanged, cache} = Presentation.poll(cache)
      assert cache.token == token
      assert {:ok, _} = Jarvis.create_question(server, "work", "extra", "Another?", "a")

      assert {:error, :stale_host_frame, cache} = Presentation.prepare(cache, id, "stale")
      assert cache.token == nil and cache.view == nil
      assert {:error, :unknown_job} = Jarvis.job(server, "stale")
      assert {:ok, :replace, cache} = Presentation.poll(cache)
      id = saved_step(server)

      assert {:ok, preview, cache} = Presentation.prepare(cache, id, "current")
      assert {:error, :unknown_job} = Jarvis.job(server, preview.operation_id)
      refute_receive {:read, _}, 20
      assert :ok = Jarvis.pause(server)
      assert {:clear, "paused", _} = Presentation.poll(cache)
      assert {:error, _} = Jarvis.confirm(server, preview.operation_id, preview.digest)
      refute_receive {:read, _}, 20

      assert :ok = Jarvis.resume(server)

      assert {:error, :stale_host_frame} =
               Jarvis.prepare_frame_step(server, "work", cache.token, "a", id, "old-session")
    after
      GenServer.stop(server)
    end
  end

  test "same-clock selection round trip revokes a guarded preview and a late read" do
    {_, opts} = fixture()
    opts = Keyword.put(opts, :executor, {HeldReader, self()})
    {:ok, server} = Jarvis.start_link(opts)

    try do
      draft_fixture(server)
      id = saved_step(server)
      assert {:ok, preview} = Jarvis.prepare_task_step(server, "work", "a", id)
      assert {:ok, _} = Jarvis.select_task(server, "work", "b")
      assert {:ok, unselected} = Jarvis.task_steps(server, "work", "a")
      assert unselected["selected"] == false
      refute Enum.any?(unselected["steps"], & &1["can_prepare_review"])
      assert {:ok, _} = Jarvis.select_task(server, "work", "a")

      assert {:error, :task_step_changed} =
               Jarvis.confirm(server, preview.operation_id, preview.digest)

      refute_receive {:held_read, _, _}, 20
      id = saved_step(server)
      assert {:ok, read} = Jarvis.prepare_task_step(server, "work", "a", id)
      assert {:ok, %{status: :accepted}} = Jarvis.confirm(server, read.operation_id, read.digest)
      assert_receive {:held_read, worker, 1}, 1_000
      assert {:ok, _} = Jarvis.select_task(server, "work", "b")
      assert {:ok, _} = Jarvis.select_task(server, "work", "a")
      send(worker, :release)
      assert :ok = await_failed(server, read.operation_id, 200)
      assert {:ok, packet} = Jarvis.task_questions(server, "work", "a")

      assert [
               %{
                 "status" => "open",
                 "acquired_evidence" => [],
                 "last_acquisition" => %{"status" => "failed"}
               }
             ] = packet["questions"]

      assert is_binary(saved_step(server))
    after
      GenServer.stop(server)
    end
  end

  defp await_failed(_, _, 0), do: flunk("read did not fail")

  defp await_failed(server, id, remaining) do
    case Jarvis.job(server, id) do
      {:ok, %{job: %{"status" => "failed"}}} ->
        :ok

      {:ok, %{job: %{"status" => status}}} when status in ~w(pending running) ->
        Process.sleep(10)
        await_failed(server, id, remaining - 1)

      other ->
        flunk("unexpected read outcome: #{inspect(other)}")
    end
  end

  test "task step projection survives restart but old reviews and stale revisions do not" do
    {clock, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    {packet, preview} =
      try do
        draft_fixture(server)
        id = saved_step(server)
        assert {:ok, packet} = Jarvis.task_steps(server, "work", "a")
        assert {:ok, preview} = Jarvis.prepare_task_step(server, "work", "a", id)
        {packet, preview}
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, ^packet} = Jarvis.task_steps(server, "work", "a")

      assert {:error, :unknown_preview} =
               Jarvis.confirm(server, preview.operation_id, preview.digest)

      id = saved_step(server)
      advance(clock)
      assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 2)

      assert {:error, :task_step_not_reviewable} =
               Jarvis.prepare_task_step(server, "work", "a", id)

      assert {:ok, next} = Jarvis.task_steps(server, "work", "a")
      assert [%{"kind" => "ask_user"}] = next["steps"]
      closed_refs(next)
      refute_receive {:read, _}, 20
    after
      GenServer.stop(server)
    end
  end
end
