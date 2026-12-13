defmodule Jarvis.JournalTest do
  use ExUnit.Case, async: true
  alias Exqlite.Sqlite3, as: SQL
  alias Jarvis.{Contracts.EvidenceIdentity, Journal}
  alias Jarvis.Contracts.EvidenceIdentity.Gap
  alias Jarvis.Contracts.RetainedReceipt
  alias Jarvis.Journal.{Context, Database, Query}

  defp edit(rev, pos, text) do
    %EvidenceIdentity{
      kind: "editor.change",
      schema: 1,
      upstream_key: "buf",
      upstream_rev: rev,
      resource: "file",
      representation: "editor.text",
      origins: [["doc", pos, pos, nil, pos, pos + 1]],
      occurred_us: pos,
      time_basis: "source_utc",
      uncertainty_us: nil,
      fields: %{},
      parts: [
        %{key: "text", media: "text/plain", fidelity: "source_text", bytes: text, extent: nil}
      ]
    }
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
      System.monotonic_time(:millisecond) + 5_000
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
      stream: {"A", "editor", "main"},
      locator: "file",
      secret: :crypto.strong_rand_bytes(32),
      adapter: "editor",
      representation: "editor.text",
      rules:
        JSON.encode!(
          for purpose <- ~w(capture retain owner_display index extract) ++ extra_purposes do
            %{"purpose" => purpose, "locator" => "file", "representation" => "editor.text"}
          end
        ),
      scope_epoch: 1,
      expiry_clock: fn _ -> {:ok, 0} end,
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

  defp interpret(p, original, existing, occurred, value, task_count \\ 1) do
    assert {:ok, result} =
             Journal.SQL.transaction(p.db, fn ->
               packet = %{
                 candidates: %{"t" => existing},
                 refs: %{"e" => %{id: original, key: "text", extent: [0, 9]}}
               }

               changes = [
                 %{
                   "subject_ref" => "t",
                   "refs" => ["e"],
                   "field" => "objective",
                   "value" => value
                 }
               ]

               questions = [
                 %{
                   "subject_ref" => "t",
                   "refs" => ["e"],
                   "text" => "Why?",
                   "missing_fact" => "cause"
                 }
               ]

               accepted = %{
                 "changes" => changes,
                 "questions" => questions,
                 "links" => [],
                 "alternatives" => []
               }

               id =
                 Journal.Evidence.derived(
                   p.db,
                   "A",
                   "context.interpreted",
                   "inferred",
                   occurred,
                   25,
                   accepted,
                   [original]
                 )

               Journal.Tasks.reduce(p.db, "A", id, accepted, packet, occurred, 25)
               rows = Journal.SQL.query(p.db, "task_current_rows", ["A"])
               assert length(rows) == task_count
               [[task, _, rev] | _] = rows
               [[cut]] = Journal.SQL.query(p.db, "scope_cut", ["A"])
               {task, rev, cut}
             end)

    result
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

  @live_spec %{wire: 131_072, decoded: 131_072, representation: "activity.events", locator: "win"}
  @edit_spec %{@live_spec | representation: "editor.text", locator: "file"}
  @boot String.duplicate("b", 32)

  defp intake_gate(p) do
    [session, manager, native] =
      for _ <- 1..3 do
        start_supervised!(Supervisor.child_spec({Agent, fn -> nil end}, id: make_ref()))
      end

    streams = for id <- 1..4, do: {"A", "desktop", Integer.to_string(id)}
    grants = Map.new(streams, &{&1, %{capture: @live_spec, live_apply: true}})
    cap = :crypto.strong_rand_bytes(32)

    opts = %{
      owner: self(),
      capability: cap,
      journal: p,
      grants: Map.put(grants, p.stream, %{capture: @edit_spec, retain: true})
    }

    gate = start_supervised!({Jarvis.ProfileGate, opts})
    :ok = Jarvis.register_host(gate, cap, session, manager, native)
    reader = self()

    open = fn {scope, source, key} ->
      {:ok, offer} =
        Agent.get(manager, fn _ -> Jarvis.delegate_source(gate, reader, scope, source, key) end)

      Jarvis.open_source(gate, offer)
    end

    control = fn frame -> Agent.get(native, fn _ -> Jarvis.native_state(gate, frame) end) end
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
      {p, _} = create_database(dir, parameters())
      {gate, streams, open, control} = intake_gate(p)
      assert :confirm_arm = control.({:arming, @boot, 1})
      assert :ok = control.({:confirmed, @boot, 1})
      assert {:ok, editor, %{next_seq: 1}} = open.(p.stream)
      assert {:ok, first} = Jarvis.reserve_page(gate, editor, @edit_spec)
      assert :ok = Jarvis.begin_read(gate, first)

      live =
        for stream <- streams do
          {:ok, lease, _} = open.(stream)
          lease
        end

      for lease <- Enum.take(live, 3),
          do: assert({:ok, _} = Jarvis.reserve_page(gate, lease, @live_spec))

      barrier(gate, unquote(phase))
      gap = %Gap{reason: "overflow", count: 6, start_us: nil, end_us: 50}
      admission = :gen_server.send_request(gate, {:admit, first, 1, nil, "next", [gap]})
      assert_receive {:held, writer}, 2_000
      pending = :gen_server.send_request(gate, {:reserve, List.last(live), @live_spec})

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
      assert {:ok, ticket} = Jarvis.reserve_page(gate, fresh, @live_spec)
      :ok = Jarvis.release_page(gate, first)
      assert %{usage: %{pages: 1}} = Jarvis.gate_health(gate)
      :ok = Jarvis.release_page(gate, ticket)
      assert {:error, :persistence_pending} = control.(:stop)
      wait_until_clear(gate, :persistence_pending)
      wait_until_clear(gate, :storage_busy)
    end
  end

  @tag :tmp_dir
  test "the same document can nominate a task across separately authorized editor bindings", %{
    tmp_dir: dir
  } do
    alias Jarvis.Journal.Interpretation
    second = {"A", "editor2", "main"}
    params = Map.put(parameters(["interpret"]), :additional_streams, [%{stream: second}])
    {p, _} = create_database(dir, params)
    assert {:ok, p} = Journal.boot(p)
    assert {:ok, _} = Journal.arm(p)
    assert {:ok, %{generation: g1}} = Journal.handoff(p)
    other = Journal.streams(p)[second]
    assert {:ok, %{generation: g2}} = Journal.handoff(other)
    route = Jarvis.TestInference.route(%{})
    grant = %{retain: true, extract: true, owner_display: true, interpret: %{route: route}}
    grants = %{p.stream => grant, second => grant}

    assert {:ok, %{dispositions: [%{artifact: first}]}} =
             admit(p, g1, 1, nil, "one", [edit("r1", 1, "exporting")], 10)

    {task, _, _} = interpret(p, first, nil, 20, "export")

    assert {:ok, %{dispositions: [%{artifact: next}]}} =
             admit(other, g2, 1, nil, "one", [edit("r2", 30, "verify export")], 31)

    candidates = fn access ->
      Journal.SQL.snapshot(p.db, fn ->
        [row] = Journal.SQL.query(p.db, "original_info", ["A", next])
        Journal.Tasks.candidates(p, "A", row, access, route)
      end)
    end

    assert {:ok, []} = candidates.(Map.delete(grants, p.stream))
    assert {:ok, [%{task: ^task, original: ^first}]} = candidates.(grants)
    assert {:ok, _} = Context.discover(p, "A", grants, 3_000_000)
    assert {:ok, _} = Context.discover(p, "A", grants, 3_000_001)
    assert {:ok, [_, unit]} = Interpretation.pending_units(p, "A")

    assert {:ok, %{packet: packet} = job} =
             Interpretation.prepare(p, "A", grants, 3_000_002, unit)

    assert [%{"ref" => "t1", "evidence" => [prior]}] = packet.model["candidate_tasks"]
    assert packet.refs[prior].id == first
    assert [primary] = packet.primary_refs
    assert packet.refs[primary].id == next

    proposal = %{
      "changes" => [
        %{
          "operation" => "assert",
          "field" => "activity",
          "value" => "check export",
          "subject_ref" => "t1",
          "confidence" => "medium",
          "refs" => [primary, prior]
        }
      ],
      "questions" => [],
      "links" => [],
      "alternatives" => []
    }

    assert {:ok, :ok} = Interpretation.provider_phase(p, job, :issued)
    assert {:ok, :ok} = Interpretation.provider_phase(p, job, :returned)
    assert {:ok, :accepted} = Interpretation.settle(p, grants, job, {:ok, proposal}, 3_000_003)
    assert {:ok, view} = Journal.Tasks.resume(p, "A", grants, task, 1000, 100)

    assert %{
             excerpts: [
               %{id: ^next, resource: "file", full_bytes: 13},
               %{id: ^first, resource: "file", full_bytes: 9}
             ]
           } =
             Enum.find(view.claims, &(&1.field == "activity"))

    for one_sided <- [[primary], [prior]] do
      incomplete = put_in(proposal, ["changes", Access.at(0), "refs"], one_sided)

      assert {:error, :unsupported_proposal} =
               Jarvis.Core.CognitiveProposal.validate(incomplete, packet)
    end
  end

  describe "retained editor stream" do
    @describetag :tmp_dir
    setup %{tmp_dir: dir} = context do
      {p, file} = create_database(dir, parameters(Map.get(context, :extra_purposes, [])))
      assert {:ok, a} = Journal.boot(p)
      assert {:ok, %{{"A", "editor-snapshots"} => 0, metadata: _} = baseline} = Journal.arm(a)
      assert {:ok, %{generation: gen}} = Journal.handoff(a)
      %{journal: a, generation: gen, db_path: file, baseline: baseline}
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

    test "an expiry approval binds the stopped snapshot even when due totals match", %{
      journal: p,
      generation: gen
    } do
      alias Jarvis.Journal.Retention
      assert {:error, :denied} = Retention.preview(p, 100)
      assert {:ok, :ok} = Journal.disarm(p, %{p.stream => gen})
      assert {:ok, %{due: [], digest: first} = review} = Retention.preview(p, 100)
      assert {:ok, ^review} = Retention.preview(p, 100)
      assert {:ok, %{digest: changed}} = Retention.preview(p, 101)
      refute first == changed
      assert {:ok, _} = Journal.arm(p)
      assert {:ok, %{generation: next}} = Journal.handoff(p)
      assert {:ok, _} = admit(p, next, 1, nil, "one", [edit("r1", 1, "timeout=3")], 10)
      assert {:ok, :ok} = Journal.disarm(p, %{p.stream => next})
      assert {:ok, %{due: [], digest: second}} = Retention.preview(p, 100)
      refute first == second

      assert {:ok, %{due: [["A", "editor-snapshots", 1, bytes]], affected: 1}} =
               Retention.preview(p, 3_000_000_000_000)

      assert bytes > 0
    end

    test "a superseded discovery worker cannot expire the new owner's history", %{
      journal: p,
      generation: gen
    } do
      grants = %{p.stream => %{retain: true, owner_display: true, extract: true}}

      assert {:ok, %{dispositions: [%{artifact: id}]}} =
               admit(p, gen, 1, nil, "one", [edit("r1", 1, "timeout=3")], 10)

      assert {:ok, :ok} = Journal.disarm(p, %{p.stream => gen})
      assert {:ok, next} = Journal.boot(p)
      assert {:ok, %{metadata: _}} = Journal.arm(next)
      stale = %{p | expiry_clock: fn deadline -> {:ok, deadline} end}
      assert {:error, :stale_authority} = Context.discover(stale, "A", grants, 12)
      assert {:ok, [%{id: ^id}]} = Journal.history(next)
    end

    test "one validated expiry sample retires due evidence, keeps newer work and fences replay",
         %{journal: p, generation: gen} do
      grants = %{p.stream => %{retain: true, owner_display: true, extract: true}}
      one = edit("r1", 1, "timeout=3")
      assert {:ok, _} = admit(p, gen, 1, nil, "one", [one], 10)

      assert {:ok, %{dispositions: [%{artifact: retained}]}} =
               admit(p, gen, 2, "one", "two", [edit("r2", 2, "timeout=6")], 100)

      test_pid = self()

      due = %{
        p
        | expiry_clock: fn deadline ->
            send(test_pid, :expiry_probe)
            {:ok, deadline}
          end
      }

      assert {:ok, %{count: 1}} = Context.discover(due, "A", grants, 102)
      assert_received :expiry_probe
      refute_received :expiry_probe
      assert {:ok, [%{id: ^retained}]} = Journal.history(p)
      assert {:ok, %{status: :retired}} = admit(p, gen, 1, nil, "one", [one], 103)

      assert {:ok, %{dispositions: [%{status: :retired}]}} =
               admit(p, gen, 3, "two", "three", [one], 104)

      assert {:ok, [%{id: ^retained}]} = Journal.history(p)
    end

    @tag extra_purposes: ["answer"]
    test "expired matches cannot crowd the one live result out of ranked retrieval", %{
      journal: p,
      generation: gen
    } do
      grants = %{p.stream => %{retain: true, owner_display: true, answer: true}}

      for {range, previous, following} <- [{1..32, nil, "a"}, {33..64, "a", "b"}] do
        items = Enum.map(range, &edit("r#{&1}", &1 + 1, "timeout=3"))
        assert {:ok, _} = admit(p, gen, range.first, previous, following, items, 10)
      end

      assert {:ok, %{dispositions: [%{artifact: live}]}} =
               admit(p, gen, 65, "b", "c", [edit("late", 1, "timeout=3")], 100)

      due = %{p | expiry_clock: fn deadline -> {:ok, deadline} end}
      assert {:ok, %{entries: [%{id: ^live}]}} = Query.answer(due, "A", grants, "timeout")

      assert {:ok, %{entries: rows, lexical_coverage: :limited}} =
               Query.answer(p, "A", grants, "timeout")

      assert length(rows) == 8
      uncertain = %{p | expiry_clock: fn _ -> {:error, :clock_uncertain} end}

      assert {:ok, %{entries: [], lexical_coverage: :clock_uncertain}} =
               Query.answer(uncertain, "A", grants, "timeout")
    end

    defp admit_timeline(p, gen) do
      for {range, previous, following} <- [
            {1..32, nil, "a"},
            {33..64, "a", "b"},
            {65..65, "b", "c"}
          ] do
        items = Enum.map(range, &edit("r#{&1}", &1, "timeout=3"))
        assert {:ok, _} = admit(p, gen, range.first, previous, following, items, 10)
      end
    end

    test "a timeline page samples expiry once and binds continuation to the actor and admission cut",
         %{journal: p, generation: gen} do
      grants = %{p.stream => %{retain: true, owner_display: true}}

      admit_timeline(p, gen)

      reader = self()

      sampled = %{
        p
        | expiry_clock: fn _ ->
            send(reader, :sample)
            {:ok, 0}
          end
      }

      request = %{actor: String.duplicate("a", 64), from_us: 0, until_us: 100, cursor: nil}

      assert {:ok, %{entries: rows, next: cursor, cut: cut}} =
               Query.timeline(sampled, "A", grants, request)

      assert length(rows) == 64
      assert_received :sample
      refute_received :sample
      assert {:ok, _} = admit(p, gen, 66, "c", "d", [edit("new", 1, "timeout=4")], 20)
      next = %{request | cursor: cursor}

      assert {:error, :invalid_cursor} =
               Query.timeline(sampled, "A", grants, %{next | actor: String.duplicate("b", 64)})

      assert {:ok, %{cut: ^cut, entries: [%{occurred_us: 1}], next: nil}} =
               Query.timeline(sampled, "A", grants, next)
    end

    test "expiry drains in bounded batches before discovery can advance", %{
      journal: p,
      generation: gen
    } do
      grants = %{p.stream => %{retain: true, owner_display: true, extract: true}}

      admit_timeline(p, gen)

      due = %{p | expiry_clock: fn deadline -> {:ok, deadline} end}
      assert {:ok, %{expired: 64, expiry_pending: true}} = Context.discover(due, "A", grants, 99)
      assert {:ok, [_]} = Journal.history(p)

      assert {:ok, %{expired: 1, expiry_pending: false, count: 0}} =
               Context.discover(due, "A", grants, 100)

      assert {:ok, []} = Journal.history(p)
      assert {:ok, %{payload_bytes: 0}} = Journal.Budget.status(p)
    end

    test "metadata pressure rolls back admission but preserves replay and maintenance", %{
      journal: p,
      generation: gen
    } do
      alias Jarvis.Journal.Budget
      assert {:ok, %{payload_bytes: 0, pressure: :normal}} = Budget.status(p)
      one = edit("r1", 1, "timeout=3")
      assert {:ok, %{dispositions: [%{artifact: id}]}} = admit(p, gen, 1, nil, "one", [one], 10)
      assert {:ok, %{metadata_bytes: used, payload_bytes: bytes}} = Budget.status(p)
      assert bytes > byte_size("timeout=3")
      capped = %{p | limits: %{p.limits | "metadata_bytes" => used}}
      assert {:ok, %{pressure: :full}} = Budget.status(capped)
      assert {:ok, %{next_seq: 2}} = admit(capped, gen, 1, nil, "one", [one], 11)

      assert {:error, :capacity} =
               admit(capped, gen, 2, "one", "two", [edit("r2", 2, "new")], 12)

      assert {:ok, %{payload_bytes: ^bytes}} = Budget.status(p)

      assert {:ok, %{next_seq: 3}} =
               admit(p, gen, 2, "one", "two", [edit("r2", 2, "new")], 13)

      {next, _} = restrict_and_rearm(p, gen, id)
      assert {:ok, %{payload_bytes: remaining}} = Budget.status(next)
      assert remaining == bytes - byte_size("timeout=3") + byte_size("new")
    end

    test "capacity estimates use net growth and identify a time-limited policy" do
      alias Jarvis.Journal.Budget
      sample = %{elapsed_ms: 60_000, bytes: %{{"A", "raw"} => 500, metadata: 700}}

      assert %{pressure: :warning, forecast: %{bytes_per_hour: 6000, seconds_to_cap: 120}} =
               Budget.measure(sample, :metadata, 800, 1000)

      assert %{pressure: :normal, forecast: %{seconds_to_cap: 240, limiting: :time}} =
               Budget.measure(sample, {"A", "raw"}, 600, 1000, 120_000_000)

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
      first = edit("r1", 1, "timeout=3")
      assert {:ok, receipt} = admit(p, gen, 1, nil, "one", [first], 10)
      low = %{p | available_bytes: fn -> {:ok, p.limits["maintenance_reserve_bytes"]} end}
      assert {:ok, ^receipt} = admit(low, gen, 1, nil, "one", [first], 11)
      assert {:error, :capacity} = admit(low, gen, 2, "one", "two", [edit("r2", 2, "new")], 12)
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

    defp projection_task(p, generation) do
      grants = %{p.stream => %{retain: true, owner_display: true, project: true}}

      assert {:ok, %{dispositions: [%{artifact: original}]}} =
               admit(p, generation, 1, nil, "one", [edit("r1", 1, "timeout=3")], 10)

      {task, revision, cut} = interpret(p, original, nil, 20, "first")
      {grants, task, revision, cut}
    end

    defmodule RecallFixture do
      def execute(%{offline: true}, _), do: :unavailable

      def execute(%{documents: documents}, %{
            action: :recall,
            generation: bank,
            question: question
          }) do
        request = fn :post, _, _ ->
          facts =
            Map.new(documents, fn {id, doc} ->
              {id, %{id: id, document_id: doc, text: "untrusted provider text"}}
            end)

          observation = %{
            id: "obs",
            type: "observation",
            source_fact_ids: ["one", "two"],
            text: "remote summary"
          }

          # Multiple observations can point back to the same pair of documents.
          {:ok, 200,
           JSON.encode!(%{results: List.duplicate(observation, 6), source_facts: facts})}
        end

        Jarvis.Cognition.Hindsight.recall(request, bank, question)
      end
    end

    @tag extra_purposes: ["project", "answer"]
    test "a paraphrase reopens both authorized originals or rejects the entire observation", %{
      journal: p,
      generation: gen
    } do
      alias Jarvis.Journal.{Memory, Tasks}
      {grants, first, rev, cut} = projection_task(p, gen)
      grants = put_in(grants, [p.stream, :answer], true)
      assert {:ok, %{claims: [%{artifact: claim}]}} = Tasks.resume(p, "A", grants, first, cut, 20)
      assert {:ok, _} = Memory.select(p, "A", grants, first, rev, claim, 26)

      assert {:ok, %{dispositions: [%{artifact: original}]}} =
               admit(p, gen, 2, "one", "two", [edit("r2", 2, "timeout=9")], 30)

      {second, rev2, cut2} = interpret(p, original, nil, 40, "second", 2)

      assert {:ok, %{claims: [%{artifact: claim2}]}} =
               Tasks.resume(p, "A", grants, second, cut2, 40)

      assert {:ok, _} = Memory.select(p, "A", grants, second, rev2, claim2, 46)

      route = %{fingerprint: "local", adapter: RecallFixture}
      assert {:ok, a} = Memory.prepare(p, "A", grants, route)
      assert {:ok, :applied} = Memory.settle(p, grants, a, :verified)
      assert {:ok, b} = Memory.prepare(p, "A", grants, route)
      assert {:ok, :published} = Memory.settle(p, grants, b, :verified)
      config = Map.put(route, :documents, %{"one" => a.document, "two" => b.document})
      question = "delay"

      search = fn settings ->
        Memory.recall(p, "A", grants, settings, question, fn -> true end)
      end

      assert {:ok, %{entries: []}} = Query.answer(p, "A", grants, question)
      assert {:ok, %{entries: hits, memory: :available}} = search.(config)
      assert Enum.sort(Enum.map(hits, & &1.bytes)) == ["timeout=3", "timeout=9"]
      assert Enum.all?(hits, &(&1.discovery == :semantic_candidate))
      offline = Map.put(config, :offline, true)

      assert {:ok,
              %{
                entries: [],
                memory: :unavailable,
                memory_coverage: %{queried: 1, failed: 1, skipped: 0}
              }} = search.(offline)

      assert {:ok,
              %{
                entries: [],
                memory: :unavailable,
                memory_coverage: %{queried: 0, failed: 0, skipped: 1}
              }} =
               Memory.recall(p, "A", grants, config, question, fn -> false end)

      assert {:ok, %{entries: local, memory: :unavailable}} =
               Memory.recall(p, "A", grants, offline, "timeout", fn -> true end)

      assert length(local) == 2
      assert Enum.all?(local, &(&1.discovery == :lexical))

      incomplete = %{config | documents: Map.delete(config.documents, "two")}

      assert {:ok,
              %{
                entries: [],
                memory: :partial,
                memory_coverage: %{queried: 1, failed: 0, skipped: 0}
              }} = search.(incomplete)

      assert {:ok, _} =
               Tasks.correct_task(
                 p,
                 "A",
                 grants,
                 first,
                 rev,
                 %{field: "objective", value: "corrected"},
                 50
               )

      assert {:ok, %{entries: [], memory: :no_eligible_generation}} = search.(config)
    end

    defp issued_projection(p, generation) do
      alias Jarvis.Journal.{Memory, Tasks}
      {grants, task, revision, cut} = projection_task(p, generation)
      config = %{fingerprint: "local"}
      assert {:ok, %{claims: [%{artifact: claim}]}} = Tasks.resume(p, "A", grants, task, cut, 20)
      assert {:ok, %{selection: _}} = Memory.select(p, "A", grants, task, revision, claim, 26)
      assert {:ok, %{action: :retain} = job} = Memory.prepare(p, "A", grants, config)
      {grants, config, job}
    end

    @tag extra_purposes: ["project"]
    test "duplicate publication cannot retire the already confirmed bank", %{
      journal: p,
      generation: gen
    } do
      alias Jarvis.Journal.Memory
      {grants, config, job} = issued_projection(p, gen)
      assert {:ok, :published} = Memory.settle(p, grants, job, :verified)
      assert {:ok, :published} = Memory.settle(p, grants, job, :verified)

      assert {:error, :stale_authority} =
               Memory.settle(p, grants, %{job | operation: Ecto.UUID.generate()}, :verified)

      assert {:ok, :idle} = Memory.prepare(p, "A", grants, config)
      assert {:ok, :withdrawn} = Memory.settle(p, grants, job, :conflict)
      assert {:ok, %{action: :retire}} = Memory.prepare(p, "A", grants, config)
    end

    @tag extra_purposes: ["project"]
    test "publication pauses under pressure and reconciles the same operation", %{
      journal: p,
      generation: gen
    } do
      alias Jarvis.Journal.Memory
      {grants, config, job} = issued_projection(p, gen)
      low = %{p | available_bytes: fn -> {:ok, 0} end}
      assert {:error, :capacity} = Memory.settle(low, grants, job, :verified)
      assert {:ok, %{metadata_bytes: used}} = Journal.Budget.status(p)
      capped = %{p | limits: %{p.limits | "metadata_bytes" => used}}
      assert {:error, :capacity} = Memory.settle(capped, grants, job, :verified)
      retry = %{job | previous: "issued"}
      assert {:ok, ^retry} = Memory.prepare(p, "A", grants, config)
      assert {:ok, :published} = Memory.settle(p, grants, job, :verified)
    end

    @tag extra_purposes: ["project"]
    test "a correction withdraws an issued memory job and fences stale selections", %{
      journal: p,
      generation: generation
    } do
      alias Jarvis.Journal.{Memory, Tasks}
      {grants, task, revision, cut} = projection_task(p, generation)
      test_pid = self()

      p = %{
        p
        | expiry_clock: fn _ ->
            send(test_pid, :sampled)
            {:ok, 0}
          end
      }

      assert {:ok, %{claims: [%{artifact: claim}]}} = Tasks.resume(p, "A", grants, task, cut, 20)
      assert_received :sampled
      refute_received :sampled

      assert {:ok, %{selection: selection}} =
               Memory.select(p, "A", grants, task, revision, claim, 26)

      assert_received :sampled
      refute_received :sampled
      assert {:ok, :replayed} = Memory.select(p, "A", grants, task, revision, claim, 27)
      config = %{fingerprint: "local"}

      assert {:ok, %{action: :retain, artifact: ^selection, operation: operation} = job} =
               Memory.prepare(p, "A", grants, config)

      assert {:ok, ^operation} = Ecto.UUID.cast(operation)
      assert job.content == ~s(The inferred task objective was recorded as "first")

      assert {:ok, %{"lifetime" => "finite_support"}} =
               Journal.SQL.snapshot(p.db, fn ->
                 %{bytes: body} = Journal.Evidence.verified_part(p.db, "A", selection, "body")
                 JSON.decode!(body)
               end)

      assert {:ok, %{revision: corrected}} =
               Tasks.correct_task(
                 p,
                 "A",
                 grants,
                 task,
                 revision,
                 %{field: "objective", value: "owner"},
                 30
               )

      assert {:error, :stale_revision} = Memory.select(p, "A", grants, task, revision, claim, 31)
      assert {:error, :stale_claim} = Memory.select(p, "A", grants, task, corrected, claim, 32)

      assert {:ok, %{claims: [%{artifact: declaration}]}} =
               Tasks.resume(p, "A", grants, task, 999, 32)

      assert {:error, :ineligible_knowledge} =
               Memory.select(p, "A", grants, task, corrected, declaration, 33)

      assert {:ok, :withdrawn} = Memory.settle(p, grants, job, :verified)

      assert {:ok, %{action: :retire, generation: bank} = retirement} =
               Memory.prepare(p, "A", grants, config)

      assert bank == job.generation
      low = %{p | available_bytes: fn -> {:ok, 0} end}
      assert {:ok, :retired} = Memory.settle(low, grants, retirement, :deleted)
      assert {:ok, :idle} = Memory.prepare(p, "A", grants, config)
    end

    @tag extra_purposes: ["answer", "interpret"]
    test "a corrected resource cannot nominate a task through its historical lineage", %{
      journal: p,
      generation: generation
    } do
      alias Jarvis.Journal.Tasks
      route = %{id: "local"}

      grants = %{
        p.stream => %{retain: true, owner_display: true, answer: true, interpret: %{route: route}}
      }

      items = [
        edit("r1", 1, "exporting"),
        edit("r2", 2, "unrelated"),
        edit("r3", 60, "next edit")
      ]

      assert {:ok, %{dispositions: [%{artifact: first}, %{artifact: second}, %{artifact: third}]}} =
               admit(p, generation, 1, nil, "three", items, 61)

      {task, initial, _} = interpret(p, first, nil, 20, "export")

      rev =
        Enum.reduce(~w(activity blocker), initial, fn field, revision ->
          assert {:ok, %{revision: next}} =
                   Tasks.correct_task(
                     p,
                     "A",
                     grants,
                     task,
                     revision,
                     %{field: field, value: "pending"},
                     26
                   )

          next
        end)

      passage = %{id: second, part: "text", extent: [0, 9]}
      link = %{field: "resource", value: "export notes", evidence: passage}
      assert {:ok, %{revision: linked}} = Tasks.correct_task(p, "A", grants, task, rev, link, 30)

      candidates = fn ->
        Journal.SQL.snapshot(p.db, fn ->
          [row] = Journal.SQL.query(p.db, "original_info", ["A", third])
          Tasks.candidates(p, "A", row, grants, route)
        end)
      end

      assert {:ok, [%{task: ^task, original: ^second, summary: summary}]} = candidates.()
      assert [%{"field" => "resource", "value" => "export notes"}, _, _] = summary

      assert {:ok, %{revision: corrected}} =
               Tasks.correct_task(
                 p,
                 "A",
                 grants,
                 task,
                 linked,
                 %{field: "resource", value: "wrong file"},
                 40
               )

      assert {:ok, [%{task: ^task, original: ^first}]} = candidates.()

      assert {:ok, _} =
               Tasks.correct_task(
                 p,
                 "A",
                 grants,
                 task,
                 corrected,
                 %{field: "objective", value: "unrelated work"},
                 50
               )

      assert {:ok, []} = candidates.()
    end

    @tag extra_purposes: ["answer", "project"]
    test "owner resource links bind an authorized excerpt at the exact revision", %{
      journal: p,
      generation: generation
    } do
      alias Jarvis.Journal.Tasks
      grants = %{p.stream => %{retain: true, owner_display: true, answer: true}}

      assert {:ok, %{dispositions: [%{artifact: first}, %{artifact: second}]}} =
               admit(
                 p,
                 generation,
                 1,
                 nil,
                 "two",
                 [edit("r1", 1, "exporting"), edit("r2", 2, "check queue private")],
                 10
               )

      {task, rev, cut} = interpret(p, first, nil, 20, "export")
      passage = %{id: second, part: "text", extent: [0, 11]}
      link = %{field: "resource", value: "export notes", evidence: passage}

      assert {:error, :denied} =
               Tasks.correct_task(
                 p,
                 "A",
                 put_in(grants[p.stream].answer, false),
                 task,
                 rev,
                 link,
                 30
               )

      for invalid <- [
            %{passage | id: rev},
            %{passage | extent: [0, 200]},
            %{passage | part: "unknown"},
            nil
          ] do
        assert {:error, _} =
                 Tasks.correct_task(p, "A", grants, task, rev, %{link | evidence: invalid}, 30)
      end

      assert {:ok, %{revision: next}} = Tasks.correct_task(p, "A", grants, task, rev, link, 30)
      assert {:error, :stale_revision} = Tasks.correct_task(p, "A", grants, task, rev, link, 31)

      assert {:ok, %{revision: ^rev, originals: [%{id: ^first}]}} =
               Tasks.resume(p, "A", grants, task, cut, 30)

      assert {:ok, %{revision: ^next, claims: [_, resource]} = linked} =
               Tasks.resume(p, "A", grants, task, 999, 30)

      assert linked.guidance == :review_resource
      assert hd(linked.claims).value["revision"] == rev
      assert resource.value["revision"] == next
      assert [%{id: ^second, bytes: "check queue", extent: [0, 11]}] = resource.excerpts
      refute inspect(linked) =~ "private"

      alias Jarvis.Journal.Memory
      assert {:error, :denied} = Memory.select(p, "A", grants, task, next, resource.artifact, 31)
      approved = put_in(grants, [p.stream, :project], true)
      enabled = Map.put(p, :memory_enabled, true)
      assert {:ok, %{tasks: [%{memory_choices: []}]}} = Query.current(p, "A", approved)
      assert {:ok, %{tasks: [%{memory_choices: []}]}} = Query.current(enabled, "A", grants)

      assert {:ok, %{tasks: [%{memory_choices: available}]}} =
               Query.current(enabled, "A", approved)

      assert resource.artifact in available
      assert {:ok, _} = Memory.select(p, "A", approved, task, next, resource.artifact, 32)
      route = %{fingerprint: "local"}
      assert {:ok, %{action: :retain} = job} = Memory.prepare(p, "A", approved, route)

      assert job.content ==
               ~s(The owner linked "export notes" to this task. The selected passage reads "check queue")

      assert {:ok, :published} = Memory.settle(p, approved, job, :verified)

      config =
        Map.merge(route, %{
          adapter: RecallFixture,
          documents: %{"one" => job.document, "two" => job.document}
        })

      assert {:ok,
              %{entries: [%{id: ^second, bytes: "check queue", discovery: :semantic_candidate}]}} =
               Memory.recall(p, "A", approved, config, "pending", fn -> true end)

      [seed, _] = linked.claims
      assert {:ok, _} = Memory.select(p, "A", approved, task, next, seed.artifact, 33)
      assert {:ok, other} = Memory.prepare(p, "A", approved, route)
      assert {:ok, :published} = Memory.settle(p, approved, other, :verified)
      options = %{semantic: [{other.generation, [other.document]}]}

      assert {:ok,
              %{
                entries: [
                  %{id: ^first, discovery: :semantic_candidate},
                  %{id: ^second, discovery: :owner_link, bytes: "check queue"}
                ]
              }} = Query.answer(p, "A", approved, "pending", options)

      assert {:ok, %{entries: []}} = Query.answer(p, "A", grants, "pending", options)
      incomplete = %{semantic: [{other.generation, [other.document, "missing"]}]}
      assert {:ok, %{entries: []}} = Query.answer(p, "A", approved, "pending", incomplete)
      both = %{semantic: options.semantic ++ [{job.generation, [job.document]}]}

      assert {:ok, %{entries: [_, %{id: ^second, discovery: :semantic_candidate}]}} =
               Query.answer(p, "A", approved, "pending", both)

      {restricted, _} = restrict_and_rearm(p, generation, second)

      assert {:ok, %{entries: [%{id: ^first}]}} =
               Query.answer(restricted, "A", approved, "pending", options)

      assert {:ok, %{revision: ^rev, originals: [%{id: ^first}]}} =
               Tasks.resume(restricted, "A", grants, task, 999, 40)
    end

    test "task history respects effective time, admission cut, authority and expiry", %{
      journal: p,
      generation: generation
    } do
      grants = %{p.stream => %{retain: true, owner_display: true}}

      assert {:ok, %{dispositions: [%{artifact: original}]}} =
               admit(
                 p,
                 generation,
                 1,
                 nil,
                 "one",
                 [edit("r1", 1, "timeout=3 private suffix")],
                 10
               )

      {task, rev, cut} = interpret(p, original, nil, 20, "first")
      assert {:error, :not_found} = Journal.Tasks.resume(p, "A", grants, task, cut, 19)
      assert {:ok, early} = Journal.Tasks.resume(p, "A", grants, task, cut, 20)

      assert [%{field: "objective", value: %{"value" => "first"}, excerpts: [excerpt]}] =
               early.claims

      assert %{
               id: ^original,
               occurred_us: 1,
               part: "text",
               extent: [0, 9],
               fidelity: "source_text",
               bytes: "timeout=3"
             } = excerpt

      refute inspect(early) =~ "private suffix"
      assert [%{value: %{"text" => "Why?"}}] = early.questions
      assert [%{id: ^original}] = early.originals

      {^task, ^rev, late_cut} = interpret(p, original, %{task: task, artifact: rev}, 15, "late")

      assert {:ok, %{claims: [%{value: %{"value" => "late"}}]}} =
               Journal.Tasks.resume(p, "A", grants, task, late_cut, 19)

      assert {:ok, ^early} = Journal.Tasks.resume(p, "A", grants, task, cut, 20)

      correction = %{field: "objective", value: "owner"}

      assert {:ok, %{revision: next}} =
               Journal.Tasks.correct_task(p, "A", grants, task, rev, correction, 30)

      assert {:error, :stale_revision} =
               Journal.Tasks.correct_task(p, "A", grants, task, rev, correction, 31)

      assert {:ok,
              %{revision: ^next, claims: [%{value: %{"basis" => "owner_declared"}, excerpts: []}]}} =
               Journal.Tasks.resume(p, "A", grants, task, 999, 30)

      assert {:ok, %{revision: ^rev}} = Journal.Tasks.resume(p, "A", grants, task, 999, 29)
      assert {:ok, ^early} = Journal.Tasks.resume(p, "A", grants, task, cut, 20)
      assert {:error, :denied} = Journal.Tasks.resume(p, "A", %{}, task, cut, 30)
      expired = %{p | expiry_clock: fn deadline -> {:ok, deadline + 1} end}
      assert {:error, :denied} = Journal.Tasks.resume(expired, "A", grants, task, cut, 30)
      {restricted, _} = restrict_and_rearm(p, generation, original)
      assert {:error, :not_found} = Journal.Tasks.resume(restricted, "A", grants, task, cut, 30)
    end

    test "a dated result cannot disclose later original support", %{journal: p, generation: gen} do
      grants = %{p.stream => %{retain: true, owner_display: true}}

      assert {:ok, %{dispositions: [%{artifact: original}]}} =
               admit(p, gen, 1, nil, "one", [edit("r1", 8, "timeout=3")], 10)

      {task, _, cut} = interpret(p, original, nil, 5, "premature")
      assert {:error, :unresolved_chronology} = Journal.Tasks.resume(p, "A", grants, task, cut, 6)

      assert {:error, :invalid_query} =
               Journal.Tasks.resume(p, "A", grants, task, cut, Integer.pow(2, 63))
    end

    test "undated interpretations remain unresolved outside dated facts", %{
      journal: p,
      generation: generation
    } do
      grants = %{p.stream => %{retain: true, owner_display: true}}

      assert {:ok, %{dispositions: [%{artifact: original}]}} =
               admit(p, generation, 1, nil, "one", [edit("r1", 1, "timeout=3")], 10)

      {task, _, cut} = interpret(p, original, nil, nil, "uncertain")
      assert {:error, :not_found} = Journal.Tasks.resume(p, "A", grants, task, cut, 10)

      assert [%{claims: [], undated: [%{field: "objective"}], status: "unresolved"}] =
               Journal.Tasks.list(p, "A", grants)
    end

    @tag extra_purposes: ["interpret"]
    test "a failed attempt can recover once without losing measurements or accepting a stale result",
         %{
           journal: p,
           generation: generation
         } do
      alias Jarvis.Journal.Interpretation

      route = Jarvis.TestInference.route(%{})

      grants = %{
        p.stream => %{
          retain: true,
          extract: true,
          owner_display: true,
          interpret: %{route: route}
        }
      }

      recorder = start_supervised!({Jarvis.Diagnostics, name: nil})
      :ok = Jarvis.Diagnostics.attach(recorder)
      assert {:ok, _} = admit(p, generation, 1, nil, "one", [edit("r1", 1, "unresolved")], 10)
      assert {:ok, %{collecting: 0}} = Context.discover(p, "A", grants, 2_000_010)
      assert {:ok, [unit]} = Interpretation.pending_units(p, "A")
      assert {:ok, first} = Interpretation.prepare(p, "A", grants, 2_000_011, unit)

      assert {:ok, :unavailable} =
               Interpretation.settle(
                 p,
                 grants,
                 first,
                 {:error, :interpretation_unavailable},
                 2_000_012
               )

      assert {:ok,
              %{measured: measured, interpreted_through: 0, units: %{"pending" => %{failed: 1}}}} =
               Query.current(p, "A", grants)

      assert {:ok, retry} = Interpretation.prepare(p, "A", grants, 2_000_013, unit)
      assert retry.work == first.work and retry.attempt != first.attempt
      assert {:ok, []} = Interpretation.pending_units(p, "A")
      assert {:ok, :ok} = Interpretation.provider_phase(p, retry, :issued)
      assert {:ok, :ok} = Interpretation.provider_phase(p, retry, :returned)

      unresolved =
        {:ok, %{"changes" => [], "links" => [], "alternatives" => [], "questions" => []}}

      assert {:error, :stale_authority} =
               Interpretation.settle(p, grants, first, unresolved, 2_000_014)

      assert {:ok, :accepted} = Interpretation.settle(p, grants, retry, unresolved, 2_000_015)

      assert {:error, :stale_authority} =
               Interpretation.settle(p, grants, retry, unresolved, 2_000_016)

      assert {:ok, %{measured: ^measured, interpreted_through: 1, tasks: [], units: units}} =
               Query.current(p, "A", grants)

      assert units == %{"processed" => %{groups: 1, observations: 1, failed: 0}}

      events = Jarvis.Diagnostics.snapshot()["events"]
      assert Enum.any?(events, &(&1["event"] == "journal_admission" and &1["fresh_count"] == 1))
      assert Enum.any?(events, &(&1["event"] == "discovery_progress" and &1["sealed"] == 1))

      assert [
               %{"status" => "unavailable"},
               %{"status" => "accepted", "task_revisions" => 0} = accepted
             ] = Enum.filter(events, &(&1["event"] == "interpretation_finished"))

      assert accepted["trace"] == retry.attempt
      refute JSON.encode!(events) =~ "unresolved"
    end

    test "idle discovery, immediate measurement, replay and withdrawal of display", %{
      baseline: baseline,
      journal: p,
      generation: generation
    } do
      grants = %{p.stream => %{retain: true, extract: true, owner_display: true}}

      assert {:ok, %{scanned: 0, wanted: 0, count: 0, collecting: 0}} =
               Context.discover(p, "A", grants, 9)

      item = edit("r1", 1, "timeout=3")
      assert {:ok, %RetainedReceipt{}} = admit(p, generation, 1, nil, "one", [item], 10)

      assert {:ok, %{scanned: 1, wanted: 1, count: 1, collecting: 0}} =
               Context.discover(p, "A", grants, 11)

      assert {:ok, %{measured_through: 1, measured: measured, interpreted: nil} = view} =
               Query.current(p, "A", grants)

      assert is_map(measured)
      assert [%{forecast: :unknown}] = view.retention
      sample = Map.put(p, :growth, %{elapsed_ms: 60_000, bytes: baseline})

      assert {:ok, %{retention: [%{bytes: size, forecast: %{bytes_per_hour: rate}}]}} =
               Query.current(sample, "A", grants)

      assert rate == 60 * size
      assert {:ok, %RetainedReceipt{}} = admit(p, generation, 1, nil, "one", [item], 12)
      assert {:ok, %{scanned: 1, count: 0}} = Context.discover(p, "A", grants, 13)
      assert {:ok, ^view} = Query.current(p, "A", grants)
      assert {:error, :denied} = Query.current(p, "A", %{})
    end

    test "lost ACK, writer handoff and identity conflicts roll back the entire page", %{
      journal: a,
      generation: gen
    } do
      # No Oban instance exists for this fixture. Evidence must commit and the
      # durable wanted frontier must advance before the best-effort wake.
      a = Map.put(a, :oban, {Jarvis.WorkQueue, self(), "fixture"})
      one = edit("r1", 1, "timeout=3")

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

      assert {:error, :identity_conflict} =
               admit(a, next, 2, "a", "b", [edit("r1", 1, "timeout=5")], 12)

      assert {:ok, %{dispositions: [%{artifact: ^id, status: :duplicate}]}} =
               admit(a, next, 2, "a", "b", [one], 13)

      two = edit("r2", 2, "timeout=5")
      three = edit("r3", 3, "timeout=3")

      assert {:error, :identity_conflict} =
               admit(a, next, 3, "b", "d", [two, edit("r1", 1, "conflicting")], 14)

      assert {:ok, [%{id: ^id}]} = Journal.history(a)

      assert {:error, :expired} =
               Journal.admit(
                 a,
                 next,
                 3,
                 "b",
                 "d",
                 [two, three],
                 15,
                 System.monotonic_time(:millisecond) - 1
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
      one = edit("r1", 1, "timeout=3")
      two = edit("r2", 2, "timeout=5")
      three = edit("r3", 3, "timeout=3")
      assert {:ok, %{dispositions: [%{artifact: id}]}} = admit(p, gen, 1, nil, "a", [one], 10)
      assert {:ok, _} = admit(p, gen, 2, "a", "b", [one], 11)

      assert {:ok, %{dispositions: [%{artifact: second}, %{artifact: third}]}} =
               admit(p, gen, 3, "b", "d", [two, three], 12)

      stop_supervised!(Database)
      reopened = open_database(file)
      assert {:error, :recovery_required} = Journal.boot(%{p | db: reopened, guard: "stale"})
      assert {:ok, b} = Journal.boot(%{p | db: reopened})
      assert {:error, :stale_authority} = Journal.handoff(b)
      assert {:error, :stale_authority} = Journal.history(b)
      assert {:ok, %{metadata: _}} = Journal.arm(b)
      assert {:ok, %{generation: latest}} = Journal.handoff(b)
      assert {:error, :stale_authority} = Journal.history(%{p | db: reopened})
      assert {:ok, rows} = Journal.history(b)
      assert Enum.map(rows, & &1.text) == ~w(timeout=3 timeout=5 timeout=3)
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
               admit(b, latest, 5, "d", "e", [edit("r4", 1, "other")], 20)

      assert {:ok, [_, _]} = Journal.history(b)

      assert {:ok, %{next_seq: 6, dispositions: [%{artifact: ^second}, %{artifact: ^third}]}} =
               admit(b, latest, 3, "b", "d", [two, three], 21)

      {b, latest} = restrict_and_rearm(b, latest, second)
      assert {:error, :replay_conflict} = admit(b, latest, 3, "b", "c", [two], 22)

      assert {:ok, %{status: :retired, dispositions: [], next_seq: 6, end_seq: 4}} =
               admit(b, latest, 3, "b", "d", [two, three], 22)

      assert {:ok, [%{id: ^third}]} = Journal.history(b)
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

      assert {:ok, [%{scope: "A", source: "editor", stream: "main", first: 1, last: 6}]} =
               Recovery.losses(snapshot.streams, current.streams)

      assert {:error, :restore_boundary} = Recovery.losses(current.streams, snapshot.streams)
      assert {:error, :restore_boundary} = Recovery.losses(current.streams, [])
      [row] = current.streams

      assert {:error, :restore_boundary} =
               Recovery.losses([List.replace_at(row, 5, "other")], current.streams)

      stop_supervised!(Database)
      staged = %{p | db: open_database(path)}
      assert {:ok, :restored} = Recovery.restore(staged, current, "fresh", 0)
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
      assert {:ok, _} = Journal.history(b)
      assert {:ok, blocker} = SQL.open(file)

      try do
        :ok = SQL.execute(blocker, "BEGIN IMMEDIATE")
        assert {:error, :busy} = Journal.disarm(b, %{b.stream => latest})
        :ok = SQL.execute(blocker, "ROLLBACK")
      after
        :ok = SQL.close(blocker)
      end

      assert {:ok, :ok} = Journal.disarm(b, %{b.stream => latest})
      assert {:error, :stale_authority} = Journal.history(b)
      assert {:ok, %{metadata: _}} = Journal.arm(b)
      assert {:ok, %{generation: after_stop, next_seq: 1}} = Journal.handoff(b)
      assert after_stop == latest + 2
    end
  end
end
