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
end
