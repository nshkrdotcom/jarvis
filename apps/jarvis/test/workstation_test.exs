defmodule Jarvis.WorkstationTest do
  use ExUnit.Case, async: true
  alias Jarvis.Contracts.EvidenceIdentity
  alias Jarvis.Core.{SourceItem, Workstation}
  alias Jarvis.Journal.Database

  @scope "standalone"
  @actor String.duplicate("a", 64)
  @boot String.duplicate("b", 32)
  @file_source "file-source"
  @process "process-source"

  defp descriptor(source, rep) do
    %{
      stream: {@scope, source, "main"},
      adapter: "workstation",
      locator: source,
      representation: rep,
      policy_rev: 1,
      scope_epoch: 1,
      rules:
        JSON.encode!(
          for purpose <- ~w(capture retain owner_display extract),
              do: %{"purpose" => purpose, "locator" => source, "representation" => rep}
        )
    }
  end

  defp file_descriptor, do: descriptor(@file_source, "filesystem.events")
  defp process_descriptor, do: descriptor(@process, "process.events")

  defp item(d, values, pos) do
    fields =
      Map.merge(
        %{
          "binding" => d.locator,
          "environment" => "local",
          "session" => "fixture-session",
          "resource" => Workstation.digest("resource-1"),
          "mechanism" => "local-observer",
          "coverage" => "partial"
        },
        values
      )

    process? = d.representation == "process.events"
    native = Workstation.digest("fixture-#{pos}")

    fields =
      if process?,
        do:
          Map.merge(fields, %{
            "native_event" => native,
            "resource" => fields["execution"] || native
          }),
        else: fields

    file_id = String.slice(native, 0, 32)

    %EvidenceIdentity{
      kind: d.representation,
      schema: 2,
      representation: d.representation,
      resource: Workstation.resource_id(d.locator, fields),
      upstream_key: if(process?, do: native, else: file_id),
      upstream_rev: "1",
      occurred_us: pos,
      time_basis: "source_utc",
      uncertainty_us: nil,
      origins:
        if(process?,
          do: [
            [
              "fixture-session",
              0,
              0,
              {:bytes, Base.decode16!(native, case: :lower)},
              pos,
              pos + 1
            ]
          ],
          else: [
            [
              "fixture-session",
              0,
              0,
              {:bytes, :crypto.hash(:sha256, Base.decode16!(file_id, case: :lower))},
              pos,
              pos + 1
            ]
          ]
        ),
      fields: fields,
      parts: []
    }
  end

  defp file_event do
    item(
      file_descriptor(),
      %{"operation" => "rename", "path" => "new.txt", "previous_path" => "old.txt"},
      1
    )
  end

  defp process_event do
    item(
      process_descriptor(),
      %{
        "operation" => "terminate",
        "platform" => "linux",
        "execution" => Workstation.digest("execution"),
        "cwd" => Workstation.digest("project"),
        "pid" => 2345,
        "image" => Workstation.digest("git"),
        "executable" => "git",
        "exit_code" => 37
      },
      2
    )
  end

  defp specification(d) do
    %{
      scope: @scope,
      locator: d.locator,
      representation: d.representation,
      wire: 65_536,
      decoded: 131_072,
      items: 32
    }
  end

  defp principal do
    start_supervised!(Supervisor.child_spec({Agent, fn -> nil end}, id: make_ref()))
  end

  defp start_gate(p, session, manager, controller) do
    cap = :crypto.strong_rand_bytes(32)

    grants =
      Map.new([file_descriptor(), process_descriptor()], fn d ->
        {d.stream,
         %{
           capture: specification(d),
           retain: true,
           owner_display: true,
           extract: d.representation == "filesystem.events"
         }}
      end)

    gate =
      start_supervised!({Jarvis, %{owner: self(), capability: cap, grants: grants, journal: p}})

    assert :ok = Jarvis.register_host(gate, cap, session, manager, controller)
    assert {:error, :denied} = Jarvis.register_host(gate, cap, session, manager, controller)
    gate
  end

  defp control(gate, controller, frame),
    do: Jarvis.TestController.control(controller, gate, frame)

  defp arm(gate, controller, epoch) do
    assert :confirm_arm = control(gate, controller, {:arming, @boot, epoch})
    assert :ok = control(gate, controller, {:confirmed, @boot, epoch})
  end

  defp offer(gate, manager, {scope, source, stream}, reader) do
    Agent.get(manager, fn _ -> Jarvis.delegate_source(gate, reader, scope, source, stream) end)
  end

  defp open(gate, manager, d) do
    assert {:ok, token} = offer(gate, manager, d.stream, self())
    assert {:error, :denied} = Jarvis.open_source(gate, make_ref())
    assert {:ok, lease, cursor} = Jarvis.open_source(gate, token)
    assert {:error, :denied} = Jarvis.open_source(gate, token)
    {lease, cursor}
  end

  defp ticket(gate, lease, d) do
    assert {:ok, ticket} = Jarvis.reserve_page(gate, lease, specification(d))
    assert :ok = Jarvis.begin_read(gate, ticket)
    ticket
  end

  defp deliver(gate, lease, d, seq, previous, following, evidence) do
    ticket = ticket(gate, lease, d)
    result = Jarvis.admit(gate, ticket, seq, previous, following, [evidence])
    assert :ok = Jarvis.release_page(gate, ticket)
    result
  end

  defp wait_until_clear(gate, field) do
    Jarvis.TestEvents.after_event(gate, [:jarvis, :profile_gate, :drain], fn ->
      if Map.fetch!(Jarvis.gate_health(gate), field), do: :wait, else: {:done, :ok}
    end)
  end

  defp request, do: %{from_us: 0, until_us: 100, actor: @actor, cursor: nil}

  defp records(gate, session) do
    assert {:ok, %{records: records, next: nil}} =
             Agent.get(session, fn _ -> Jarvis.corpus(gate, @scope, request()) end)

    records
  end

  defp database(path),
    do: start_supervised!(%{id: Database, type: :supervisor, start: {Database, :open, [path]}})

  @tag :tmp_dir
  test "standalone public admission, exact replay, fencing, authorized export and restart without a model",
       %{tmp_dir: dir} do
    file = file_descriptor()
    process = process_descriptor()

    p =
      Map.merge(file, %{
        profile: "p",
        store: "s",
        guard: "g",
        revision: 1,
        digest: :crypto.strong_rand_bytes(32),
        secret: :crypto.strong_rand_bytes(32),
        limits: Jarvis.Contracts.ProfileLimits.defaults(),
        available_bytes: fn -> {:ok, 4_294_967_296} end,
        db: nil,
        additional_streams: [process]
      })

    path = Path.join(dir, "journal.db")
    assert :ok = Database.create(path, p)
    on_exit(fn -> assert :ok = Database.seal(path) end)
    session = principal()
    manager = principal()
    controller = start_supervised!({Jarvis.TestController, self()})
    db = database(path)
    gate = start_gate(%{p | db: db}, session, manager, controller)
    assert {:error, :denied} = offer(gate, manager, file.stream, self())
    arm(gate, controller, 1)
    assert {:error, :denied} = Jarvis.delegate_source(gate, self(), @scope, @file_source, "main")
    assert {:error, :denied} = offer(gate, manager, {@scope, "unregistered", "main"}, self())
    assert {:error, :denied} = Jarvis.corpus(gate, @scope, request())

    {lease, %{next_seq: 1, checkpoint: nil}} = open(gate, manager, file)

    assert {:ok, %{dispositions: [%{artifact: file_id}], next_seq: 2}} =
             deliver(gate, lease, file, 1, nil, "file-1", file_event())

    stale_ticket = ticket(gate, lease, file)
    {fresh, %{next_seq: 2, checkpoint: "file-1"}} = open(gate, manager, file)
    assert fresh != lease
    assert %{usage: %{pages: 1}} = Jarvis.gate_health(gate)

    assert {:error, :denied} =
             Jarvis.admit(gate, stale_ticket, 2, "file-1", "file-2", [file_event()])

    assert :ok = Jarvis.release_page(gate, stale_ticket)
    assert %{usage: %{pages: 0}} = Jarvis.gate_health(gate)

    assert {:ok, %{dispositions: [%{artifact: ^file_id, status: :duplicate}], next_seq: 3}} =
             deliver(gate, fresh, file, 2, "file-1", "file-2", file_event())

    assert {:ok, %{dispositions: [%{artifact: nil, status: :checkpoint}], next_seq: 4}} =
             deliver(gate, fresh, file, 3, "file-2", "file-3", %EvidenceIdentity.Checkpoint{})

    {proc_lease, %{next_seq: 1}} = open(gate, manager, process)
    event = process_event()

    assert {:ok, %{dispositions: [%{artifact: process_id}], next_seq: 2}} =
             deliver(gate, proc_lease, process, 1, nil, "proc-1", event)

    assert {:ok, %{dispositions: [%{artifact: ^process_id}], next_seq: 2}} =
             deliver(gate, proc_lease, process, 1, nil, "proc-1", event)

    assert {:ok, %{dispositions: [%{artifact: ^process_id, status: :duplicate}], next_seq: 3}} =
             deliver(gate, proc_lease, process, 2, "proc-1", "proc-2", event)

    # No configured interpretation: neither source schedules a background job.
    # The measured view reads the extract-authorized file, not the newer process
    # that has retention/display but no extraction grant.
    assert {:ok, %{measured: %{"original" => ^file_id}, interpreted: nil}} =
             Agent.get(session, fn _ -> Jarvis.current_work(gate, @scope) end)

    assert {:ok, {[], [[0]], [[0]]}} =
             Jarvis.Journal.SQL.snapshot(db, fn ->
               {Jarvis.Journal.SQL.query(db, "extract_cursor", [@scope]),
                Jarvis.Journal.Repo.query!(
                  "SELECT count(*) FROM artifact WHERE origin <> 'observed'"
                ).rows, Jarvis.Journal.Repo.query!("SELECT count(*) FROM oban_jobs").rows}
             end)

    ids = Enum.sort([file_id, process_id])
    assert Enum.sort(Enum.map(records(gate, session), & &1.id)) == ids

    assert {:ok, %{records: async_records}} =
             Agent.get(session, fn _ ->
               req = Jarvis.request_owner(gate, {:corpus, @scope, request()}, @actor, make_ref())
               {:reply, result} = :gen_server.receive_response(req, 5_000)
               result
             end)

    assert Enum.sort(Enum.map(async_records, & &1.id)) == ids

    input = principal()
    assert {:ok, held} = Jarvis.reserve_page(gate, fresh, specification(file), input)
    assert {:error, :stale_ticket} = Jarvis.begin_read(gate, held)
    assert :ok = Agent.get(input, fn _ -> Jarvis.begin_read(gate, held) end)
    assert {:error, :persistence_pending} = control(gate, controller, :stop)
    assert_receive {:jarvis_authority_closed, ^gate}, 2_000
    wait_until_clear(gate, :persistence_pending)
    assert %{phase: :closed, storage_busy: true, usage: %{pages: 1}} = Jarvis.gate_health(gate)
    assert {:error, :denied} = Jarvis.maintenance_enter(gate)
    assert :ok = Jarvis.release_page(gate, held)
    assert %{storage_busy: true, usage: %{pages: 1}} = Jarvis.gate_health(gate)
    assert {:error, :denied} = Jarvis.maintenance_enter(gate)
    assert :ok = Agent.get(input, fn _ -> Jarvis.release_page(gate, held) end)
    assert_receive {:jarvis_authority_drained, ^gate}, 2_000
    wait_until_clear(gate, :storage_busy)
    assert :ok = Jarvis.maintenance_enter(gate)
    assert :ok = Jarvis.maintenance_leave(gate)
    assert {:error, :denied} = Jarvis.reserve_page(gate, fresh, specification(file))

    assert {:error, :denied} =
             Agent.get(session, fn _ -> Jarvis.corpus(gate, @scope, request()) end)

    stop_supervised!(Jarvis)
    stop_supervised!(Database)
    assert :ok = Database.seal(path)
    gate = start_gate(%{p | db: database(path)}, session, manager, controller)
    arm(gate, controller, 2)
    assert Enum.sort(Enum.map(records(gate, session), & &1.id)) == ids
    assert {_, %{next_seq: 3, checkpoint: "proc-2"}} = open(gate, manager, process)
    assert {_, %{next_seq: 4, checkpoint: "file-3"}} = open(gate, manager, file)
  end

  test "portable semantics reject unscoped paths, raw fields, invalid exit and forged identities" do
    file = file_event()
    assert SourceItem.valid?(file, file_descriptor())
    refute SourceItem.valid?(put_in(file.fields["path"], "../private"), file_descriptor())
    refute SourceItem.valid?(put_in(file.fields["keycode"], 65), file_descriptor())
    refute SourceItem.valid?(%{file | resource: "other"}, file_descriptor())
    refute SourceItem.valid?(%{file | parts: [%{bytes: "unexpected content"}]}, file_descriptor())
    refute SourceItem.representation?("browser.navigation")

    proc = process_event()
    assert SourceItem.valid?(proc, process_descriptor())
    refute SourceItem.valid?(put_in(proc.fields["arguments"], "private"), process_descriptor())
    refute SourceItem.valid?(put_in(proc.fields["signal"], "SIGTERM"), process_descriptor())
    refute SourceItem.valid?(put_in(proc.fields["exit_code"], 256), process_descriptor())
    refute SourceItem.valid?(%{proc | upstream_key: "forged"}, process_descriptor())

    refute SourceItem.valid?(
             %{proc | origins: [["fixture-session", 2, 2, nil, 2, 3]]},
             process_descriptor()
           )
  end
end
