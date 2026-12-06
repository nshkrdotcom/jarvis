defmodule Jarvis.WorkingDesktopTest do
  use ExUnit.Case, async: true
  alias Jarvis.{Cognition.Request, Cognition.Route, Host.Activity, Observation}

  defmodule Scanner do
    @behaviour Jarvis.Host.Executor
    @impl true
    def scan("nook", _id, _),
      do:
        {:ok,
         %{
           "branch" => "main",
           "staged" => 1,
           "modified" => 2,
           "untracked" => 0,
           "conflicted" => 0
         }}
  end

  defmodule SlowScanner do
    @behaviour Jarvis.Host.Executor
    @impl true
    def scan(_, _, parent) do
      send(parent, :scan_started)

      receive do
        :never -> {:error, :unexpected}
      end
    end
  end

  defp mock_route(object \\ nil) do
    options =
      if object,
        do: [response_object: object],
        else: [response_text: "Synthetic project briefing"]

    %Route{
      id: "mock",
      mode: :test,
      client:
        Inference.Client.new!(
          adapter: Inference.Adapters.Mock,
          model: "fixture",
          adapter_opts: options
        ),
      destination: "in-process test fixture",
      account: "fixture",
      qualified?: true,
      structured?: not is_nil(object)
    }
  end

  defp fixture(opts \\ []) do
    clock = start_supervised!({Agent, fn -> 1_700_000_000_000 end})
    read = fn -> Agent.get(clock, & &1) end

    options =
      Keyword.merge(
        [
          sources: ["desktop"],
          projects: ["nook"],
          clock: read,
          wall_clock: read,
          source_ttl_ms: 1_000,
          executor: {Scanner, nil}
        ],
        opts
      )

    server = start_supervised!({Jarvis, options})
    {server, clock}
  end

  defp settle(server, id, remaining \\ 200)
  defp settle(_, _, 0), do: flunk("job did not settle")

  defp settle(server, id, remaining) do
    case Jarvis.job(server, id) do
      {:ok, %{job: %{"status" => status}} = result} when status not in ["pending", "running"] ->
        result

      _ ->
        Process.sleep(10)
        settle(server, id, remaining - 1)
    end
  end

  defp approve(server, id, capability, version, args) do
    assert {:ok, %{digest: digest}} = Jarvis.prepare(server, id, capability, version, args)
    assert {:ok, %{status: :accepted}} = Jarvis.confirm(server, id, digest)
    {digest, settle(server, id)}
  end

  test "active focus starts only after engagement; idle and heartbeat expiry close it" do
    {server, clock} = fixture()
    {:ok, gen} = Jarvis.connect_source(server, "desktop")
    {:ok, observations} = Activity.seed("desktop", gen, :active, "nook", false)
    assert :ok = Jarvis.ingest_batch(server, observations)
    assert {:ok, %{"focus" => %{"state" => "not_observed"}}} = Jarvis.recall(server, "nook")

    assert :ok =
             Jarvis.ingest(server, %Observation{
               source_id: "desktop",
               generation: gen,
               sequence: 4,
               kind: :activity,
               data: %{engaged: true}
             })

    assert {:ok, %{"focus" => %{"state" => "observed"}}} = Jarvis.recall(server, "nook")
    Agent.update(clock, &(&1 + 500))
    {:ok, heartbeat} = Activity.heartbeat("desktop", gen, 5)
    assert :ok = Jarvis.ingest(server, heartbeat)
    Agent.update(clock, &(&1 + 1_001))
    assert :ok = Jarvis.tick(server)

    assert {:ok, %{"focus" => %{"state" => "unknown"}, "last_episode" => %{"duration_ms" => 500}}} =
             Jarvis.recall(server, "nook")

    assert {:error, :disconnected} = Jarvis.ingest(server, heartbeat)
  end

  test "batch admission is all or nothing" do
    {server, _} = fixture()
    {:ok, gen} = Jarvis.connect_source(server, "desktop")
    {:ok, batch} = Activity.seed("desktop", gen, :active, "unknown", true)
    assert {:error, :unknown_project} = Jarvis.ingest_batch(server, batch)
    assert Jarvis.snapshot(server).sources["desktop"].last_sequence == 0
  end

  test "scan, approved checkpoint, reminder, duplicate confirmation and generic delivery" do
    {server, clock} = fixture()
    assert {:ok, %{status: :accepted}} = Jarvis.scan(server, "scan1", "nook")
    assert %{job: %{"status" => "verified"}} = settle(server, "scan1")
    assert {:ok, %{"facts" => %{"scan" => %{"branch" => "main"}}}} = Jarvis.recall(server, "nook")

    {digest, %{job: %{"status" => "verified"}}} =
      approve(server, "note1", "checkpoint.save", 1, %{
        "project_id" => "nook",
        "text" => "review fixture"
      })

    assert {:ok, %{already_submitted: true}} = Jarvis.confirm(server, "note1", digest)
    due = Agent.get(clock, & &1) + 1_000

    {_, %{job: %{"status" => "verified"}}} =
      approve(server, "rem1", "reminder.create", 1, %{
        "project_id" => "nook",
        "label" => "private label",
        "due_at_ms" => due,
        "timezone" => "UTC"
      })

    assert {:ok, []} = Jarvis.outbox(server)
    Agent.update(clock, &(&1 + 1_001))
    assert :ok = Jarvis.tick(server)

    assert {:ok,
            [%{"id" => "rem1", "label" => "Jarvis reminder", "delivery" => "pending"} = event]} =
             Jarvis.outbox(server)

    refute inspect(event) =~ "private label"
    assert :ok = Jarvis.acknowledge_notification(server, "rem1", "delivered_to_host")
    assert {:ok, [%{"delivery" => "delivered_to_host"} = accepted]} = Jarvis.outbox(server)
    revision = Jarvis.snapshot(server).revision
    Agent.update(clock, &(&1 + 1))
    assert :ok = Jarvis.acknowledge_notification(server, "rem1", "delivered_to_host")
    assert {:ok, [^accepted]} = Jarvis.outbox(server)
    assert Jarvis.snapshot(server).revision == revision

    assert :ok = Jarvis.acknowledge_notification(server, "rem1", "displayed")
    assert {:ok, []} = Jarvis.outbox(server)
    revision = Jarvis.snapshot(server).revision
    Agent.update(clock, &(&1 + 1))
    assert :ok = Jarvis.acknowledge_notification(server, "rem1", "delivered_to_host")
    assert :ok = Jarvis.acknowledge_notification(server, "rem1", "displayed")
    assert Jarvis.snapshot(server).revision == revision
    assert {:ok, []} = Jarvis.outbox(server)
  end

  test "wrong approval, expiry, pause and conflicts cannot produce effects" do
    {server, clock} = fixture()
    args = %{"project_id" => "nook", "text" => "not saved"}
    assert {:ok, %{digest: digest}} = Jarvis.prepare(server, "denied", "checkpoint.save", 1, args)
    assert {:error, :invalid_or_expired_approval} = Jarvis.confirm(server, "denied", "wrong")
    Agent.update(clock, &(&1 + 60_001))
    assert {:error, _} = Jarvis.confirm(server, "denied", digest)
    assert {:ok, %{digest: digest}} = Jarvis.prepare(server, "paused", "checkpoint.save", 1, args)
    assert :ok = Jarvis.pause(server)
    assert {:error, _} = Jarvis.confirm(server, "paused", digest)
    assert {:ok, []} = Jarvis.list(server, "checkpoints", "nook")
    assert :ok = Jarvis.resume(server)
    approve(server, "one", "checkpoint.save", 1, args)

    assert {:error, :operation_conflict} =
             Jarvis.prepare(server, "one", "checkpoint.save", 1, Map.put(args, "text", "changed"))
  end

  test "linear recipe has revisions and executes only confirmed steps; simulation never scans" do
    {server, _} = fixture()

    recipe = %{
      "title" => "wrap up",
      "steps" => [
        %{"capability" => "project.scan", "version" => 1, "args" => %{"project_id" => "nook"}},
        %{
          "capability" => "checkpoint.save",
          "version" => 1,
          "args" => %{"project_id" => %{"step" => 0, "field" => "project_id"}, "text" => "review"}
        },
        %{"capability" => "project.verify", "version" => 0, "args" => %{"project_id" => "nook"}}
      ]
    }

    assert {:ok, %{status: :simulated}} = Jarvis.simulate_workflow(server, "nook", recipe)
    assert {:ok, []} = Jarvis.list(server, "jobs", "nook")
    approve(server, "recipe1", "workflow.draft", 1, %{"project_id" => "nook", "recipe" => recipe})
    assert {:ok, %{digest: run_digest}} = Jarvis.prepare_workflow(server, "run1", "recipe1", 1)
    assert {:ok, %{status: :accepted}} = Jarvis.confirm(server, "run1", run_digest)
    assert %{job: %{"status" => "simulated"}} = settle(server, "run1")
    assert {:ok, [%{"text" => "review"}]} = Jarvis.list(server, "checkpoints", "nook")
    assert {:ok, jobs} = Jarvis.list(server, "jobs", "nook")
    assert Enum.any?(jobs, &String.starts_with?(&1["id"], "sim-"))
    assert {:ok, %{digest: old}} = Jarvis.prepare_workflow(server, "old", "recipe1", 1)

    assert {:ok, %{digest: edit}} =
             Jarvis.prepare_edit(
               server,
               "edit1",
               "recipe1",
               1,
               Map.put(recipe, "title", "changed")
             )

    assert {:ok, _} = Jarvis.confirm(server, "edit1", edit)
    assert %{job: %{"status" => "verified"}} = settle(server, "edit1")
    assert {:error, :workflow_revision_changed} = Jarvis.confirm(server, "old", old)
    assert {:ok, [%{"revision" => 2}]} = Jarvis.list(server, "workflows", "nook")
  end

  test "blocked scan does not block pause and settles as uncertain" do
    {server, _} = fixture(executor: {SlowScanner, self()})
    assert {:ok, _} = Jarvis.scan(server, "slow", "nook")
    assert_receive :scan_started, 1_000
    assert :ok = Jarvis.pause(server)
    assert Jarvis.snapshot(server).mode == :paused
    assert %{job: %{"status" => "uncertain"}} = settle(server, "slow")
  end

  test "real Inference mock adapter returns transient commentary and validated draft" do
    {server, _} = fixture(test_mode: true, routes: [mock_route()])

    assert {:ok, _} =
             Jarvis.submit_cognition(server, %Request{
               id: "brief1",
               kind: :brief_project,
               project_id: "nook"
             })

    assert %{
             job: %{"status" => "completed"},
             result: %{result: %{kind: :commentary, text: "Synthetic project briefing"}}
           } = settle(server, "brief1")

    assert {:ok, []} = Jarvis.list(server, "workflows", "nook")
  end

  test "structured workflow result is a draft, not an executable effect" do
    recipe = %{
      "title" => "fixture",
      "steps" => [
        %{
          "capability" => "checkpoint.save",
          "version" => 1,
          "args" => %{"project_id" => "nook", "text" => "draft only"}
        }
      ]
    }

    {server, _} = fixture(test_mode: true, routes: [mock_route(recipe)])

    assert {:ok, _} =
             Jarvis.submit_cognition(server, %Request{
               id: "draft1",
               kind: :draft_workflow,
               project_id: "nook"
             })

    assert %{result: %{result: %{kind: :workflow_draft}}} = settle(server, "draft1")
    assert {:ok, []} = Jarvis.list(server, "checkpoints", "nook")
    assert {:ok, []} = Jarvis.list(server, "workflows", "nook")
  end

  test "cloud requires review and changed projection cannot be dispatched" do
    client =
      Inference.Client.new!(
        adapter: Inference.Adapters.ASM,
        provider: :codex,
        model: "fixture",
        admitted_kinds: [:agent_session]
      )

    route = %Route{
      id: "cloud",
      mode: :cloud,
      client: client,
      destination: "qualified fixture account",
      account: "fixture",
      qualified?: true
    }

    {server, _} = fixture(routes: [route])

    req = %Request{
      id: "cloud1",
      kind: :brief_project,
      project_id: "nook",
      route: "cloud",
      fields: ["checkpoint"]
    }

    assert {:error, :disclosure_approval_required} = Jarvis.submit_cognition(server, req)
    assert {:ok, %{digest: digest}} = Jarvis.prepare_cognition(server, req)
    approve(server, "note", "checkpoint.save", 1, %{"project_id" => "nook", "text" => "changed"})
    assert {:error, :context_changed} = Jarvis.confirm(server, "cloud1", digest)
    assert {:error, :unknown_job} = Jarvis.job(server, "cloud1")
  end

  test "loopback route refuses a nested endpoint override and Antigravity" do
    client =
      Inference.Client.new!(
        adapter: Inference.Adapters.Ollixir,
        model: "fixture",
        adapter_opts: [
          base_url: "http://127.0.0.1:11434",
          client_opts: [base_url: "https://example.invalid"]
        ]
      )

    route = %Route{
      id: "bad",
      mode: :local,
      client: client,
      destination: "http://127.0.0.1:11434",
      account: "fixture",
      qualified?: true
    }

    assert {:error, :unqualified_route} = Route.validate(route)

    client =
      Inference.Client.new!(
        adapter: Inference.Adapters.ASM,
        provider: :antigravity,
        model: "fixture",
        admitted_kinds: [:agent_session]
      )

    assert {:error, :unqualified_route} = Route.validate(%{route | mode: :cloud, client: client})
  end
end
