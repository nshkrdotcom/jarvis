defmodule Jarvis.TaskPlanningTest do
  use ExUnit.Case, async: true

  alias Jarvis.Core.Ledger
  alias Jarvis.Core.WorldModel.{Context, Query}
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
      {:ok, %{"revision" => revision, "text" => "Synthetic qualification evidence."}}
    end

    def read_resource(_, _, _, _, _), do: {:error, :unknown_resource}
  end

  defp fixture do
    dir = Path.join(System.tmp_dir!(), "jarvis-wm06-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    [
      projects: ["work", "other"],
      sources: ["desktop"],
      clock: fn -> @now end,
      wall_clock: fn -> @now end,
      store: {SQLite, Path.join(dir, "profile.db")},
      executor: {Reader, self()}
    ]
  end

  defp fields(prerequisites, progress \\ nil),
    do: %{"prerequisites" => prerequisites, "progress" => progress}

  defp settled(server, id, attempts \\ 200)
  defp settled(_, _, 0), do: flunk("reviewed read did not settle")

  defp settled(server, id, attempts) do
    case Jarvis.job(server, id) do
      {:ok, %{job: %{"status" => status}} = value} when status not in ~w(pending running) ->
        value

      _ ->
        Process.sleep(10)
        settled(server, id, attempts - 1)
    end
  end

  test "revision-controlled task plans reject cycles and derive readiness across restart" do
    opts = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, _} = Jarvis.create_task(server, "work", "a", "Qualify")
      assert {:ok, _} = Jarvis.create_task(server, "work", "b", "Prepare")
      assert {:ok, _} = Jarvis.create_task(server, "work", "c", "Review")
      assert {:ok, _} = Jarvis.create_task(server, "other", "x", "Unrelated")

      assert {:error, :invalid_prerequisites} =
               Jarvis.revise_task_plan(server, "work", "a", 0, fields(["x"]))

      assert {:ok, %{"revision" => 1}} =
               Jarvis.revise_task_plan(server, "work", "a", 0, fields(["b"]))

      assert {:ok, _} = Jarvis.revise_task_plan(server, "work", "b", 0, fields(["c"]))

      assert {:error, :task_dependency_cycle} =
               Jarvis.revise_task_plan(server, "work", "c", 0, fields(["a"]))

      assert {:error, :stale_plan_revision} =
               Jarvis.revise_task_plan(server, "work", "a", 0, fields([]))

      assert {:ok, %{"revision" => 1}} =
               Jarvis.revise_task_plan(server, "work", "a", 1, fields(["b"]))

      assert {:ok, view} = Jarvis.world_model(server, "work")
      assert Enum.any?(view["relations"], &(&1["predicate"] == "requires_task"))
      assert {:ok, plans} = Jarvis.task_plans(server, "work")
      assert Enum.all?(plans, &(&1["readiness"] == "waiting_for_prerequisites"))

      assert Enum.all?(plans, fn plan ->
               match?({:ok, _}, Query.resolve(view, plan["readiness_evidence_ids"]))
             end)

      assert {:ok, []} = Jarvis.task_plans(server, "other")

      assert {:ok, _} =
               Jarvis.revise_task(server, "work", "b", 1, %{
                 "description" => "Prepare",
                 "status" => "completed",
                 "progress" => nil
               })

      assert {:ok, plans} = Jarvis.task_plans(server, "work")
      assert Enum.find(plans, &(&1["task_id"] == "a"))["readiness"] == "ready"
      assert :ok = Jarvis.pause(server)
      assert {:error, :intent_has_dependents} = Jarvis.forget_intent(server, "work", "tasks", "b")
    after
      GenServer.stop(server)
    end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, plans} = Jarvis.task_plans(server, "work")
      assert Enum.find(plans, &(&1["task_id"] == "a"))["readiness"] == "ready"

      assert {:ok, _} =
               Jarvis.revise_task(server, "work", "b", 2, %{
                 "description" => "Prepare",
                 "status" => "active",
                 "progress" => nil
               })

      assert {:ok, plans} = Jarvis.task_plans(server, "work")
      assert Enum.find(plans, &(&1["task_id"] == "a"))["waiting_for"] == ["b"]
      assert :ok = Jarvis.pause(server)
      assert {:ok, _} = Jarvis.revise_task_plan(server, "work", "a", 1, fields([]))
      assert {:ok, nil} = Jarvis.forget_intent(server, "work", "tasks", "b")
      assert {:ok, [%{"task_id" => "a"}]} = Jarvis.task_plans(server, "work")
    after
      GenServer.stop(server)
    end
  end

  test "task-associated history suggests a read and supports a user note until history is cleared" do
    opts = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, _} = Jarvis.create_task(server, "work", "task", "Inspect notes")
      assert {:ok, _} = Jarvis.select_task(server, "work", "task")
      assert {:ok, _} = Jarvis.create_question(server, "work", "q", "What changed?", "task")
      assert {:ok, _} = Jarvis.enroll_resource(server, "work", "doc", "document", "Note", 1)
      assert {:ok, stream} = Stream.open(server, "desktop", "work")
      assert {:ok, stream} = Stream.sample(stream, :active)
      assert {:ok, _} = Stream.resource(stream, "doc", 1)
      assert {:ok, view} = Jarvis.world_model(server, "work")

      suggestion =
        Enum.find(view["suggestions"], &(&1["reason"] == "historical_task_resource_association"))

      assert suggestion["resource_id"] == "doc"
      assert suggestion["requires_review"]
      assert {:ok, _} = Query.resolve(view, suggestion["evidence_ids"])
      assert {:ok, []} = Jarvis.task_plans(server, "work")
      refute_receive {:read, _}, 20

      [id] = view["resource_history"]
      progress = %{"text" => "User inspected the note", "evidence_ids" => [id]}

      assert {:error, :invalid_progress_evidence} =
               Jarvis.revise_task_plan(
                 server,
                 "work",
                 "task",
                 0,
                 fields([], %{"text" => "Unsupported", "evidence_ids" => ["absent"]})
               )

      assert {:ok, %{"revision" => 1}} =
               Jarvis.revise_task_plan(server, "work", "task", 0, fields([], progress))

      assert {:ok, view} = Jarvis.world_model(server, "work", limit: 1)
      assert [%{"progress" => ^progress, "basis" => "user_asserted"}] = view["task_plans"]
      assert {:ok, _} = Query.resolve(view, [id])
      assert Enum.any?(Context.compile(view)["evidence"], &(&1["id"] == id))
      assert {:ok, %{"tasks" => [%{"status" => "accepted"}]}} = Jarvis.intent(server, "work")
      assert :ok = Jarvis.pause(server)
      assert :ok = Jarvis.clear_history(server, "work")
      assert {:ok, [%{"progress" => nil, "revision" => 2}]} = Jarvis.task_plans(server, "work")
      assert {:ok, view} = Jarvis.world_model(server, "work")

      refute Enum.any?(
               view["suggestions"],
               &(&1["reason"] == "historical_task_resource_association")
             )

      assert {:error, :unknown_evidence} = Query.resolve(view, [id])
    after
      GenServer.stop(server)
    end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, [%{"progress" => nil, "revision" => 2}]} = Jarvis.task_plans(server, "work")
    after
      GenServer.stop(server)
    end
  end

  test "durable read drafts remain inert, bind exact revisions and disappear after acquisition" do
    opts = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    {question, plan} =
      try do
        assert {:ok, _} = Jarvis.create_task(server, "work", "task", "Inspect notes")
        assert {:ok, _} = Jarvis.select_task(server, "work", "task")
        assert {:ok, _} = Jarvis.create_question(server, "work", "q", "What changed?", "task")
        assert {:ok, _} = Jarvis.enroll_resource(server, "work", "doc", "document", "Note", 1)
        assert {:ok, view} = Jarvis.world_model(server, "work")
        q = Enum.find(view["questions"], &(&1["kind"] == "user_question"))["question_id"]

        assert {:error, :stale_resource_revision} =
                 Jarvis.plan_question_read(server, "work", q, 1, "doc", 2)

        assert {:ok, plan} = Jarvis.plan_question_read(server, "work", q, 1, "doc", 1)
        assert {:ok, ^plan} = Jarvis.plan_question_read(server, "work", q, 1, "doc", 1)
        refute_receive {:read, _}, 20
        {q, plan}
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, %{"acquisition_plans" => [^plan]}} = Jarvis.world_model(server, "work")

      assert {:error, :unknown_acquisition_plan} =
               Jarvis.prepare_planned_read(server, "other", plan["id"])

      assert {:ok, stale} = Jarvis.prepare_planned_read(server, "work", plan["id"])
      refute_receive {:read, _}, 20
      assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 2)
      assert {:ok, %{"acquisition_plans" => []}} = Jarvis.world_model(server, "work")

      assert {:error, :unknown_acquisition_plan} =
               Jarvis.prepare_planned_read(server, "work", plan["id"])

      assert {:error, _} = Jarvis.confirm(server, stale.operation_id, stale.digest)
      assert :ok = Jarvis.deny(server, stale.operation_id)

      assert {:ok, draft} = Jarvis.plan_question_read(server, "work", question, 1, "doc", 2)
      assert :ok = Jarvis.discard_read_plan(server, "work", draft["id"])
      assert {:ok, _} = Jarvis.plan_question_read(server, "work", question, 1, "doc", 2)
      assert {:ok, preview} = Jarvis.prepare_planned_read(server, "work", draft["id"])

      assert {:ok, %{status: :accepted}} =
               Jarvis.confirm(server, preview.operation_id, preview.digest)

      assert_receive {:read, 2}, 1_000
      assert %{job: %{"status" => "verified"}} = settled(server, preview.operation_id)
      assert {:ok, view} = Jarvis.world_model(server, "work")
      assert view["acquisition_plans"] == []

      assert %{"status" => "open", "acquired_evidence" => [%{"evidence_id" => id}]} =
               Enum.find(view["questions"], &(&1["question_id"] == question))

      progress = %{"text" => "User reviewed excerpt", "evidence_ids" => [id]}
      assert {:ok, _} = Jarvis.revise_task_plan(server, "work", "task", 0, fields([], progress))
      assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 3)
      assert {:ok, [%{"progress" => nil, "revision" => 2}]} = Jarvis.task_plans(server, "work")
      assert {:ok, next} = Jarvis.plan_question_read(server, "work", question, 1, "doc", 3)

      assert {:ok, _} =
               Jarvis.revise_question(server, "work", "q", 1, %{
                 "status" => "deferred",
                 "resolution" => nil
               })

      assert {:error, :unknown_acquisition_plan} =
               Jarvis.prepare_planned_read(server, "work", next["id"])
    after
      GenServer.stop(server)
    end

    assert Ledger.valid?(Ledger.new() |> Map.drop(~w(task_plans acquisition_plans)))
  end
end
