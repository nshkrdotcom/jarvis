defmodule Jarvis.WorldModelTest do
  use ExUnit.Case, async: true

  alias Jarvis.{Cognition.Request, Cognition.Route, Contract, Host.Stream, Proposal}
  alias Jarvis.Core.{Ledger, World, WorldModel}
  alias Jarvis.Core.WorldModel.{Context, Interpretation, Query}
  alias Jarvis.Store.SQLite

  @now 1_700_000_000_000
  @facts %{
    "branch" => "main",
    "staged" => 1,
    "modified" => 2,
    "untracked" => 0,
    "conflicted" => 0
  }

  defmodule Scanner do
    @behaviour Jarvis.Host.Executor
    @impl true
    def scan("work", _, facts), do: {:ok, facts}
  end

  defp fixture(extra \\ []) do
    clock = start_supervised!({Agent, fn -> @now end})
    read = fn -> Agent.get(clock, & &1) end

    opts =
      Keyword.merge(
        [
          sources: ["desktop"],
          projects: ["work", "other"],
          clock: read,
          wall_clock: read,
          source_ttl_ms: 1_000
        ],
        extra
      )

    {start_supervised!({Jarvis, opts}), clock}
  end

  defp advance(clock, ms), do: Agent.update(clock, &(&1 + ms))

  defp assertion(view, predicate),
    do: Enum.find(view["assertions"], &(&1["predicate"] == predicate))

  defp evidence(view, kind), do: Enum.filter(view["evidence"], &(&1["kind"] == kind))

  defp checkpoint(ledger, project, id, text, at) do
    Ledger.record(ledger, "checkpoint.save", %{"project_id" => project, "text" => text}, id, at)
  end

  defp assert_graph(view) do
    ids = MapSet.new(view["entities"], & &1["id"])
    refs = MapSet.new(view["evidence"], & &1["id"])
    assert MapSet.size(refs) == length(view["evidence"])

    for relation <- view["relations"] do
      assert MapSet.member?(ids, relation["from_id"])
      assert MapSet.member?(ids, relation["to_id"])
      assert relation["evidence_ids"] != []
      assert Enum.all?(relation["evidence_ids"], &MapSet.member?(refs, &1))
    end

    for claim <- view["assertions"] do
      assert MapSet.member?(ids, claim["subject_id"])
      assert Enum.all?(claim["evidence_ids"], &MapSet.member?(refs, &1))
    end

    for ref <- view["episodes"] ++ view["commitments"] ++ view["receipts"] do
      assert MapSet.member?(refs, ref)
    end

    assert Enum.all?(view["evidence"], fn row ->
             row["project_id"] == view["project_id"] and
               Contract.digest(Map.delete(row, "id")) == row["id"]
           end)
  end

  defp settled(server, id, attempts \\ 200)
  defp settled(_, _, 0), do: flunk("operation did not settle")

  defp settled(server, id, attempts) do
    case Jarvis.job(server, id) do
      {:ok, %{job: %{"status" => status}} = value} when status not in ["pending", "running"] ->
        value

      _ ->
        Process.sleep(10)
        settled(server, id, attempts - 1)
    end
  end

  test "live stream reduces to scoped evidence, and lost sources cannot claim current focus" do
    {server, clock} = fixture()
    assert {:ok, empty} = Jarvis.world_model(server, "work")
    assert assertion(empty, "activity.focus")["value"] == "unknown"
    assert assertion(empty, "project.scan")["freshness"] == "unknown"
    assert {:ok, stream} = Stream.open(server, "desktop", "work")
    assert {:ok, pinned} = Jarvis.world_model(server, "work")
    assert assertion(pinned, "activity.focus")["value"] == "unknown"
    assert {:ok, first} = Stream.sample(stream, :active)
    assert {:ok, active} = Jarvis.world_model(server, "work")
    assert assertion(active, "activity.focus")["value"] == "observed"
    assert [%{"data" => %{"engaged" => true}}] = evidence(active, "live_activity")
    assert_graph(active)
    refute String.contains?(JSON.encode!(active), first.generation)
    assert {:ok, other} = Jarvis.world_model(server, "other")
    assert evidence(other, "live_activity") == []
    assert assertion(other, "activity.focus")["value"] == "unknown"
    advance(clock, 500)
    assert {:ok, _} = Stream.sample(first, :active)
    advance(clock, 1_001)
    assert {:ok, expired} = Jarvis.world_model(server, "work")
    assert assertion(expired, "activity.focus")["value"] == "unknown"
    assert evidence(expired, "live_activity") == []

    assert [%{"data" => %{"duration_ms" => 500, "reason" => "disconnect"}}] =
             evidence(expired, "activity_episode")

    assert_graph(expired)
    assert {:error, :unknown_project} = Jarvis.world_model(server, "unregistered")
    assert {:error, :invalid_limit} = Jarvis.world_model(server, "work", limit: 33)
    assert {:error, :invalid_world_query} = Jarvis.world_model(server, "work", raw: true)
  end

  test "durable records project deterministically without copying private content" do
    {:ok, world} = World.new(projects: ["work", "other"])
    ledger = Ledger.new() |> Ledger.enroll("work") |> Ledger.enroll("other")
    assert {:ok, ledger} = Ledger.scan(ledger, "work", @facts, @now)

    assert {:ok, ledger} =
             checkpoint(ledger, "work", "note", "private note", @now)

    assert {:ok, ledger} =
             checkpoint(ledger, "work", "newer", "newer note", @now + 1)

    assert {:ok, ledger} =
             checkpoint(ledger, "other", "other-note", "other note", @now + 1)

    assert {:ok, ledger} =
             Ledger.record(
               ledger,
               "reminder.create",
               %{
                 "project_id" => "work",
                 "label" => "private reminder",
                 "timezone" => "UTC",
                 "due_at_ms" => @now + 100
               },
               "reminder",
               @now
             )

    assert {:ok, ledger} =
             Ledger.reserve(ledger, "op", Contract.digest("op"), "project.scan", "work", @now)

    ledger = Ledger.settle(ledger, "op", "verified", @now)
    ledger = Ledger.fire_due(ledger, @now + 101)
    assert {:ok, ledger} = Ledger.ack(ledger, "reminder", "delivered_to_host", @now + 102)
    view = WorldModel.project(ledger, world, "work", @now + 102, 0, @now, 1)
    assert view == WorldModel.project(ledger, world, "work", @now + 102, 0, @now, 1)
    assert assertion(view, "project.scan")["value"] == @facts
    assert assertion(view, "project.scan")["freshness"] == "current"
    assert [%{"record_id" => "newer"}] = evidence(view, "checkpoint")
    assert view["truncated"]["checkpoints"]

    assert [%{"data" => %{"delivery" => "delivered_to_host", "status" => "ready"}}] =
             evidence(view, "reminder")

    assert [%{"data" => %{"status" => "verified"}}] = evidence(view, "operation_receipt")
    assert_graph(view)
    encoded = JSON.encode!(view)

    refute String.contains?(encoded, [
             "private note",
             "newer note",
             "private reminder",
             "other-note"
           ])

    assert {:ok, ^view} = JSON.decode(encoded)
    assert [latest | _] = Query.timeline(view)
    assert latest["observed_at_ms"] == @now + 102

    stale = WorldModel.project(ledger, world, "work", @now + 300_001, 0, @now, 1)
    assert assertion(stale, "project.scan")["freshness"] == "stale"
    assert evidence(stale, "project_scan") == evidence(view, "project_scan")
    assert Context.compile(stale) != Context.compile(view)

    assert [%{"capability" => "project.scan", "requires_review" => true}] =
             stale["suggestions"]
  end

  test "hypotheses cite retained evidence but cannot become facts or effects" do
    {server, _} = fixture()
    assert {:ok, view} = Jarvis.world_model(server, "work")
    assert [%{"id" => id}] = evidence(view, "enrollment")
    candidate = %{"statement" => "Possible project activity", "evidence_ids" => [id]}

    assert {:ok, %{"status" => "unverified", "kind" => "hypothesis"}} =
             Interpretation.hypothesis(view, candidate)

    assert {:error, :invalid_hypothesis} =
             Interpretation.hypothesis(view, Map.put(candidate, "status", "verified"))

    assert {:ok, other} = Jarvis.world_model(server, "other")
    assert {:error, :invalid_hypothesis} = Interpretation.hypothesis(other, candidate)
    assert {:error, :unknown_evidence} = Query.resolve(view, [id, id])
    assert {:ok, unchanged} = Jarvis.world_model(server, "work")
    assert view == unchanged
  end

  test "a missing scan yields only a reviewed proposal; fresh evidence resolves it" do
    {server, _} = fixture(executor: {Scanner, @facts})
    assert {:ok, %Proposal{} = proposal} = Jarvis.world_scan_proposal(server, "work", "scan-1")
    assert {:error, :unknown_job} = Jarvis.job(server, "scan-1")
    assert {:ok, %{digest: digest}} = Jarvis.prepare_proposal(server, proposal)
    assert {:error, :unknown_job} = Jarvis.job(server, "scan-1")
    assert {:ok, _} = Jarvis.confirm(server, "scan-1", digest)
    assert %{job: %{"status" => "verified"}} = settled(server, "scan-1")
    assert {:ok, view} = Jarvis.world_model(server, "work")
    assert view["suggestions"] == []
    assert assertion(view, "project.scan")["freshness"] == "current"
    assert {:error, :no_scan_suggestion} = Jarvis.world_scan_proposal(server, "work", "scan-2")
    assert :ok = Jarvis.pause(server)
    assert {:error, :paused} = Jarvis.world_scan_proposal(server, "work", "scan-3")
  end

  defp mock_route do
    %Route{
      id: "mock",
      mode: :test,
      client:
        Inference.Client.new!(
          adapter: Inference.Adapters.Mock,
          model: "fixture",
          adapter_opts: [response_text: "Synthetic world briefing"]
        ),
      destination: "in-process test fixture",
      account: "fixture",
      qualified?: true
    }
  end

  test "explicit local/test briefing binds selected evidence without making new facts" do
    {server, _} = fixture(test_mode: true, routes: [mock_route()])
    req = %Request{id: "brief-1", kind: :brief_world, project_id: "work", route: "mock"}

    assert {:error, :invalid_cognitive_request} =
             Jarvis.submit_cognition(server, %{req | route: nil})

    assert {:error, :invalid_cognitive_request} =
             Jarvis.submit_cognition(server, %{req | fields: ["checkpoint"]})

    assert {:ok, before} = Jarvis.world_model(server, "work")
    assert {:ok, _} = Jarvis.submit_cognition(server, req)

    assert %{
             job: %{"status" => "completed"},
             result: %{result: %{kind: :commentary}, evidence_refs: %{world_evidence_ids: ids}}
           } = settled(server, "brief-1")

    assert ids == Enum.map(Context.compile(before)["evidence"], & &1["id"])
    assert {:ok, after_view} = Jarvis.world_model(server, "work")
    assert Context.compile(before) == Context.compile(after_view)
    assert evidence(after_view, "checkpoint") == []
    assert assertion(after_view, "activity.focus")["value"] == "unknown"

    assert {:ok, %{digest: digest}} = Jarvis.prepare_cognition(server, %{req | id: "brief-2"})

    assert {:ok, %{digest: note_digest}} =
             Jarvis.prepare(server, "note", "checkpoint.save", 1, %{
               "project_id" => "work",
               "text" => "new evidence"
             })

    assert {:ok, _} = Jarvis.confirm(server, "note", note_digest)
    assert %{job: %{"status" => "verified"}} = settled(server, "note")
    assert {:error, :context_changed} = Jarvis.confirm(server, "brief-2", digest)
  end

  test "world briefing refuses a cloud route even at preview time" do
    route = %Route{
      id: "cloud",
      mode: :cloud,
      client:
        Inference.Client.new!(
          adapter: Inference.Adapters.ASM,
          provider: :codex,
          model: "fixture",
          admitted_kinds: [:agent_session]
        ),
      destination: "qualified fixture account",
      account: "fixture",
      qualified?: true
    }

    {server, _} = fixture(routes: [route])
    req = %Request{id: "brief", kind: :brief_world, project_id: "work", route: "cloud"}
    assert {:error, :local_route_required} = Jarvis.prepare_cognition(server, req)
  end

  test "SQLite restart reconstructs retained evidence, not live source state" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "jarvis-world-" <> Integer.to_string(System.unique_integer([:positive]))
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    clock = start_supervised!({Agent, fn -> @now end})
    read = fn -> Agent.get(clock, & &1) end

    opts = [
      sources: ["desktop"],
      projects: ["work"],
      clock: read,
      wall_clock: read,
      store: {SQLite, Path.join(dir, "profile.db")}
    ]

    {:ok, server} = Jarvis.start_link(opts)
    assert {:ok, stream} = Stream.open(server, "desktop", "work")
    assert {:ok, first} = Stream.sample(stream, :active)
    advance(clock, 6_000)
    assert {:ok, _} = Stream.sample(first, :active)
    GenServer.stop(server)
    {:ok, restarted} = Jarvis.start_link(opts)

    try do
      assert {:ok, recovered} = Jarvis.world_model(restarted, "work")
      assert assertion(recovered, "activity.focus")["value"] == "unknown"
      assert evidence(recovered, "live_activity") == []

      assert [%{"data" => %{"reason" => "incomplete", "duration_ms" => 6_000}}] =
               evidence(recovered, "activity_episode")

      assert_graph(recovered)
      assert :ok = Jarvis.pause(restarted)
      assert :ok = Jarvis.clear_history(restarted, "work")
      assert {:ok, cleared} = Jarvis.world_model(restarted, "work")
      assert cleared["episodes"] == []
      assert :ok = Jarvis.forget_project(restarted, "work")
      assert {:error, :unknown_project} = Jarvis.world_model(restarted, "work")
    after
      GenServer.stop(restarted)
    end
  end
end
