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

    %{
      allocated_bytes: allocated,
      reusable_bytes: free,
      payload_bytes: payload,
      metadata_bytes: used,
      limit_bytes: limit,
      pressure: pressure(used, limit)
    }
  end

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
    if usage(p).pressure == :full, do: fail(:capacity)
    :ok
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
