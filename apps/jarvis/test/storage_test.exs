defmodule Jarvis.StorageTest do
  use ExUnit.Case, async: true
  alias Jarvis.Core.Ledger
  alias Jarvis.Store.SQLite

  test "SQLite commits the full ledger, detects revision conflicts, and restores due reminders" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "jarvis-test-" <> Integer.to_string(System.unique_integer([:positive]))
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    path = Path.join(dir, "profile.sqlite3")
    assert {:ok, db} = SQLite.open(path)
    assert {:ok, data} = SQLite.load(db)
    data = Ledger.enroll(data, "nook")

    assert {:ok, data} =
             Ledger.record(
               data,
               "reminder.create",
               %{
                 "project_id" => "nook",
                 "label" => "review",
                 "due_at_ms" => 200,
                 "timezone" => "UTC"
               },
               "r1",
               100
             )

    next = Ledger.bump(data)
    assert {:ok, ^db} = SQLite.save(db, 0, next)
    assert {:error, :store_write_failed} = SQLite.save(db, 0, next)
    assert :ok = SQLite.close(db)
    assert {:ok, db} = SQLite.open(path)
    assert {:ok, ^next} = SQLite.load(db)
    fired = Ledger.fire_due(next, 201)
    assert fired["reminders"]["r1"]["status"] == "ready"
    assert fired["outbox"]["r1"]["label"] == "Jarvis reminder"
    assert :ok = SQLite.close(db)
  end

  test "runtime restart restores notes and marks in-flight operation uncertain without reopening sources" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "jarvis-runtime-" <> Integer.to_string(System.unique_integer([:positive]))
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    path = Path.join(dir, "profile.sqlite3")
    opts = [profile: "fixture", sources: ["desktop"], projects: ["nook"], store: {SQLite, path}]
    {:ok, server} = Jarvis.start_link(opts)
    assert {:ok, _} = Jarvis.connect_source(server, "desktop")

    assert {:ok, %{digest: digest}} =
             Jarvis.prepare(server, "note", "checkpoint.save", 1, %{
               "project_id" => "nook",
               "text" => "durable"
             })

    assert {:ok, _} = Jarvis.confirm(server, "note", digest)
    wait_verified(server, "note", 200)
    GenServer.stop(server)
    {:ok, db} = SQLite.open(path)
    {:ok, data} = SQLite.load(db)

    {:ok, pending} =
      Ledger.reserve(
        data,
        "lost",
        Jarvis.Contract.digest("lost"),
        "project.scan",
        "nook",
        System.system_time(:millisecond)
      )

    assert {:ok, ^db} = SQLite.save(db, data["revision"], Ledger.bump(pending))
    :ok = SQLite.close(db)
    {:ok, restarted} = Jarvis.start_link(opts)

    try do
      assert {:ok, %{"checkpoint" => %{"text" => "durable"}, "focus" => %{"state" => "unknown"}}} =
               Jarvis.recall(restarted, "nook")

      assert {:ok, %{job: %{"status" => "uncertain"}}} = Jarvis.job(restarted, "lost")
      refute Jarvis.snapshot(restarted).sources["desktop"].connected?
    after
      GenServer.stop(restarted)
    end
  end

  test "pending reminders are not starved by a full window of transport-only receipts" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "jarvis-outbox-" <> Integer.to_string(System.unique_integer([:positive]))
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    path = Path.join(dir, "profile.sqlite3")
    assert {:ok, db} = SQLite.open(path)
    assert {:ok, data} = SQLite.load(db)
    data = Ledger.enroll(data, "nook")

    data =
      Enum.reduce(1..101, data, fn n, acc ->
        id = "rem-" <> String.pad_leading(Integer.to_string(n), 3, "0")

        assert {:ok, acc} =
                 Ledger.record(
                   acc,
                   "reminder.create",
                   %{
                     "project_id" => "nook",
                     "label" => "private fixture",
                     "due_at_ms" => 200,
                     "timezone" => "UTC"
                   },
                   id,
                   100
                 )

        acc
      end)

    data = Ledger.fire_due(data, 201)

    data =
      Enum.reduce(1..100, data, fn n, acc ->
        id = "rem-" <> String.pad_leading(Integer.to_string(n), 3, "0")
        assert {:ok, acc} = Ledger.ack(acc, id, "delivered_to_host", 202)
        acc
      end)

    assert {:ok, ^db} = SQLite.save(db, 0, Ledger.bump(data))
    assert :ok = SQLite.close(db)
    opts = [projects: ["nook"], store: {SQLite, path}]
    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, [%{"id" => "rem-101", "delivery" => "pending"} | rest]} =
               Jarvis.outbox(server)

      assert length(rest) == 99
      assert Enum.all?(rest, &(&1["delivery"] == "delivered_to_host"))
      assert :ok = Jarvis.acknowledge_notification(server, "rem-101", "displayed")
    after
      GenServer.stop(server)
    end

    {:ok, restarted} = Jarvis.start_link(opts)

    try do
      assert {:ok, events} = Jarvis.outbox(restarted)
      assert length(events) == 100
      refute Enum.any?(events, &(&1["id"] == "rem-101"))
    after
      GenServer.stop(restarted)
    end
  end

  test "recovery closes a durable incomplete focus marker at its recorded boundary" do
    data = Ledger.enroll(Ledger.new(), "nook")

    marker = %{
      "id" => "episode1",
      "source_id" => "desktop",
      "project_id" => "nook",
      "started_at_ms" => 100,
      "ended_at_ms" => 500,
      "duration_ms" => 400,
      "reason" => "incomplete"
    }

    data = put_in(data, ["open_focus", "desktop"], marker)
    assert Ledger.valid?(data)
    recovered = Ledger.recover(data, 50_000)
    assert recovered["open_focus"] == %{}
    assert [^marker] = recovered["episodes"]
  end

  defmodule ClosingStore do
    @behaviour Jarvis.Store
    alias Jarvis.Store.SQLite

    @impl true
    def open({path, owner}) do
      with {:ok, db} <- SQLite.open(path), do: {:ok, {db, owner}}
    end

    @impl true
    def load({db, _owner}), do: SQLite.load(db)

    @impl true
    def save({db, owner}, expected, data) do
      with {:ok, next} <- SQLite.save(db, expected, data), do: {:ok, {next, owner}}
    end

    @impl true
    def close({db, owner}) do
      result = SQLite.close(db)
      send(owner, {:store_closed, self(), result})
      result
    end
  end

  test "supervisor shutdown closes the actual SQLite store before returning" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "jarvis-close-" <> Integer.to_string(System.unique_integer([:positive]))
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    path = Path.join(dir, "profile.sqlite3")
    opts = [projects: ["nook"], store: {ClosingStore, {path, self()}}]

    server = start_supervised!({Jarvis, opts})

    assert {:ok, %{digest: digest}} =
             Jarvis.prepare(server, "note", "checkpoint.save", 1, %{
               "project_id" => "nook",
               "text" => "durable before shutdown"
             })

    assert {:ok, _} = Jarvis.confirm(server, "note", digest)
    wait_verified(server, "note", 200)
    stop_supervised!(Jarvis)
    assert_receive {:store_closed, ^server, :ok}, 1000

    restarted = start_supervised!({Jarvis, opts})

    assert {:ok, %{"checkpoint" => %{"text" => "durable before shutdown"}}} =
             Jarvis.recall(restarted, "nook")

    stop_supervised!(Jarvis)
    assert_receive {:store_closed, ^restarted, :ok}, 1000
    assert {:ok, _} = File.rm_rf(dir)
    refute File.exists?(dir)
  end

  defmodule FailingStore do
    @behaviour Jarvis.Store
    @impl true
    def open(agent), do: {:ok, agent}
    @impl true
    def load(agent), do: {:ok, Agent.get(agent, & &1.data)}
    @impl true
    def save(agent, revision, data) do
      Agent.get_and_update(agent, fn state ->
        if state.fail or state.data["revision"] != revision do
          {{:error, :write_failed}, state}
        else
          {{:ok, agent}, %{state | data: data}}
        end
      end)
    end

    @impl true
    def close(_), do: :ok
  end

  test "storage failure revokes dispatch and leaves the last committed ledger intact" do
    agent = start_supervised!({Agent, fn -> %{data: Ledger.new(), fail: false} end})
    server = start_supervised!({Jarvis, projects: ["nook"], store: {FailingStore, agent}})

    assert {:ok, %{digest: digest}} =
             Jarvis.prepare(server, "note", "checkpoint.save", 1, %{
               "project_id" => "nook",
               "text" => "not committed"
             })

    assert {:ok, %{"disposition" => "replace", "token" => token}} =
             Jarvis.host_frame(server, "nook")

    assert {:ok, display} = Jarvis.Host.Presentation.open(server, "nook", 10_000)
    assert {:ok, :replace, display} = Jarvis.Host.Presentation.poll(display)

    Agent.update(agent, &%{&1 | fail: true})
    assert {:error, :store_write_failed} = Jarvis.confirm(server, "note", digest)
    assert Jarvis.snapshot(server).mode == :paused
    refute Jarvis.snapshot(server).storage_ok?

    assert {:ok,
            %{
              "disposition" => "clear",
              "reason" => "store_unavailable",
              "view" => nil,
              "token" => nil
            }} =
             Jarvis.host_frame(server, "nook", token)

    assert {:clear, "store_unavailable", display} = Jarvis.Host.Presentation.poll(display)
    assert display.view == nil and display.token == nil

    assert {:error, :store_unavailable} = Jarvis.resume(server)
    assert {:ok, []} = Jarvis.list(server, "checkpoints", "nook")
  end

  defp wait_verified(_, _, 0), do: flunk("job did not settle")

  defp wait_verified(server, id, remaining) do
    case Jarvis.job(server, id) do
      {:ok, %{job: %{"status" => "verified"}}} ->
        :ok

      _ ->
        Process.sleep(10)
        wait_verified(server, id, remaining - 1)
    end
  end
end
