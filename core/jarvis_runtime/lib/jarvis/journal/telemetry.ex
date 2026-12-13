defmodule Jarvis.Journal.Telemetry do
  @moduledoc "Content-free journal outcomes, emitted only after the transaction has returned."
  alias Jarvis.Diagnostics

  def identity do
    %{instance_id: Diagnostics.trace_id(), boot_id: Diagnostics.trace_id()}
  end

  def start(p, operation) when operation in [:admission, :discovery_progress] do
    metadata =
      Map.merge(p.diagnostics, %{
        trace_id: Diagnostics.trace_id(),
        span_id: Diagnostics.trace_id()
      })

    started = System.monotonic_time()
    :telemetry.execute([:jarvis, operation, :start], %{monotonic_time: started}, metadata)
    {operation, started, metadata}
  end

  def stop({operation, started, metadata}, result) do
    {measurements, disposition, reason} = outcome(result)
    elapsed = System.monotonic_time() - started

    # Mirror transaction results into the existing host ring. Empty periodic
    # repair scans would otherwise evict the outcomes we need to diagnose.
    unless operation == :discovery_progress and disposition == :committed and
             measurements[:count] == 0 and measurements[:collecting] == 0 and
             measurements[:sealed] == 0 and measurements[:wanted] == measurements[:scanned] do
      Diagnostics.emit(
        if(operation == :admission, do: :journal_admission, else: :discovery_progress),
        Map.merge(measurements, %{
          component: :journal,
          trace: metadata.trace_id,
          status: disposition,
          reason: reason,
          retained: disposition in [:committed, :replayed],
          duration_ms: System.convert_time_unit(elapsed, :native, :millisecond)
        })
      )
    end

    :telemetry.execute(
      [:jarvis, operation, :stop],
      Map.put(measurements, :duration, elapsed),
      Map.merge(metadata, %{disposition: disposition, reason: reason})
    )
  end

  defp outcome({:ok, {receipt, replay}}) do
    counts = Enum.frequencies_by(receipt.dispositions, & &1.status)
    fresh = Map.get(counts, :accepted, 0)
    reused = Map.get(counts, :duplicate, 0)

    measures = %{
      first_seq: receipt.first_seq,
      end_seq: receipt.end_seq,
      next_seq: receipt.next_seq,
      fresh_count: if(replay, do: 0, else: fresh),
      reused_count: if(replay, do: fresh + reused, else: reused),
      gap_count: Map.get(counts, :gap, 0),
      retired_count: Map.get(counts, :retired, 0)
    }

    {measures, disposition(receipt.status, replay), receipt.retirement}
  end

  defp outcome({:ok, scan}) do
    {Map.take(scan, [
       :wanted,
       :scanned,
       :count,
       :collecting,
       :expired,
       :lifecycle,
       :eligible,
       :excluded,
       :sealed
     ]), :committed, nil}
  end

  defp outcome({:error, reason}) when is_atom(reason), do: {%{}, :rejected, reason}
  defp outcome(_), do: {%{}, :rejected, :unavailable}

  defp disposition(:retired, _), do: :retired
  defp disposition(_, true), do: :replayed
  defp disposition(_, false), do: :committed
end
