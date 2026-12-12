defmodule Jarvis.Journal.Budget do
  @moduledoc """
  Charge allocated, non-free pages less original payload. This includes
  SQLite overhead, index pages, derived parts and work tables. Check inside
  the writer transaction so a rejected write cannot advance any cursor.
  """
  import Jarvis.Journal.SQL
  alias Jarvis.Contracts.ProfileLimits

  def status(p), do: snapshot(p.db, fn -> usage(p) end)

  def usage(p) do
    [[allocated, free, payload]] = query(p.db, "storage_usage", [])
    used = allocated - free - payload
    limit = p.limits["metadata_bytes"]
    if used < 0, do: fail(:integrity)

    Map.merge(measure(p[:growth], :metadata, used, limit), %{
      allocated_bytes: allocated,
      reusable_bytes: free,
      payload_bytes: payload,
      metadata_bytes: used,
      limit_bytes: limit
    })
  end

  def baseline!(p) do
    bytes =
      Map.new(query(p.db, "retention_baseline", []), fn [scope, class, used] ->
        {{scope, class}, used}
      end)

    Map.put(bytes, :metadata, check!(p).metadata_bytes)
  end

  # Net growth counts reclamation. Estimate from the unrounded delta, so
  # slow growth and large caps never require division by a rounded zero.
  def measure(sample, key, used, limit, ttl_us \\ nil) do
    %{pressure: pressure(used, limit), forecast: forecast(sample, key, used, limit, ttl_us)}
  end

  defp forecast(%{elapsed_ms: ms, bytes: bytes}, key, used, limit, ttl_us) when ms >= 60_000 do
    case bytes[key] do
      initial when is_integer(initial) and initial < used ->
        delta = used - initial
        remaining_ms = max(0, limit - used) * ms
        time_first = is_integer(ttl_us) and ttl_us * delta < remaining_ms * 1000

        %{
          bytes_per_hour: div(delta * 3_600_000, ms),
          seconds_to_cap: div(remaining_ms, delta * 1000),
          limiting: if(time_first, do: :time, else: :capacity)
        }

      _ ->
        :unknown
    end
  end

  defp forecast(_, _, _, _, _), do: :unknown

  defp pressure(used, limit) when used >= limit, do: :full
  defp pressure(used, limit) when used * 5 >= limit * 4, do: :warning
  defp pressure(_, _), do: :normal

  def verify_reserve(%{limits: limits, available_bytes: probe}) do
    with true <- ProfileLimits.valid?(limits),
         {:ok, free} when is_integer(free) <- probe.(),
         true <- free > limits["maintenance_reserve_bytes"] do
      :ok
    else
      _ -> {:error, :capacity}
    end
  catch
    :exit, _ -> {:error, :capacity}
  end

  def verify_reserve(_), do: {:error, :capacity}

  def check!(p) do
    usage = usage(p)
    if usage.pressure == :full, do: fail(:capacity)
    usage
  end

  def routine(p, run) do
    with :ok <- verify_reserve(p) do
      transaction(p.db, fn ->
        result = run.()
        check!(p)
        result
      end)
    end
  end
end
