defmodule Jarvis.HistoryScheduleTest do
  use ExUnit.Case, async: true

  alias Jarvis.Cognition.Route
  alias Jarvis.Core.Ledger
  alias Jarvis.Core.WorldModel.{History, HistorySchedule, Knowledge}
  alias Jarvis.Store.SQLite

  @now 1_700_000_000_000
  @period 60_000
  @settings %{"interval_ms" => @period, "lookback_ms" => 600_000}
  @response %{
    "summary" => %{"text" => "Two retained records were reported.", "evidence_refs" => "e1,e2"},
    "hypotheses" => [],
    "questions" => []
  }

  defp route(id \\ "mock") do
    %Route{
      id: id,
      mode: :test,
      destination: "in-process fixture",
      account: "fixture",
      qualified?: true,
      structured?: true,
      client:
        Inference.Client.new!(
          adapter: Inference.Adapters.Mock,
          model: "fixture",
          adapter_opts: [response_object: @response]
        )
    }
  end

  defp fixture do
    dir = Path.join(System.tmp_dir!(), "jarvis-wm09-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    clock = start_supervised!({Agent, fn -> @now end})
    read = fn -> Agent.get(clock, & &1) end

    {clock,
     [
       projects: ["work", "other"],
       clock: read,
       wall_clock: read,
       store: {SQLite, Path.join(dir, "profile.db")},
       routes: [route(), route("alternate")],
       test_mode: true
     ]}
  end

  defp advance(clock, delta), do: Agent.update(clock, &(&1 + delta))

  defp seed(server, clock) do
    assert {:ok, _} = Jarvis.enroll_resource(server, "work", "doc", "document", "Note", 1)
    advance(clock, 1_000)
    assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 2)
    advance(clock, 1_000)
    assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 3)
  end

  defp accepted(server, id, attempts \\ 300)
  defp accepted(_, _, 0), do: flunk("scheduled synthesis did not settle")

  defp accepted(server, id, attempts) do
    case Jarvis.history_summary(server, "work", id) do
      {:ok, %{"status" => "running"}} ->
        Process.sleep(10)
        accepted(server, id, attempts - 1)

      {:ok, %{"status" => "accepted"} = row} ->
        row

      error ->
        flunk("unexpected scheduled summary: #{inspect(error)}")
    end
  end

  test "periodic synthesis is opt-in and consumes new evidence once across restart" do
    {clock, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    first_id =
      try do
        seed(server, clock)
        assert {:ok, nil} = Jarvis.history_schedule(server, "work")

        assert {:error, :background_disabled} =
                 Jarvis.configure_history_schedule(server, "work", 0, @settings)

        assert :ok = Jarvis.configure_background(server, "mock")

        assert {:ok, %{"revision" => 1, "next_due_at_ms" => due}} =
                 Jarvis.configure_history_schedule(server, "work", 0, @settings)

        assert due == @now + 2_000 + @period

        assert {:error, :stale_history_schedule_revision} =
                 Jarvis.configure_history_schedule(server, "work", 0, @settings)

        advance(clock, @period - 1)
        assert :ok = Jarvis.tick(server)
        assert {:ok, []} = Jarvis.history_summaries(server, "work")

        advance(clock, 1)
        assert :ok = Jarvis.tick(server)

        assert {:ok, %{"last_outcome" => "admitted", "last_summary_id" => id}} =
                 Jarvis.history_schedule(server, "work")

        record = accepted(server, id)
        assert record["context"]["window"]["until_ms"] == due
        assert {:ok, []} = Jarvis.history_summaries(server, "other")
        assert {:ok, nil} = Jarvis.history_schedule(server, "other")

        advance(clock, @period)
        assert :ok = Jarvis.tick(server)

        assert {:ok, %{"last_outcome" => "no_new_evidence", "last_summary_id" => ^id}} =
                 Jarvis.history_schedule(server, "work")

        assert {:ok, [^record]} = Jarvis.history_summaries(server, "work")
        id
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, %{"status" => "route_unselected", "last_summary_id" => ^first_id}} =
               Jarvis.history_schedule(server, "work")

      advance(clock, 10 * @period)
      assert :ok = Jarvis.tick(server)
      assert {:ok, [_]} = Jarvis.history_summaries(server, "work")
      assert :ok = Jarvis.configure_background(server, "alternate")
      assert {:ok, %{"status" => "route_unselected"}} = Jarvis.history_schedule(server, "work")
      assert :ok = Jarvis.configure_background(server, "mock")

      assert {:ok, %{"last_outcome" => "insufficient_evidence", "next_due_at_ms" => next}} =
               Jarvis.history_schedule(server, "work")

      assert next == Agent.get(clock, & &1) + @period
      assert {:ok, [_]} = Jarvis.history_summaries(server, "work")

      assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 4)
      advance(clock, 1_000)
      assert {:ok, _} = Jarvis.observe_resource(server, "work", "doc", 5)
      advance(clock, @period - 1_000)
      assert :ok = Jarvis.tick(server)

      assert {:ok, %{"last_outcome" => "admitted", "last_summary_id" => second_id}} =
               Jarvis.history_schedule(server, "work")

      refute second_id == first_id
      assert %{"status" => "accepted"} = accepted(server, second_id)
      assert {:ok, [_, _]} = Jarvis.history_summaries(server, "work")
    after
      GenServer.stop(server)
    end
  end

  test "pause, route revision and explicit disable gate periodic work; clear removes the schedule" do
    {clock, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    try do
      seed(server, clock)
      assert :ok = Jarvis.configure_background(server, "mock")

      assert {:error, :invalid_history_schedule} =
               Jarvis.configure_history_schedule(server, "work", 0, %{
                 "interval_ms" => 1,
                 "lookback_ms" => 600_000
               })

      assert {:ok, %{"revision" => 1} = configured} =
               Jarvis.configure_history_schedule(server, "work", 0, @settings)

      assert {:ok, ^configured} = Jarvis.configure_history_schedule(server, "work", 1, @settings)
      assert :ok = Jarvis.pause(server)
      advance(clock, 2 * @period)
      assert :ok = Jarvis.tick(server)

      assert {:ok, %{"status" => "paused", "last_summary_id" => nil}} =
               Jarvis.history_schedule(server, "work")

      assert {:error, :paused} = Jarvis.configure_history_schedule(server, "work", 1, @settings)

      assert {:ok, %{"revision" => 2, "enabled" => false}} =
               Jarvis.configure_history_schedule(server, "work", 1, nil)

      assert :ok = Jarvis.resume(server)
      assert :ok = Jarvis.tick(server)
      assert {:ok, []} = Jarvis.history_summaries(server, "work")
      assert :ok = Jarvis.configure_background(server, "alternate")

      assert {:ok, %{"revision" => 3, "route_id" => "alternate"}} =
               Jarvis.configure_history_schedule(server, "work", 2, @settings)

      assert :ok = Jarvis.configure_background(server, nil)
      advance(clock, @period)
      assert :ok = Jarvis.tick(server)
      assert {:ok, %{"status" => "route_unselected"}} = Jarvis.history_schedule(server, "work")
      assert :ok = Jarvis.configure_background(server, "mock")
      assert {:ok, []} = Jarvis.history_summaries(server, "work")
      assert :ok = Jarvis.pause(server)
      assert :ok = Jarvis.clear_history(server, "work")
      assert {:ok, nil} = Jarvis.history_schedule(server, "work")
      assert Jarvis.world_status(server)["history_schedules"] == %{}
      assert :ok = Jarvis.forget_project(server, "work")
      assert {:error, :unknown_project} = Jarvis.history_schedule(server, "work")
    after
      GenServer.stop(server)
    end
  end

  test "atomic cursor and interrupted admission survive recovery; unchanged manual synthesis is not retried" do
    assert Ledger.valid?(Map.delete(Ledger.new(), "history_schedules"))
    ledger = Ledger.new() |> Ledger.enroll("work")
    route = route()
    {:ok, ledger, row} = HistorySchedule.configure(ledger, "work", 0, @settings, route, @now)

    facts = %{
      "branch" => "main",
      "staged" => 0,
      "modified" => 0,
      "untracked" => 0,
      "conflicted" => 0
    }

    {:ok, ledger} = Ledger.scan(ledger, "work", facts, @now + 1)
    {:ok, ledger} = Ledger.scan(ledger, "work", Map.put(facts, "modified", 1), @now + 2)
    due = @now + @period
    assert {:admit, context} = HistorySchedule.evaluate(ledger, row, due)
    assert {:ok, ledger} = Knowledge.start(ledger, context, route, due)
    assert {:skip, skipped} = HistorySchedule.evaluate(ledger, row, due)
    assert skipped["history_schedules"]["work"]["last_outcome"] == "already_attempted"
    ledger = HistorySchedule.advance(ledger, row, due, "admitted", context["id"])
    assert Ledger.valid?(JSON.decode!(JSON.encode!(ledger)))
    recovered = Ledger.recover(ledger, due + 1)
    assert recovered["world_knowledge"][context["id"]]["status"] == "interrupted"
    row = recovered["history_schedules"]["work"]
    assert row["evaluated_until_ms"] == due
    assert {:skip, next} = HistorySchedule.evaluate(recovered, row, due + @period)
    assert next["history_schedules"]["work"]["last_outcome"] == "no_new_evidence"
    assert map_size(next["world_knowledge"]) == 1
    assert {:ok, later_context} = History.summary_context(next, "work", @now, due + @period)
    refute later_context["id"] == context["id"]
    cleared = next |> Knowledge.forget("work") |> HistorySchedule.prune()
    assert cleared["history_schedules"]["work"]["last_summary_id"] == nil
  end
end
