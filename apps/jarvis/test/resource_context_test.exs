defmodule Jarvis.ResourceContextTest do
  use ExUnit.Case, async: true

  alias Jarvis.{Contract, Host.Stream, Observation}
  alias Jarvis.Core.Ledger
  alias Jarvis.Core.WorldModel.{Query, Resources}
  alias Jarvis.Store.SQLite

  @now 1_700_000_000_000

  defmodule Reader do
    @behaviour Jarvis.Host.Executor
    @impl true
    def scan(_, _, _), do: {:error, :not_configured}

    @impl true
    def read_resource("work", id, revision, _, {owner, path}) do
      send(owner, {:reading, id, revision, self()})

      if id == "slow" do
        receive do
          :release -> :ok
        after
          5_000 -> raise "fixture read not released"
        end
      end

      {:ok, %{"revision" => revision, "text" => File.read!(path)}}
    end

    def read_resource(_, _, _, _, _), do: {:error, :unknown_resource}
  end

  defp fixture do
    dir = Path.join(System.tmp_dir!(), "jarvis-wm05-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    path = Path.join(dir, "fixture.txt")
    File.write!(path, "Synthetic task qualification evidence.")
    clock = start_supervised!({Agent, fn -> @now end})
    read = fn -> Agent.get(clock, & &1) end

    {clock,
     [
       projects: ["work", "other"],
       sources: ["desktop"],
       clock: read,
       wall_clock: read,
       source_ttl_ms: 10_000,
       store: {SQLite, Path.join(dir, "profile.db")},
       executor: {Reader, {self(), path}}
     ]}
  end

  defp advance(clock, ms), do: Agent.update(clock, &(&1 + ms))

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

  defp question(server, kind) do
    {:ok, view} = Jarvis.world_model(server, "work")
    Enum.find(view["questions"], &(&1["kind"] == kind))
  end

  test "source-bound active resources, task associations and material history survive restart" do
    {clock, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, _} = Jarvis.create_task(server, "work", "a", "Review release")
      assert {:ok, _} = Jarvis.create_task(server, "work", "b", "Write notes")
      assert {:ok, _} = Jarvis.select_task(server, "work", "a")

      assert {:ok, _} =
               Jarvis.enroll_resource(server, "work", "doc", "document", "Release note", 1)

      assert {:ok, _} =
               Jarvis.enroll_resource(server, "other", "other-doc", "document", "Other note", 1)

      assert {:ok, stream} = Stream.open(server, "desktop", "work")
      assert {:ok, stream} = Stream.sample(stream, :active)
      advance(clock, 1_000)
      assert {:ok, stream} = Stream.resource(stream, "doc", 1)
      assert {:ok, view} = Jarvis.world_model(server, "work")

      assert {:ok, [%{"kind" => "live_resource", "data" => %{"revision" => 1}}]} =
               Query.resolve(view, view["active_resources"])

      assert {:ok,
              [
                %{
                  "kind" => "resource_focus",
                  "data" => %{"task_context" => %{"task" => %{"id" => "a"}}}
                }
              ]} = Query.resolve(view, view["resource_history"])

      advance(clock, 500)
      assert {:ok, stream} = Stream.resource(stream, "doc", 1)
      assert {:ok, same} = Jarvis.world_model(server, "work")
      assert same["semantic_revision"] == view["semantic_revision"]

      assert {:ok, _} = Jarvis.select_task(server, "work", "b")
      assert {:ok, %{"active_resources" => []}} = Jarvis.world_model(server, "work")
      advance(clock, 1_000)
      assert {:ok, stream} = Stream.sample(stream, :active)
      assert {:ok, stream} = Stream.resource(stream, "doc", 1)
      advance(clock, 1_000)
      assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 2)
      assert {:ok, %{"active_resources" => []}} = Jarvis.world_model(server, "work")
      assert {:ok, stream} = Stream.resource(stream, "doc", 2)

      assert {:ok, %{"active_resources" => [], "resource_history" => []}} =
               Jarvis.world_model(server, "other")

      stale = %Observation{
        source_id: stream.source_id,
        generation: stream.generation,
        sequence: stream.sequence + 1,
        kind: :resource,
        data: %{project_id: "work", resource_id: "doc", revision: 1}
      }

      assert {:error, :unknown_or_stale_resource} = Jarvis.ingest(server, stale)

      assert {:error, :unknown_or_stale_resource} =
               Jarvis.ingest(
                 server,
                 %{stale | data: %{project_id: "work", resource_id: "other-doc", revision: 1}}
               )

      # Coarse activity renews the source, not the resource's own freshness.
      advance(clock, 5_000)
      assert {:ok, stream} = Stream.sample(stream, :active)
      advance(clock, 5_000)
      assert {:ok, %{"active_resources" => []}} = Jarvis.world_model(server, "work")
      assert Jarvis.snapshot(server).sources["desktop"].connected?
      assert {:ok, stream} = Stream.resource(stream, "doc", 2)

      # A lost sequence clears the live report; a resource packet alone
      # cannot re-establish active session/workspace context.
      gap = %{
        stale
        | sequence: stream.sequence + 2,
          data: %{project_id: "work", resource_id: "doc", revision: 2}
      }

      assert :ok = Jarvis.ingest(server, gap)
      assert {:ok, %{"active_resources" => []}} = Jarvis.world_model(server, "work")

      assert {:ok, history} = Jarvis.history(server, "work", @now, @now + 30_000, limit: 32)
      assert history["consolidation"]["record_counts"]["resource_revision"] == 1
      assert history["consolidation"]["record_counts"]["resource_focus"] == 4

      assert Enum.map(history["consolidation"]["tasks"], & &1["resource_ids"]) == [
               ["doc"],
               ["doc"]
             ]

      assert Enum.all?(history["evidence"], &(&1["id"] == Contract.digest(Map.delete(&1, "id"))))

      assert {:ok, %{"truncated" => true, "evidence" => [_]}} =
               Jarvis.history(server, "work", @now, @now + 30_000, limit: 1)

      assert {:error, :invalid_history_range} = Jarvis.history(server, "work", @now, @now)
    after
      GenServer.stop(server)
    end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, %{"active_resources" => [], "resource_history" => refs}} =
               Jarvis.world_model(server, "work")

      assert length(refs) == 5
      assert :ok = Jarvis.pause(server)
      assert {:ok, nil} = Jarvis.forget_intent(server, "work", "tasks", "a")
      assert {:ok, %{"resource_history" => refs}} = Jarvis.world_model(server, "work")
      assert length(refs) == 4
      assert :ok = Jarvis.clear_history(server, "work")

      assert {:ok, %{"resource_history" => [], "resources" => [%{"revision" => 2}]}} =
               Jarvis.world_model(server, "work")

      assert {:ok, nil} = Jarvis.forget_resource(server, "work", "doc")

      assert {:ok, %{"resources" => [], "resource_history" => []}} =
               Jarvis.world_model(server, "work")
    after
      GenServer.stop(server)
    end
  end

  test "question review binds exact revisions and admits candidate evidence, not answers" do
    {_, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    last_id =
      try do
        assert {:ok, _} =
                 Jarvis.create_question(
                   server,
                   "work",
                   "q",
                   "What evidence supports qualification?"
                 )

        assert {:ok, _} =
                 Jarvis.enroll_resource(server, "work", "doc", "document", "Release note", 1)

        assert {:ok, _} =
                 Jarvis.enroll_resource(server, "work", "slow", "document", "Second note", 1)

        q = question(server, "user_question")

        assert {:error, :unknown_acquisition_question} =
                 Jarvis.prepare_question_read(server, "other", q["question_id"], 1, "doc")

        assert {:error, :question_changed} =
                 Jarvis.prepare_question_read(server, "work", q["question_id"], 0, "doc")

        assert {:ok, stale} =
                 Jarvis.prepare_question_read(server, "work", q["question_id"], 1, "doc")

        assert stale.operation_id == "wm-read-1"
        refute_receive {:reading, _, _, _}, 20

        assert {:ok, _} =
                 Jarvis.revise_question(server, "work", "q", 1, %{
                   "status" => "deferred",
                   "resolution" => nil
                 })

        assert {:error, :question_changed} =
                 Jarvis.confirm(server, stale.operation_id, stale.digest)

        assert :ok = Jarvis.deny(server, stale.operation_id)

        assert {:error, :invalid_operation_id} =
                 Jarvis.prepare_resource_read(server, "work", "doc", stale.operation_id)

        assert {:ok, _} =
                 Jarvis.revise_question(server, "work", "q", 2, %{
                   "status" => "open",
                   "resolution" => nil
                 })

        assert {:ok, preview} =
                 Jarvis.prepare_question_read(server, "work", q["question_id"], 3, "doc")

        assert preview.operation_id == "wm-read-2"

        assert {:ok, %{status: :accepted}} =
                 Jarvis.confirm(server, preview.operation_id, preview.digest)

        assert_receive {:reading, "doc", 1, _}, 1_000

        assert %{job: %{"status" => "verified", "managed_read" => true}} =
                 settled(server, preview.operation_id)

        current = question(server, "user_question")
        assert current["status"] == "open"

        assert [%{"evidence_id" => evidence, "question_revision" => 3}] =
                 current["acquired_evidence"]

        assert {:ok, view} = Jarvis.world_model(server, "work")
        assert {:ok, [%{"kind" => "resource_excerpt"}]} = Query.resolve(view, [evidence])

        assert {:ok, slow} =
                 Jarvis.prepare_question_read(server, "work", q["question_id"], 3, "slow")

        assert {:ok, %{status: :accepted}} =
                 Jarvis.confirm(server, slow.operation_id, slow.digest)

        assert_receive {:reading, "slow", 1, worker}, 1_000

        assert {:ok, _} =
                 Jarvis.revise_question(server, "work", "q", 3, %{
                   "status" => "resolved",
                   "resolution" => "User reviewed evidence."
                 })

        send(worker, :release)
        assert %{job: %{"status" => "failed"}} = settled(server, slow.operation_id)

        assert %{"status" => "resolved", "acquired_evidence" => [_]} =
                 question(server, "user_question")

        slow.operation_id
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert %{"status" => "resolved", "acquired_evidence" => [_]} =
               question(server, "user_question")

      assert {:ok, preview} = Jarvis.prepare_resource_read(server, "work", "slow")
      refute preview.operation_id == last_id
      assert preview.operation_id == "wm-read-4"
      assert :ok = Jarvis.deny(server, preview.operation_id)

      assert {:error, :unknown_preview} =
               Jarvis.confirm(server, preview.operation_id, preview.digest)

      assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 2)

      assert %{"status" => "resolved", "acquired_evidence" => []} =
               question(server, "user_question")
    after
      GenServer.stop(server)
    end
  end

  defp await_question(server, attempts \\ 200)
  defp await_question(_, 0), do: flunk("model question did not settle")

  defp await_question(server, attempts) do
    case question(server, "model_question") do
      nil ->
        Process.sleep(10)
        await_question(server, attempts - 1)

      value ->
        value
    end
  end

  test "model questions support reviewed acquisition without granting authority" do
    {clock, opts} = fixture()

    route = %Jarvis.Cognition.Route{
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
          adapter_opts: [
            response_object: %{
              "summary" => %{"text" => "Activity interval observed.", "evidence_refs" => ["e1"]},
              "hypotheses" => [],
              "questions" => [
                %{"text" => "Which test result is relevant?", "evidence_refs" => ["e1"]}
              ]
            }
          ]
        )
    }

    server =
      start_supervised!(
        {Jarvis, opts ++ [routes: [route], test_mode: true, background_route: "mock"]}
      )

    assert {:ok, _} = Jarvis.enroll_resource(server, "work", "doc", "document", "Release note", 1)
    assert {:ok, stream} = Stream.open(server, "desktop", "work")
    assert {:ok, stream} = Stream.sample(stream, :active)
    advance(clock, 2_000)
    assert {:ok, _} = Stream.sample(stream, :idle)
    q = await_question(server)
    assert q["revision"] == 0
    refute_receive {:reading, _, _, _}, 20
    assert :ok = Jarvis.configure_background(server, nil)
    assert {:ok, preview} = Jarvis.prepare_question_read(server, "work", q["id"], 0, "doc")

    assert {:ok, %{status: :accepted}} =
             Jarvis.confirm(server, preview.operation_id, preview.digest)

    assert_receive {:reading, "doc", 1, _}, 1_000
    assert %{job: %{"status" => "verified"}} = settled(server, preview.operation_id)
    assert %{"status" => "open", "acquired_evidence" => [_]} = question(server, "model_question")

    assert {:ok, _} =
             Jarvis.correct_interpretation(
               server,
               "work",
               q["interpretation_id"],
               "Question no longer applies."
             )

    assert question(server, "model_question") == nil
    assert {:ok, view} = Jarvis.world_model(server, "work")
    assert Enum.any?(view["evidence"], &(&1["kind"] == "resource_excerpt"))

    assert {:error, :unknown_acquisition_question} =
             Jarvis.prepare_question_read(server, "work", q["id"], 0, "doc")
  end

  test "managed read retention preserves pinned evidence and never reallocates retired IDs" do
    ledger = Ledger.enroll(Ledger.new(), "work")
    assert {:ok, ledger, _} = Resources.enroll(ledger, "work", "doc", "document", "Note", 1, @now)
    assert {:ok, ledger, "wm-read-1" = pinned} = Ledger.issue_read(ledger)
    assert {:ok, ledger} = Ledger.reserve(ledger, pinned, pinned, "resource.read", "work", @now)

    ledger =
      update_in(
        ledger,
        ["jobs", pinned],
        &Map.merge(&1, %{
          "managed_read" => true,
          "resource_ref" => %{"resource_id" => "doc", "revision" => 1}
        })
      )

    assert {:ok, args} = Resources.arguments(ledger, "work", "doc")

    assert {:ok, ledger} =
             Resources.record(
               ledger,
               args,
               %{"revision" => 1, "text" => "fixture"},
               pinned,
               nil,
               @now
             )

    ledger = Ledger.settle(ledger, pinned, "verified", @now)
    assert {:ok, ledger, "wm-read-2" = pending} = Ledger.issue_read(ledger)
    assert {:ok, ledger} = Ledger.reserve(ledger, pending, pending, "resource.read", "work", @now)
    ledger = put_in(ledger, ["jobs", pending, "managed_read"], true)

    assert {:ok, ledger} =
             Ledger.reserve(ledger, "manual", "manual", "project.scan", "work", @now)

    ledger = Ledger.settle(ledger, "manual", "verified", @now)

    ledger =
      Enum.reduce(1..140, ledger, fn _, acc ->
        {:ok, acc, id} = Ledger.issue_read(acc)
        {:ok, acc} = Ledger.reserve(acc, id, id, "resource.read", "work", @now)
        acc = put_in(acc, ["jobs", id, "managed_read"], true)
        acc |> Ledger.settle(id, "failed", @now) |> Ledger.compact_reads()
      end)

    assert Ledger.valid?(ledger)
    assert map_size(ledger["jobs"]) == 131
    assert ledger["jobs"][pinned]["status"] == "verified"
    assert ledger["receipts"][pinned]["status"] == "verified"
    assert ledger["jobs"][pending]["status"] == "pending"
    assert ledger["jobs"]["manual"]["status"] == "verified"
    refute Map.has_key?(ledger["jobs"], "wm-read-3")
    refute Map.has_key?(ledger["receipts"], "wm-read-3")
    assert {:ok, _, "wm-read-143"} = Ledger.issue_read(ledger)

    ledger =
      Enum.reduce(2..140, ledger, fn revision, acc ->
        {:ok, acc, _} = Resources.observe(acc, "work", "doc", revision, @now + revision)
        acc
      end)

    assert Ledger.valid?(ledger)
    assert length(ledger["resource_history"]) == 128
    assert Enum.all?(ledger["resource_history"], &(&1["kind"] == "resource_revision"))
    assert Enum.all?(ledger["resource_history"], &(not Map.has_key?(&1["data"], "text")))
    assert Ledger.valid?(Ledger.new() |> Map.drop(~w(resource_history managed_read_serial)))
  end
end
