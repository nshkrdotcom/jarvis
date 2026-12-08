defmodule Jarvis.LongitudinalTest do
  use ExUnit.Case, async: true

  alias Jarvis.Core.Ledger
  alias Jarvis.Core.WorldModel.{Assistance, Query}
  alias Jarvis.Host.Stream
  alias Jarvis.Store.SQLite

  @now 1_700_000_000_000

  defmodule Scanner do
    @behaviour Jarvis.Host.Executor

    @impl true
    def scan("work", id, owner) do
      send(owner, {:scan, id})

      {:ok,
       %{"branch" => "main", "staged" => 0, "modified" => 0, "untracked" => 0, "conflicted" => 0}}
    end
  end

  defp fixture do
    dir = Path.join(System.tmp_dir!(), "jarvis-wm07-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    clock = start_supervised!({Agent, fn -> @now end})
    read = fn -> Agent.get(clock, & &1) end

    {clock,
     [
       projects: ["work", "other"],
       sources: ["desktop", "laptop"],
       clock: read,
       wall_clock: read,
       store: {SQLite, Path.join(dir, "profile.db")},
       executor: {Scanner, self()},
       allow_scan_without_approval: false
     ]}
  end

  defp advance(clock, ms), do: Agent.update(clock, &(&1 + ms))

  defp settled(server, id, attempts \\ 200)
  defp settled(_, _, 0), do: flunk("reviewed scan did not settle")

  defp settled(server, id, attempts) do
    case Jarvis.job(server, id) do
      {:ok, %{job: %{"status" => status}} = result} when status not in ~w(pending running) ->
        result

      _ ->
        Process.sleep(10)
        settled(server, id, attempts - 1)
    end
  end

  test "activity coverage clips and unions retained intervals, not overlapping source time" do
    {clock, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    coverage =
      try do
        assert {:ok, _} = Jarvis.create_task(server, "work", "task", "Review evidence")
        assert {:ok, _} = Jarvis.select_task(server, "work", "task")
        assert {:ok, a} = Stream.open(server, "desktop", "work")
        assert {:ok, b} = Stream.open(server, "laptop", "work")
        assert {:ok, a} = Stream.sample(a, :active)
        advance(clock, 1_000)
        assert {:ok, b} = Stream.sample(b, :active)
        advance(clock, 1_000)
        assert {:ok, a} = Stream.sample(a, :idle)
        advance(clock, 1_000)
        assert {:ok, _} = Stream.sample(b, :idle)

        assert {:ok, clipped} = Jarvis.activity_coverage(server, "work", @now + 500, @now + 2_500)
        assert clipped["retained_intersections"] == 2
        assert clipped["coverage"]["summed_source_ms"] == 3_000
        assert clipped["coverage"]["union_ms"] == 2_000
        assert [%{"id" => "task", "union_ms" => 2_000}] = clipped["by_task"]
        assert Enum.map(clipped["by_source"], & &1["union_ms"]) == [1_500, 1_500]
        assert {:ok, [_, _]} = Query.resolve(clipped, clipped["coverage"]["evidence_ids"])

        # A disconnect is retained as evidence but does not enter complete-boundary coverage.
        advance(clock, 500)
        assert {:ok, a} = Stream.sample(a, :active)
        advance(clock, 1_000)
        assert {:ok, a} = Stream.sample(a, :active)
        assert :ok = Stream.close(a)

        assert {:ok, full} = Jarvis.activity_coverage(server, "work", @now, @now + 5_000)
        assert full["retained_intersections"] == 3
        assert full["excluded_boundary_count"] == 1
        assert full["coverage"]["summed_source_ms"] == 4_000
        assert full["coverage"]["union_ms"] == 3_000

        assert {:ok, %{"coverage" => %{"union_ms" => 0}, "evidence" => []}} =
                 Jarvis.activity_coverage(server, "other", @now, @now + 5_000)

        assert {:error, :invalid_history_range} =
                 Jarvis.activity_coverage(server, "work", @now, @now)

        assert {:error, :unknown_project} =
                 Jarvis.activity_coverage(server, "unknown", @now, @now + 1)

        full
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, ^coverage} = Jarvis.activity_coverage(server, "work", @now, @now + 5_000)
      assert :ok = Jarvis.pause(server)
      assert :ok = Jarvis.clear_history(server, "work")

      assert {:ok, %{"evidence" => [], "coverage" => %{"union_ms" => 0}}} =
               Jarvis.activity_coverage(server, "work", @now, @now + 5_000)
    after
      GenServer.stop(server)
    end
  end

  test "managed scan approval uses durable read identities without automatic execution" do
    {_, opts} = fixture()
    {:ok, server} = Jarvis.start_link(opts)

    first =
      try do
        assert {:ok, abandoned} = Jarvis.prepare_world_scan(server, "work")
        assert abandoned.operation_id == "wm-read-1"
        refute_receive {:scan, _}, 20
        assert :ok = Jarvis.deny(server, abandoned.operation_id)
        assert {:ok, preview} = Jarvis.prepare_world_scan(server, "work")
        assert preview.operation_id == "wm-read-2"

        assert {:ok, %{status: :accepted}} =
                 Jarvis.confirm(server, preview.operation_id, preview.digest)

        assert_receive {:scan, "wm-read-2"}, 1_000

        assert %{job: %{"managed_read" => true, "status" => "verified", "type" => "project.scan"}} =
                 settled(server, preview.operation_id)

        assert {:ok,
                %{
                  "scan_question" => %{"status" => "resolved", "last_operation_id" => "wm-read-2"}
                }} =
                 Jarvis.world_model(server, "work")

        assert {:error, :no_scan_suggestion} = Jarvis.prepare_world_scan(server, "work")
        preview
      after
        GenServer.stop(server)
      end

    {:ok, server} = Jarvis.start_link(opts)

    try do
      assert {:ok, %{already_submitted: true}} =
               Jarvis.confirm(server, first.operation_id, first.digest)

      refute_receive {:scan, _}, 20

      assert {:error, :invalid_operation_id} =
               Jarvis.prepare_world_scan(server, "work", first.operation_id)

      assert {:ok, next} = Jarvis.prepare_world_scan(server, "work")
      assert next.operation_id == "wm-read-3"
      assert :ok = Jarvis.deny(server, next.operation_id)
    after
      GenServer.stop(server)
    end
  end

  test "compaction preserves latest scan outcomes, in-flight work and caller identities" do
    ledger = Ledger.new() |> Ledger.enroll("work") |> Ledger.enroll("other")
    {ledger, pinned} = scan_record(ledger, "other", "uncertain")

    assert {:ok, ledger} =
             Ledger.reserve(ledger, "caller", "caller", "project.scan", "work", @now)

    ledger = Ledger.settle(ledger, "caller", "verified", @now)

    ledger =
      Enum.reduce(1..145, ledger, fn _, acc ->
        {acc, _} = scan_record(acc, "work", "failed")
        Ledger.compact_reads(acc)
      end)

    {ledger, latest} = scan_record(ledger, "work", "pending")
    ledger = Ledger.compact_reads(ledger)
    assert Ledger.valid?(ledger)
    assert map_size(ledger["jobs"]) == 131
    assert ledger["jobs"][pinned]["status"] == "uncertain"
    assert ledger["receipts"][pinned]["status"] == "uncertain"
    assert ledger["jobs"][latest]["status"] == "pending"
    assert ledger["jobs"]["caller"]["status"] == "verified"
    refute Map.has_key?(ledger["jobs"], "wm-read-2")
    refute Map.has_key?(ledger["receipts"], "wm-read-2")

    assert %{"id" => ^latest} =
             Ledger.latest_scan_attempt(ledger, "work", Assistance.scan_question_id("work"))

    assert {:ok, _, "wm-read-148"} = Ledger.issue_read(ledger)
  end

  defp scan_record(ledger, project, status) do
    {:ok, ledger, id} = Ledger.issue_read(ledger)
    {:ok, ledger} = Ledger.reserve(ledger, id, id, "project.scan", project, @now)

    ledger =
      update_in(
        ledger,
        ["jobs", id],
        &Map.merge(&1, %{
          "managed_read" => true,
          "world_question" => Assistance.scan_question_id(project)
        })
      )

    {if(status == "pending", do: ledger, else: Ledger.settle(ledger, id, status, @now)), id}
  end
end
