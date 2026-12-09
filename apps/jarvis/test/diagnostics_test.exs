defmodule Jarvis.DiagnosticsTest do
  use ExUnit.Case, async: false
  alias Jarvis.Diagnostics, as: Trace

  test "trace is optional, bounded, scoped and never includes arbitrary payloads" do
    assert Trace.emit(:git_command, %{reason: "PRIVATE-MARKER"}) == :ok
    assert %{"available" => false} = Trace.snapshot()
    start_supervised!(Trace)
    project = String.duplicate("a", 32)
    trace = Trace.trace_id()

    Trace.with_context(%{project: project, trace: trace, text: "PRIVATE-MARKER"}, fn ->
      Trace.emit(:git_command, %{
        component: :scanner,
        operation: :history,
        reason: {:history_stage, :chain, :history_discontinuity},
        duration_ms: 12,
        stdout: "PRIVATE-MARKER",
        path: "PRIVATE-MARKER",
        status: "PRIVATE-MARKER",
        resource: "PRIVATE-MARKER"
      })

      try do
        raise "PRIVATE-MARKER"
      rescue
        error -> Trace.exception(:worker_exception, error, __STACKTRACE__, %{component: :runtime})
      end
    end)

    Trace.emit(:runtime_started, %{component: :runtime})

    assert %{"available" => true, "events" => [first, second, third], "snapshot_gaps" => 0} =
             snapshot = Trace.snapshot()

    assert first["project"] == project and first["trace"] == trace

    assert first["reason"] == %{
             "category" => "history_stage",
             "stage" => "chain",
             "cause" => "history_discontinuity"
           }

    assert second["exception"] == "Elixir.RuntimeError"
    assert [%{"module" => _, "function" => _, "line" => _} | _] = second["frames"]
    refute Map.has_key?(third, "trace")
    refute JSON.encode!(snapshot) =~ "PRIVATE-MARKER"
    assert Trace.process_health(Trace)["alive"]
  end

  test "concurrent writers preserve sequence order and bounded overwrite accounting" do
    start_supervised!(Trace)

    1..1200
    |> Task.async_stream(fn i -> Trace.emit(:git_command, %{component: :test, count: i}) end,
      max_concurrency: 16,
      timeout: 10_000
    )
    |> Enum.each(fn {:ok, :ok} -> :ok end)

    assert %{
             "available" => true,
             "capacity" => 1024,
             "last_seq" => 1200,
             "overwritten" => 176,
             "snapshot_gaps" => 0,
             "events" => rows
           } = Trace.snapshot(1024)

    assert Enum.map(rows, & &1["seq"]) == Enum.to_list(177..1200)
    assert %{"omitted_by_limit" => 1022, "events" => [_, _]} = Trace.snapshot(2)
  end

  test "citation trace records masks and exact retry category without returned text" do
    start_supervised!(Trace)
    Trace.emit(:interpretation_started, %{retry_reason: "invalid_interpretation_anchor"})

    Trace.emit(:citation_validation, %{
      component: :cognition,
      status: :error,
      reason: :invalid_interpretation_anchor,
      citation_shape: :string,
      required_ref_mask: 3,
      returned_ref_mask: 5,
      missing_ref_mask: 2,
      citation_count: 2,
      unknown_ref_count: 0,
      duplicate_ref_count: 0,
      allowed_group_count: 2,
      group_allowed: false,
      citation_ordered: true,
      citation_retry: false,
      text: "PRIVATE-MARKER",
      evidence_refs: "PRIVATE-MARKER"
    })

    assert %{"events" => [start, validation]} = snapshot = Trace.snapshot()
    assert start["retry_reason"] == "invalid_interpretation_anchor"

    assert %{
             "event" => "citation_validation",
             "required_ref_mask" => 3,
             "returned_ref_mask" => 5,
             "missing_ref_mask" => 2,
             "group_allowed" => false,
             "citation_shape" => "string",
             "reason" => "invalid_interpretation_anchor"
           } = validation

    refute JSON.encode!(snapshot) =~ "PRIVATE-MARKER"
  end

  test "comparison validation reports precise safe failure without model text" do
    start_supervised!(Trace)
    Trace.emit(:interpretation_started, %{retry_reason: "invalid_interpretation_comparison"})

    Trace.emit(:citation_validation, %{
      component: :cognition,
      status: :error,
      reason: :invalid_interpretation_comparison,
      comparison_required: true,
      comparison_present: true,
      comparison_valid: false,
      comparison_check: :invalid_previous_observation_reference,
      text: "PRIVATE-MARKER",
      previous_observation: "PRIVATE-MARKER"
    })

    assert %{"events" => [start, validation]} = snapshot = Trace.snapshot()
    assert start["retry_reason"] == "invalid_interpretation_comparison"

    assert %{
             "comparison_required" => true,
             "comparison_present" => true,
             "comparison_valid" => false,
             "comparison_check" => "invalid_previous_observation_reference",
             "reason" => "invalid_interpretation_comparison"
           } = validation

    refute JSON.encode!(snapshot) =~ "PRIVATE-MARKER"
  end

  test "startup traces bracket store, recovery and projection before runtime readiness" do
    start_supervised!(Trace)
    server = start_supervised!({Jarvis, projects: ["work"]})
    assert Jarvis.snapshot(server).mode == :running

    events = Trace.snapshot(1024)["events"]
    phases = Enum.filter(events, &(&1["event"] == "runtime_start_phase"))

    stages =
      ~w(store_open store_load ledger_validate profile_match ledger_recover startup_commit model_projection)

    assert Enum.map(phases, &{&1["stage"], &1["status"]}) ==
             Enum.flat_map(stages, &[{&1, "started"}, {&1, "ok"}])

    assert Enum.all?(Enum.filter(phases, &(&1["status"] == "ok")), fn row ->
             is_integer(row["duration_ms"]) and row["duration_ms"] >= 0
           end)

    assert [ready] = Enum.filter(events, &(&1["event"] == "runtime_started"))
    assert ready["seq"] > List.last(phases)["seq"]
  end
end
