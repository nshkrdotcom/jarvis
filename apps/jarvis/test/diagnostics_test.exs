defmodule Jarvis.DiagnosticsTest do
  use ExUnit.Case, async: true
  @moduletag :capture_log
  alias Jarvis.Diagnostics, as: Trace

  defp recorder do
    pid = start_supervised!({Trace, name: nil})
    :ok = Trace.attach(pid)
    pid
  end

  test "trace is optional, bounded, scoped and never includes arbitrary payloads" do
    assert Trace.emit(:git_command, %{reason: "PRIVATE-MARKER"}) == :ok
    assert %{"available" => false} = Trace.snapshot()
    pid = recorder()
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
    assert Trace.process_health(pid)["alive"]
  end

  test "concurrent writers preserve sequence order and bounded overwrite accounting" do
    owner = recorder()

    1..1200
    |> Task.async_stream(
      fn i ->
        Trace.attach(owner)
        Trace.emit(:git_command, %{component: :test, count: i})
      end,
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
    recorder()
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
    recorder()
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
    pid = recorder()
    server = start_supervised!({Jarvis, diagnostics: pid, projects: ["work"]})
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

  test "real cognition boundary traces work answer validation attempts without model prose" do
    recorder()

    packet = [
      %{"ref" => "e1", "id" => "id-1", "observed_at_ms" => 1, "text" => "Original observation"},
      %{"ref" => "e2", "id" => "id-2", "observed_at_ms" => 2, "text" => "Later observation"}
    ]

    route = fn refs ->
      %Jarvis.Cognition.Route{
        id: "mock",
        mode: :test,
        destination: "fixture",
        account: "fixture",
        qualified?: true,
        structured?: true,
        client:
          Inference.Client.new!(
            adapter: Inference.Adapters.Mock,
            model: "fixture",
            adapter_opts: [
              response_object: %{"answer" => "PRIVATE-MARKER", "evidence_refs" => refs}
            ]
          )
      }
    end

    assert {:error, :invalid_work_answer} =
             Jarvis.Cognition.answer_work(route.("e1,e99"), "Question", packet)

    assert {:ok, %{"citations" => [%{"id" => "id-1"}, %{"id" => "id-2"}]}} =
             Jarvis.Cognition.answer_work(route.("e1,e2"), "Question", packet)

    snapshot = Trace.snapshot()
    rows = Enum.filter(snapshot["events"], &(&1["event"] == "citation_validation"))
    assert [first, retry, accepted] = rows

    assert %{
             "purpose" => "answer_work",
             "attempts" => 1,
             "evidence_count" => 2,
             "check" => "unknown_citations",
             "returned_ref_mask" => 1,
             "unknown_ref_count" => 1,
             "citation_retry" => false,
             "status" => "error"
           } = first

    assert %{
             "attempts" => 2,
             "citation_retry" => true,
             "retry_reason" => "invalid_work_answer",
             "check" => "unknown_citations"
           } = retry

    assert %{"attempts" => 1, "check" => "ok", "returned_ref_mask" => 3, "status" => "ok"} =
             accepted

    refute JSON.encode!(snapshot) =~ "PRIVATE-MARKER"
  end
end
