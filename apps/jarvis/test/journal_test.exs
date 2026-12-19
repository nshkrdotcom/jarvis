defmodule Jarvis.JournalTest do
  use ExUnit.Case, async: true
  alias Exqlite.Sqlite3, as: SQL
  alias Jarvis.{Contracts.EvidenceIdentity, Journal}
  alias Jarvis.Core.Workstation
  alias Jarvis.Contracts.EvidenceIdentity.Gap
  alias Jarvis.Contracts.RetainedReceipt
  alias Jarvis.Journal.{Context, Database, Query}

  defp event(rev, pos, path) do
    id = String.slice(Workstation.digest(rev), 0, 32)

    fields = %{
      "binding" => "file",
      "environment" => "local",
      "session" => "fixture",
      "resource" => Workstation.digest("file"),
      "mechanism" => "local-observer",
      "coverage" => "partial",
      "operation" => "modify",
      "path" => path
    }

    %EvidenceIdentity{
      kind: "filesystem.events",
      schema: 2,
      upstream_key: id,
      upstream_rev: "1",
      resource: Workstation.resource_id("file", fields),
      representation: "filesystem.events",
      origins: [
        [
          "fixture",
          0,
          0,
          {:bytes, :crypto.hash(:sha256, Base.decode16!(id, case: :lower))},
          pos,
          pos + 1
        ]
      ],
      occurred_us: pos,
      time_basis: "source_utc",
      uncertainty_us: nil,
      fields: fields,
      parts: []
    }
  end

  defp timeline(p) do
    grants = %{p.stream => %{retain: true, owner_display: true}}

    case Query.timeline(p, "A", grants, %{
           actor: String.duplicate("a", 64),
           from_us: 0,
           until_us: 100,
           cursor: nil
         }) do
      {:ok, %{entries: entries}} -> {:ok, entries}
      error -> error
    end
  end

  defp admit(p, gen, seq, previous, following, items, recorded) do
    Journal.admit(
      p,
      gen,
      seq,
      previous,
      following,
      items,
      recorded,
      System.monotonic_time(:millisecond) + 5_000,
      true
    )
  end

  # Exercise the supported guarded restriction boundary, with a deterministic
  # fixture standing in for the already-published independent host guard.
  defp restrict_and_rearm(p, generation, original) do
    assert {:ok, :ok} = Journal.disarm(p, %{p.stream => generation})
    assert {:ok, plan} = Journal.Restriction.preview(p, elem(p.stream, 0), original)
    token = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

    pending = %{
      "scope" => plan.scope,
      "original" => original,
      "digest" => plan.digest,
      "operation" => Base.encode16(:crypto.strong_rand_bytes(16), case: :lower),
      "next_token" => token
    }

    assert {:ok, %{originals: 1}} = Journal.Restriction.commit(p, pending, 100)
    assert Journal.Restriction.committed?(%{p | guard: token}, pending)
    assert {:ok, next} = Journal.boot(%{p | guard: token})
    assert {:ok, %{metadata: _}} = Journal.arm(next)
    assert {:ok, %{generation: writer}} = Journal.handoff(next)
    {next, writer}
  end

  defp parameters(extra_purposes \\ []) do
    %{
      profile: "p",
      limits: Jarvis.Contracts.ProfileLimits.defaults(),
      available_bytes: fn -> {:ok, 4_294_967_296} end,
      store: "s",
      digest: :crypto.strong_rand_bytes(32),
      revision: 1,
      guard: "g",
      db: nil,
      stream: {"A", "source", "main"},
      locator: "file",
      secret: :crypto.strong_rand_bytes(32),
      adapter: "source",
      representation: "filesystem.events",
      rules:
        JSON.encode!(
          for purpose <- ~w(capture retain owner_display index extract) ++ extra_purposes do
            %{"purpose" => purpose, "locator" => "file", "representation" => "filesystem.events"}
          end
        ),
      scope_epoch: 1,
      policy_rev: 1
    }
  end

  @tag :tmp_dir
  test "concurrent migrations and nested Repo selections isolate profiles", %{tmp_dir: dir} do
    alias Jarvis.Journal.Repo

    on_exit(fn -> File.rm_rf!(dir) end)
    profiles = for id <- ~w(first second), do: {Path.join(dir, id), %{parameters() | profile: id}}

    profiles
    |> Task.async_stream(fn {path, p} -> Database.create(path, p) end, timeout: 10_000)
    |> Enum.each(&assert({:ok, :ok} == &1))

    [{left, a}, {right, b}] = profiles
    assert {:ok, db1} = Database.open(left)
    assert {:ok, db2} = Database.open(right)

    try do
      Repo.on(db1, fn ->
        assert {:ok, %{rows: [["first"]]}} = Repo.query("SELECT profile_id FROM profile")
        assert {:ok, %{digest: digest}} = Journal.selection(%{b | db: db2})
        assert digest == b.digest
        assert {:error, :recovery_required} = Journal.selection(%{a | db: db2})
        assert Repo.get_dynamic_repo() == db1
      end)

      assert Repo.get_dynamic_repo() == Repo
    after
      Database.close(db1)
      Database.close(db2)
      :ok = Database.seal(left)
      :ok = Database.seal(right)
    end
  end

  defp open_database(file) do
    on_exit({:seal, file}, fn -> assert :ok = Database.seal(file) end)
    start_supervised!(%{id: Database, type: :supervisor, start: {Database, :open, [file]}})
  end

  defp create_database(dir, p) do
    on_exit(fn -> File.rm_rf!(dir) end)
    file = Path.join(dir, "journal.db")
    assert :ok = Database.create(file, p)
    {%{p | db: open_database(file)}, file}
  end

  @file_spec %{
    wire: 131_072,
    decoded: 131_072,
    representation: "filesystem.events",
    locator: "file"
  }
  @boot String.duplicate("b", 32)

  defp intake_gate(p) do
    [session, manager] =
      for _ <- 1..2 do
        start_supervised!(Supervisor.child_spec({Agent, fn -> nil end}, id: make_ref()))
      end

    native = start_supervised!({Jarvis.TestController, self()})
    streams = Enum.map(p.additional_streams, & &1.stream)
    grants = Map.new(streams, &{&1, %{capture: @file_spec, retain: true}})
    cap = :crypto.strong_rand_bytes(32)

    opts = %{
      owner: self(),
      capability: cap,
      journal: p,
      grants: Map.put(grants, p.stream, %{capture: @file_spec, retain: true})
    }

    gate = start_supervised!({Jarvis.ProfileGate, opts})
    :ok = Jarvis.register_host(gate, cap, session, manager, native)
    reader = self()

    open = fn {scope, source, key} ->
      {:ok, offer} =
        Agent.get(manager, fn _ -> Jarvis.delegate_source(gate, reader, scope, source, key) end)

      Jarvis.open_source(gate, offer)
    end

    control = fn frame -> Jarvis.TestController.control(native, gate, frame) end
    {gate, streams, open, control}
  end

  # Telemetry runs synchronously in the admission worker. The random boot ID
  # excludes every other instance, including concurrent tests and backlog I/O.
  def hold_writer(_, _, %{boot_id: boot}, {boot, test}) do
    send(test, {:held, self()})

    receive do
      :proceed -> :ok
    after
      5_000 -> exit(:writer_timeout)
    end
  end

  def hold_writer(_, _, _, _), do: :ok

  defp barrier(gate, phase) do
    ref = make_ref()
    config = {Jarvis.gate_health(gate).journal_boot_id, self()}
    :ok = :telemetry.attach(ref, [:jarvis, :admission, phase], &__MODULE__.hold_writer/4, config)
    on_exit(fn -> :telemetry.detach(ref) end)
  end

  defp wait_until_clear(gate, field) do
    Jarvis.TestEvents.after_event(gate, [:jarvis, :profile_gate, :drain], fn ->
      if Map.fetch!(Jarvis.gate_health(gate), field), do: :wait, else: {:done, :ok}
    end)
  end

  for {phase, seq, checkpoint} <- [{:start, 1, nil}, {:stop, 7, "next"}] do
    @tag :tmp_dir
    test "pause at admission #{phase} fences the fifth reader and preserves the frontier", %{
      tmp_dir: dir
    } do
      additional = for id <- 1..4, do: %{stream: {"A", "source-#{id}", "main"}}
      {p, _} = create_database(dir, Map.put(parameters(), :additional_streams, additional))
      {gate, streams, open, control} = intake_gate(p)
      assert :confirm_arm = control.({:arming, @boot, 1})
      assert :ok = control.({:confirmed, @boot, 1})
      assert {:ok, source, %{next_seq: 1}} = open.(p.stream)
      assert {:ok, first} = Jarvis.reserve_page(gate, source, @file_spec)
      assert :ok = Jarvis.begin_read(gate, first)

      leases =
        for stream <- streams do
          {:ok, lease, _} = open.(stream)
          lease
        end

      for lease <- Enum.take(leases, 3),
          do: assert({:ok, _} = Jarvis.reserve_page(gate, lease, @file_spec))

      barrier(gate, unquote(phase))
      gap = %Gap{reason: "overflow", count: 6, start_us: nil, end_us: 50}
      admission = :gen_server.send_request(gate, {:admit, first, 1, nil, "next", [gap]})
      assert_receive {:held, writer}, 2_000
      pending = :gen_server.send_request(gate, {:reserve, List.last(leases), @file_spec, self()})

      assert %{
               storage_busy: true,
               waiting: 1,
               usage: %{pages: 4, wire: 524_288, decoded: 524_288}
             } =
               Jarvis.gate_health(gate)

      assert :timeout = :gen_server.wait_response(pending, 0)
      assert {:error, :persistence_pending} = control.(:stop)
      assert {:reply, {:error, :stale_epoch}} = :gen_server.receive_response(pending, 1_000)
      assert %{phase: :closed, waiting: 0, usage: %{pages: 1}} = Jarvis.gate_health(gate)
      wait_until_clear(gate, :persistence_pending)
      :ok = Jarvis.release_page(gate, first)
      assert %{usage: %{pages: 1}} = Jarvis.gate_health(gate)
      send(writer, :proceed)
      assert {:reply, {:error, :denied}} = :gen_server.receive_response(admission, 2_000)
      assert %{usage: %{pages: 0}} = Jarvis.gate_health(gate)

      wait_until_clear(gate, :storage_busy)
      assert :confirm_arm = control.({:arming, @boot, 2})
      assert :ok = control.({:confirmed, @boot, 2})

      assert {:ok, _, %{next_seq: unquote(seq), checkpoint: unquote(checkpoint)}} =
               open.(p.stream)

      assert {:ok, fresh, _} = open.(List.last(streams))
      assert {:ok, ticket} = Jarvis.reserve_page(gate, fresh, @file_spec)
      :ok = Jarvis.release_page(gate, first)
      assert %{usage: %{pages: 1}} = Jarvis.gate_health(gate)
      :ok = Jarvis.release_page(gate, ticket)
      assert {:error, :persistence_pending} = control.(:stop)
      wait_until_clear(gate, :persistence_pending)
      wait_until_clear(gate, :storage_busy)
    end
  end

  @tag :tmp_dir
  test "indexed search requires both purposes and live read authority without model disclosure",
       %{tmp_dir: dir} do
    base = parameters()

    rules = fn purposes ->
      JSON.encode!(
        for purpose <- ~w(capture retain owner_display extract) ++ purposes do
          %{"purpose" => purpose, "locator" => "file", "representation" => "filesystem.events"}
        end
      )
    end

    authorized = {"A", "source", "main"}
    default = {"A", "default", "main"}
    index_only = {"A", "indexed", "main"}
    answer_only = {"A", "answeronly", "main"}

    other = [
      %{stream: default, rules: rules.([])},
      %{stream: index_only, rules: rules.(["index"])},
      %{stream: answer_only, rules: rules.(["answer"])}
    ]

    {p, _} =
      create_database(
        dir,
        %{base | rules: rules.(["index", "answer"])} |> Map.put(:additional_streams, other)
      )

    assert {:ok, p} = Journal.boot(p)
    assert {:ok, _} = Journal.arm(p)
    descriptors = Journal.streams(p)

    for {key, name} <- [
          {authorized, "authorized"},
          {default, "default"},
          {index_only, "indexed"},
          {answer_only, "answeronly"}
        ] do
      lane = descriptors[key]
      assert {:ok, %{generation: gen}} = Journal.handoff(lane)

      assert {:ok, %RetainedReceipt{}} =
               Journal.admit(
                 lane,
                 gen,
                 1,
                 nil,
                 "one",
                 [event(name, 1, "needle-#{name}")],
                 10,
                 System.monotonic_time(:millisecond) + 5_000,
                 false
               )
    end

    display = %{retain: true, owner_display: true, extract: true}
    grants = Map.new(Map.keys(descriptors), &{&1, display})
    assert {:error, :search_unavailable} = Query.answer(p, "A", grants, "needle")
    assert {:ok, %{search: %{lanes: [], synthesis: []}}} = Query.current(p, "A", grants)

    assert {:ok, %{entries: browsed}} =
             Query.timeline(p, "A", grants, %{
               actor: String.duplicate("a", 64),
               from_us: 0,
               until_us: 100,
               cursor: nil
             })

    assert length(browsed) == 4

    # Even a live answer grant cannot compensate for a missing persisted purpose.
    granted = Map.new(grants, fn {key, grant} -> {key, Map.put(grant, :answer, true)} end)

    assert {:ok, %{search: %{lanes: [^authorized], synthesis: []}}} =
             Query.current(p, "A", granted)

    assert {:ok, %{status: :evidence_only, entries: [entry]} = answer} =
             Query.answer(p, "A", granted, "needle")

    assert entry.bytes =~ "needle-authorized"
    refute entry.bytes =~ "needle-indexed"

    assert {:ok, %{status: :insufficient_evidence, entries: []}} =
             Query.answer(p, "A", granted, "nonmatching")

    assert {:error, :search_unavailable} =
             Query.answer(p, "A", Map.delete(granted, authorized), "needle")

    assert {:error, :no_eligible_route} =
             Query.synthesis_packet(p, "A", granted, "needle", answer)
  end

  describe "retained filesystem stream" do
    @describetag :tmp_dir
    setup %{tmp_dir: dir} = context do
      {p, file} = create_database(dir, parameters(Map.get(context, :extra_purposes, [])))
      assert {:ok, a} = Journal.boot(p)
      assert {:ok, %{{"A", "filesystem-originals"} => 0, metadata: _} = baseline} = Journal.arm(a)
      assert {:ok, %{generation: gen}} = Journal.handoff(a)
      %{journal: a, generation: gen, db_path: file, baseline: baseline}
    end

    test "collection counters are authorized and separate originals from coverage gaps", %{
      journal: p,
      generation: gen
    } do
      recorded = System.system_time(:microsecond)
      gap = %Gap{reason: "overflow", count: nil, start_us: nil, end_us: nil}
      assert {:ok, _} = admit(p, gen, 1, nil, "f", [event("r1", 1, "fixture"), gap], recorded)
      grants = %{p.stream => %{retain: true, owner_display: true}}
      assert {:ok, counts} = Query.collection(p, "A", grants)

      assert %{total: 1, recent: 1, last_recorded_us: ^recorded, gaps: %{"overflow" => 1}} =
               counts[p.stream]

      assert {:ok, empty} = Query.collection(p, "A", %{})
      assert empty == %{}
    end

    test "a live call interrupted after issue keeps the model blocked across reopen", %{
      journal: p,
      db_path: path
    } do
      parent = self()

      {worker, monitor} =
        spawn_monitor(fn ->
          observe =
            Jarvis.ModelExecution.transient(p, "A", "local", fn -> true end, fn _ -> :ok end)

          :ok = observe.(:issued)
          send(parent, :issued)
          exit(:interrupted)
        end)

      assert_receive :issued, 2000
      assert_receive {:DOWN, ^monitor, :process, ^worker, :interrupted}
      assert Journal.execution_uncertainty(p)
      stop_supervised!(Database)
      assert {:ok, reopened} = Journal.boot(%{p | db: open_database(path)})
      assert Journal.execution_uncertainty(reopened)
    end

    test "a confirmed return can settle after disarm but a different operation cannot", %{
      journal: p,
      generation: gen
    } do
      alias Jarvis.ModelExecution
      permit = fn -> true end
      capacity = fn _ -> :ok end
      first = ModelExecution.transient(p, "A", "local", permit, capacity)
      other = ModelExecution.transient(p, "A", "local", permit, capacity)
      assert :ok = first.(:issued)
      assert :ok = first.(:uncertain)
      assert {:ok, :ok} = Journal.disarm(p, %{p.stream => gen})
      assert {:error, :settlement_unavailable} = other.(:returned)
      assert Journal.execution_uncertainty(p)
      assert :ok = first.(:returned)
      refute Journal.execution_uncertainty(p)
      assert {:error, :issue_unavailable} = other.(:issued)
    end

    test "lost permission during issue cancels the durable fence before sending", %{journal: p} do
      parent = self()

      capacity = fn phase ->
        send(parent, phase)
        :ok
      end

      permit = fn -> not Journal.execution_uncertainty(p) end
      observe = Jarvis.ModelExecution.transient(p, "A", "local", permit, capacity)
      assert {:error, :denied} = observe.(:issued)
      assert_received :issued
      assert_received :returned
      refute Journal.execution_uncertainty(p)
    end

    defp admit_timeline(p, gen) do
      for {range, previous, following} <- [
            {1..32, nil, "a"},
            {33..64, "a", "b"},
            {65..65, "b", "c"}
          ] do
        items = Enum.map(range, &event("r#{&1}", &1, "timeout=3"))
        assert {:ok, _} = admit(p, gen, range.first, previous, following, items, 10)
      end
    end

    test "a timeline page is age-independent and binds continuation to the actor and admission cut",
         %{journal: p, generation: gen} do
      grants = %{p.stream => %{retain: true, owner_display: true}}

      admit_timeline(p, gen)

      request = %{actor: String.duplicate("a", 64), from_us: 0, until_us: 100, cursor: nil}

      assert {:ok, %{entries: rows, next: cursor, cut: cut}} =
               Query.timeline(p, "A", grants, request)

      assert length(rows) == 64
      assert {:ok, _} = admit(p, gen, 66, "c", "d", [event("new", 1, "timeout=4")], 20)
      next = %{request | cursor: cursor}

      assert {:error, :invalid_cursor} =
               Query.timeline(p, "A", grants, %{next | actor: String.duplicate("b", 64)})

      assert {:ok, %{cut: ^cut, entries: [%{occurred_us: 1}], next: nil}} =
               Query.timeline(p, "A", grants, next)
    end

    test "metadata pressure rolls back admission but preserves replay and maintenance", %{
      journal: p,
      generation: gen
    } do
      alias Jarvis.Journal.Budget
      assert {:ok, %{payload_bytes: 0, pressure: :normal}} = Budget.status(p)
      one = event("r1", 1, "timeout=3")
      assert {:ok, %{dispositions: [%{artifact: id}]}} = admit(p, gen, 1, nil, "one", [one], 10)
      assert {:ok, %{metadata_bytes: used, payload_bytes: bytes}} = Budget.status(p)
      assert bytes > byte_size("timeout=3")
      capped = %{p | limits: %{p.limits | "metadata_bytes" => used}}
      assert {:ok, %{pressure: :full}} = Budget.status(capped)
      assert {:ok, %{next_seq: 2}} = admit(capped, gen, 1, nil, "one", [one], 11)

      assert {:error, :capacity} =
               admit(capped, gen, 2, "one", "two", [event("r2", 2, "new")], 12)

      assert {:ok, %{payload_bytes: ^bytes}} = Budget.status(p)

      assert {:ok, %{next_seq: 3}} =
               admit(p, gen, 2, "one", "two", [event("r2", 2, "new")], 13)

      assert {:ok, %{payload_bytes: combined}} = Budget.status(p)
      {next, _} = restrict_and_rearm(p, gen, id)
      assert {:ok, %{payload_bytes: remaining}} = Budget.status(next)
      assert remaining > 0 and remaining == combined - bytes
    end

    test "capacity estimates use net byte growth" do
      alias Jarvis.Journal.Budget
      sample = %{elapsed_ms: 60_000, bytes: %{{"A", "raw"} => 500, metadata: 700}}

      assert %{pressure: :warning, forecast: %{bytes_per_hour: 6000, seconds_to_cap: 120}} =
               Budget.measure(sample, :metadata, 800, 1000)

      assert %{pressure: :normal, forecast: %{seconds_to_cap: 240, limiting: :capacity}} =
               Budget.measure(sample, {"A", "raw"}, 600, 1000)

      assert %{pressure: :full, forecast: %{seconds_to_cap: 0}} =
               Budget.measure(sample, :metadata, 1001, 1000)

      for unavailable <- [
            nil,
            %{sample | elapsed_ms: 59_999},
            %{sample | bytes: %{}},
            %{sample | bytes: %{metadata: 800}},
            %{sample | bytes: %{metadata: 900}}
          ] do
        assert %{forecast: :unknown} = Budget.measure(unavailable, :metadata, 800, 1000)
      end
    end

    test "a write crossing the budget rolls back the whole derived artifact", %{journal: p} do
      alias Jarvis.Journal.Budget
      assert {:ok, %{metadata_bytes: used} = before_write} = Budget.status(p)
      p = %{p | limits: %{p.limits | "metadata_bytes" => used + 4096}}
      assert {:ok, %{pressure: :warning}} = Budget.status(p)

      assert {:error, :capacity} =
               Budget.routine(p, fn ->
                 Journal.Evidence.derived(
                   p.db,
                   "A",
                   "task.claim",
                   "inferred",
                   12,
                   20,
                   %{"value" => String.duplicate("x", 65_536)},
                   []
                 )
               end)

      assert {:ok, %{metadata_bytes: ^used}} = Budget.status(p)

      assert {:ok, [[0]]} =
               Journal.SQL.snapshot(p.db, fn -> Journal.SQL.query(p.db, "scope_cut", ["A"]) end)

      assert before_write.pressure == :normal
    end

    test "low space after arm still permits replay and disarm", %{journal: p, generation: gen} do
      first = event("r1", 1, "timeout=3")
      assert {:ok, receipt} = admit(p, gen, 1, nil, "one", [first], 10)
      low = %{p | available_bytes: fn -> {:ok, p.limits["maintenance_reserve_bytes"]} end}
      assert {:ok, ^receipt} = admit(low, gen, 1, nil, "one", [first], 11)
      assert {:error, :capacity} = admit(low, gen, 2, "one", "two", [event("r2", 2, "new")], 12)
      assert {:ok, :ok} = Journal.disarm(low, %{p.stream => gen})
    end

    test "arming requires a measured maintenance reserve", %{journal: p, generation: gen} do
      assert {:ok, :ok} = Journal.disarm(p, %{p.stream => gen})

      assert {:error, :capacity} =
               Journal.arm(%{p | available_bytes: fn -> {:ok, 0} end})

      assert {:error, :capacity} = Journal.arm(Map.delete(p, :available_bytes))
      assert {:error, :capacity} = Journal.arm(%{p | limits: %{}})
      assert {:ok, %{metadata: _}} = Journal.arm(p)
    end

    test "only the disarmed winner selects a settings snapshot and its exact retry replays", %{
      journal: p,
      generation: gen,
      db_path: path
    } do
      owner = :crypto.strong_rand_bytes(32)
      digest = :crypto.strong_rand_bytes(32)
      assert {:error, :conflict} = Journal.activate(p, "one", owner, digest, 10)
      assert {:ok, :ok} = Journal.disarm(p, %{p.stream => gen})

      assert {:ok, %{status: :activated, revision: 2}} =
               Journal.activate(p, "one", owner, digest, 11)

      assert {:ok, %{status: :replayed, revision: 2}} =
               Journal.activate(p, "one", owner, digest, 12)

      assert {:error, :conflict} = Journal.activate(p, "one", owner, p.digest, 12)
      assert {:error, :conflict} = Journal.activate(p, "one", p.secret, digest, 12)
      assert {:error, :conflict} = Journal.activate(p, "two", owner, p.digest, 12)
      assert {:error, _} = Journal.boot(p)

      assert {:ok, %{revision: 2, digest: ^digest}} =
               Database.inspect_selection(path, p.profile, p.store, [p.guard])

      assert {:ok, %{revision: 2}} = Journal.boot(%{p | revision: 2, digest: digest})
    end

    test "model-off measurement is a direct authorized original read, with no background work", %{
      baseline: baseline,
      journal: p,
      generation: generation
    } do
      grants = %{p.stream => %{retain: true, extract: true, owner_display: true}}
      item = event("r1", 1, "timeout=3")

      assert {:ok, %RetainedReceipt{}} =
               Journal.admit(
                 p,
                 generation,
                 1,
                 nil,
                 "one",
                 [item],
                 10,
                 System.monotonic_time(:millisecond) + 5_000,
                 false
               )

      assert {:ok, %{measured_through: 1, measured: measured, interpreted: nil} = view} =
               Query.current(p, "A", grants)

      assert measured["fields"]["path"] == "timeout=3"
      assert view.units == %{}
      assert view.collecting == 0
      assert {:ok, false} = Context.pending?(p, "A")

      assert {:ok, {[], [[0]], [[0]]}} =
               Jarvis.Journal.SQL.snapshot(p.db, fn ->
                 {Jarvis.Journal.SQL.query(p.db, "extract_cursor", ["A"]),
                  Jarvis.Journal.Repo.query!(
                    "SELECT count(*) FROM artifact WHERE origin <> 'observed'"
                  ).rows, Jarvis.Journal.Repo.query!("SELECT count(*) FROM oban_jobs").rows}
               end)

      assert [%{forecast: :unknown}] = view.retention
      sample = Map.put(p, :growth, %{elapsed_ms: 60_000, bytes: baseline})

      assert {:ok, %{retention: [%{bytes: size, forecast: %{bytes_per_hour: rate}}]}} =
               Query.current(sample, "A", grants)

      assert rate == 60 * size

      assert {:ok, %RetainedReceipt{}} =
               Journal.admit(
                 p,
                 generation,
                 1,
                 nil,
                 "one",
                 [item],
                 12,
                 System.monotonic_time(:millisecond) + 5_000,
                 false
               )

      assert {:ok, ^view} = Query.current(p, "A", grants)

      assert {:ok, %{measured: nil}} =
               Query.current(p, "A", %{p.stream => %{retain: true, owner_display: true}})

      assert {:error, :denied} = Query.current(p, "A", %{})
    end

    test "lost ACK, writer handoff and identity conflicts roll back the entire page", %{
      journal: a,
      generation: gen
    } do
      # No Oban instance exists for this fixture. Evidence must commit and the
      # durable wanted frontier must advance before the best-effort wake.
      a = Map.put(a, :oban, {Jarvis.WorkQueue, self(), "fixture"})
      one = event("r1", 1, "timeout=3")

      assert {:ok, %{dispositions: [%{artifact: id, status: :accepted}]}} =
               admit(a, gen, 1, nil, "a", [one], 10)

      assert_receive {:journal_wake, "fixture", _}

      assert {:ok, [[1, 0]]} =
               Jarvis.Journal.SQL.snapshot(a.db, fn ->
                 Jarvis.Journal.SQL.query(a.db, "extract_cursor", ["A"])
               end)

      assert {:ok, %{generation: next, next_seq: 2, checkpoint: "a"}} = Journal.handoff(a)
      assert {:error, :stale_writer} = admit(a, gen, 1, nil, "a", [one], 11)
      assert {:ok, %{dispositions: [%{artifact: ^id}]}} = admit(a, next, 1, nil, "a", [one], 11)
      refute_received {:journal_wake, "fixture", _}

      assert {:error, :identity_conflict} =
               admit(a, next, 2, "a", "b", [event("r1", 1, "timeout=5")], 12)

      assert {:ok, %{dispositions: [%{artifact: ^id, status: :duplicate}]}} =
               admit(a, next, 2, "a", "b", [one], 13)

      refute_received {:journal_wake, "fixture", _}

      two = event("r2", 2, "timeout=5")
      three = event("r3", 3, "timeout=3")

      assert {:error, :identity_conflict} =
               admit(a, next, 3, "b", "d", [two, event("r1", 1, "conflicting")], 14)

      assert {:ok, [%{id: ^id}]} = timeline(a)

      assert {:error, :expired} =
               Journal.admit(
                 a,
                 next,
                 3,
                 "b",
                 "d",
                 [two, three],
                 15,
                 System.monotonic_time(:millisecond) - 1,
                 true
               )

      assert {:ok,
              %{
                first_seq: 3,
                end_seq: 4,
                next_seq: 5,
                dispositions: [
                  %{seq: 3, artifact: second},
                  %{seq: 4, artifact: third}
                ]
              }} =
               admit(a, next, 3, "b", "d", [two, three], 15)

      assert_received {:journal_wake, "fixture", _}
      assert second != third
      assert {:error, :replay_conflict} = admit(a, next, 3, "b", "c", [two], 16)
      assert {:error, :replay_conflict} = admit(a, next, 4, "c", "d", [three], 16)
      assert {:error, :replay_conflict} = admit(a, next, 3, "b", "d", [three, two], 16)
    end

    test "reopen checks guard and authority, then restrictions retire exact replay ranges", %{
      journal: p,
      generation: gen,
      db_path: file
    } do
      one = event("r1", 1, "timeout=3")
      two = event("r2", 2, "timeout=5")
      three = event("r3", 3, "timeout=3")
      assert {:ok, %{dispositions: [%{artifact: id}]}} = admit(p, gen, 1, nil, "a", [one], 10)
      assert {:ok, _} = admit(p, gen, 2, "a", "b", [one], 11)

      assert {:ok, %{dispositions: [%{artifact: second}, %{artifact: third}]}} =
               admit(p, gen, 3, "b", "d", [two, three], 12)

      stop_supervised!(Database)
      reopened = open_database(file)
      assert {:error, :recovery_required} = Journal.boot(%{p | db: reopened, guard: "stale"})
      assert {:ok, b} = Journal.boot(%{p | db: reopened})
      assert {:error, :stale_authority} = Journal.handoff(b)
      assert {:error, :stale_authority} = timeline(b)
      assert {:ok, %{metadata: _}} = Journal.arm(b)
      assert {:ok, %{generation: latest}} = Journal.handoff(b)
      assert {:error, :stale_authority} = timeline(%{p | db: reopened})
      assert {:ok, rows} = timeline(b)

      assert Enum.sort(Enum.map(rows, & &1.filesystem.path)) ==
               Enum.sort(~w(timeout=3 timeout=5 timeout=3))

      assert length(Enum.uniq_by(rows, & &1.id)) == 3
      {b, latest} = restrict_and_rearm(b, latest, id)

      assert {:ok, %{status: :retired, dispositions: [], next_seq: 5} = retired} =
               admit(b, latest, 1, nil, "a", [one], 19)

      page = %{first: 1, last: 1, following: "a", items: [one]}
      cursor = %{next_seq: 1, checkpoint: nil}

      assert {:ok, %{next_seq: 5, checkpoint: "d"}} =
               RetainedReceipt.advance(retired, page, cursor)

      # A retired range can cover replay, but cannot jump over an unsubmitted page.
      assert {:error, :receipt_conflict} =
               RetainedReceipt.advance(
                 %{retired | first_seq: 2, end_seq: 2},
                 %{page | first: 2, last: 2},
                 cursor
               )

      assert {:error, :receipt_conflict} = RetainedReceipt.advance(retired, page, %{})

      assert {:error, :receipt_conflict} =
               RetainedReceipt.advance(retired, %{page | items: []}, cursor)

      assert {:error, :receipt_conflict} =
               RetainedReceipt.advance(%{retired | retirement: nil}, page, cursor)

      assert {:ok, %{dispositions: [%{status: :retired, artifact: nil}]}} =
               admit(b, latest, 5, "d", "e", [one], 20)

      assert {:ok, [_, _]} = timeline(b)

      assert {:ok, %{next_seq: 6, dispositions: [%{artifact: ^second}, %{artifact: ^third}]}} =
               admit(b, latest, 3, "b", "d", [two, three], 21)

      {b, latest} = restrict_and_rearm(b, latest, second)
      assert {:error, :replay_conflict} = admit(b, latest, 3, "b", "c", [two], 22)

      assert {:ok, %{status: :retired, dispositions: [], next_seq: 6, end_seq: 4}} =
               admit(b, latest, 3, "b", "d", [two, three], 22)

      assert {:ok, [%{id: ^third}]} = timeline(b)
    end

    test "concurrent queue and journal transactions commit exactly once per caller", %{journal: p} do
      alias Jarvis.Journal.Repo

      Repo.on(p.db, fn ->
        Repo.query!("CREATE TABLE contention (value INTEGER NOT NULL)")
        Repo.query!("INSERT INTO contention VALUES (0)")
      end)

      increment = fn ->
        [[value]] = Repo.query!("SELECT value FROM contention").rows
        Repo.query!("UPDATE contention SET value = ?", [value + 1])
        value + 1
      end

      results =
        1..48
        |> Task.async_stream(
          fn i ->
            if rem(i, 2) == 0 do
              Repo.on(p.db, fn -> Repo.transaction(increment) end)
            else
              Journal.SQL.transaction(p.db, increment)
            end
          end,
          max_concurrency: 8
        )
        |> Enum.map(fn {:ok, {:ok, n}} -> n end)

      assert Enum.sort(results) == Enum.to_list(1..48)
    end

    test "implicit job transactions reserve a writer while explicit snapshots allow another writer",
         %{journal: p, db_path: file} do
      alias Jarvis.Journal.Repo
      {:ok, other} = SQL.open(file)

      try do
        :ok = SQL.set_busy_timeout(other, 0)

        Repo.on(p.db, fn ->
          assert {:ok, :held} =
                   Repo.transaction(fn ->
                     assert {:error, "database is locked"} = SQL.execute(other, "BEGIN IMMEDIATE")
                     :held
                   end)
        end)

        assert {:ok, :ok} =
                 Journal.SQL.snapshot(p.db, fn ->
                   assert [[_]] = Journal.SQL.query(p.db, "scope_cut", ["A"])
                   assert :ok = SQL.execute(other, "BEGIN IMMEDIATE")
                   SQL.execute(other, "ROLLBACK")
                 end)
      after
        :ok = SQL.close(other)
      end
    end

    test "a gap-only advance appears in restore review and stays retired after recovery", %{
      journal: p,
      generation: gen,
      db_path: file
    } do
      alias Jarvis.Journal.Recovery
      assert {:error, :denied} = Recovery.state(p)
      assert {:ok, :ok} = Journal.disarm(p, %{p.stream => gen})
      path = file <> ".snapshot"
      assert :ok = Database.backup(p.db, path)
      assert {:ok, snapshot} = Database.inspect_summary(path)
      assert {:ok, _} = Journal.arm(p)
      assert {:ok, %{generation: writer}} = Journal.handoff(p)
      gap = %Gap{reason: "overflow", count: 6, start_us: nil, end_us: 50}
      assert {:ok, _} = admit(p, writer, 1, nil, "next", [gap], 51)
      assert {:ok, :ok} = Journal.disarm(p, %{p.stream => writer})
      assert {:ok, current} = Recovery.state(p)
      assert snapshot.cut == current.cut

      assert {:ok, [%{scope: "A", source: "source", stream: "main", first: 1, last: 6}]} =
               Recovery.losses(snapshot.streams, current.streams)

      assert {:error, :restore_boundary} = Recovery.losses(current.streams, snapshot.streams)
      assert {:error, :restore_boundary} = Recovery.losses(current.streams, [])
      [row] = current.streams

      assert {:error, :restore_boundary} =
               Recovery.losses([List.replace_at(row, 5, "other")], current.streams)

      stop_supervised!(Database)
      staged = %{p | db: open_database(path)}
      assert {:ok, :restored} = Recovery.restore(staged, current, "fresh")
      assert {:ok, restored} = Journal.boot(%{staged | store: "fresh"})
      assert {:ok, _} = Journal.arm(restored)

      assert {:ok, %{generation: new, next_seq: 7, checkpoint: "next"}} =
               Journal.handoff(restored)

      assert {:ok, %{status: :retired, retirement: :restore_loss, next_seq: 7}} =
               admit(restored, new, 1, nil, "next", [gap], 52)
    end

    test "known and unknown gaps occupy exact sequence widths", %{journal: b, generation: latest} do
      gap = %Gap{reason: "overflow", count: 6, start_us: nil, end_us: 50}
      unknown = %Gap{reason: "source_restart", count: nil, start_us: 50, end_us: nil}

      assert {:ok,
              %{
                first_seq: 1,
                end_seq: 7,
                next_seq: 8,
                dispositions: [
                  %{seq: 1, end_seq: 6, status: :gap},
                  %{seq: 7, end_seq: 7, status: :gap}
                ]
              } = gap_receipt} = admit(b, latest, 1, nil, "f", [gap, unknown], 51)

      page = %{first: 1, last: 7, following: "f", items: [gap, unknown]}
      cursor = %{next_seq: 1, checkpoint: nil, generation: latest}

      assert {:ok, %{next_seq: 8, checkpoint: "f", generation: ^latest}} =
               RetainedReceipt.advance(gap_receipt, page, cursor)

      assert {:error, :receipt_conflict} =
               RetainedReceipt.advance(%{gap_receipt | frontier_checkpoint: "e"}, page, cursor)

      assert {:error, :receipt_conflict} =
               RetainedReceipt.advance(gap_receipt, %{page | items: [unknown, gap]}, cursor)

      assert {:error, :receipt_conflict} =
               RetainedReceipt.advance(gap_receipt, page, %{cursor | next_seq: 9})

      assert {:ok, ^gap_receipt} = admit(b, latest, 1, nil, "f", [gap, unknown], 52)
      assert {:error, :replay_conflict} = admit(b, latest, 1, nil, "f", [%{gap | count: 7}], 53)

      assert {:error, :invalid_gap} =
               admit(b, latest, 8, "f", "g", [%{gap | reason: "arbitrary"}], 54)

      assert {:ok, %{scanned: 0, wanted: 0, count: 0}} = Context.discover(b, "A", %{}, 55)
    end

    @tag :slow
    @tag reason:
           "A competing SQLite writer must hold the database through the real busy timeout to prove atomic disarm."
    @tag :capture_log
    test "disarm changes mode and generation together after lock contention", %{
      journal: b,
      generation: latest,
      db_path: file
    } do
      assert {:error, :write_conflict} = Journal.disarm(b, %{b.stream => latest - 1})
      assert {:ok, _} = timeline(b)
      assert {:ok, blocker} = SQL.open(file)

      try do
        :ok = SQL.execute(blocker, "BEGIN IMMEDIATE")
        assert {:error, :busy} = Journal.disarm(b, %{b.stream => latest})
        :ok = SQL.execute(blocker, "ROLLBACK")
      after
        :ok = SQL.close(blocker)
      end

      assert {:ok, :ok} = Journal.disarm(b, %{b.stream => latest})
      assert {:error, :stale_authority} = timeline(b)
      assert {:ok, %{metadata: _}} = Journal.arm(b)
      assert {:ok, %{generation: after_stop, next_seq: 1}} = Journal.handoff(b)
      assert after_stop == latest + 2
    end
  end
end
