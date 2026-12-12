defmodule Jarvis.ModelExecution do
  @moduledoc """
  Coordinate a physical provider call with its independent journal marker.
  No event, question, answer or model response is stored in that marker.
  """
  alias Jarvis.Journal.{Budget, Evidence, SQL}

  # Without a journal there is only the lifetime of the local reservation.
  def transient(nil, _, _, permit, capacity),
    do: observer(permit, capacity, fn _ -> {:ok, :ok} end)

  def transient(p, scope, fingerprint, permit, capacity) do
    operation = Evidence.id()

    persist = fn
      :issued ->
        Budget.routine(p, fn ->
          Evidence.fence!(p, scope)
          issue!(p.db, operation, fingerprint)
        end)

      :returned ->
        SQL.transaction(p.db, fn -> return!(p.db, operation, fingerprint) end)

      :uncertain ->
        {:ok, :ok}
    end

    observer(permit, capacity, persist)
  end

  def issue!(db, operation, fingerprint) do
    SQL.write(db, "model_issue", [operation, fingerprint, System.system_time(:microsecond)])
  end

  def return!(db, operation, fingerprint) do
    SQL.write(db, "model_return", [operation, fingerprint])
  end

  def observer(permit, capacity, persist) do
    fn
      :issued -> issue(permit, capacity, persist)
      phase when phase in [:returned, :uncertain] -> settle(phase, capacity, persist)
    end
  end

  # Permission can disappear while waiting for the SQLite writer. No call
  # has left this worker yet, so it can acknowledge cancellation locally.
  defp issue(permit, capacity, persist) do
    with true <- permit.(), :ok <- capacity.(:issued) do
      case persist.(:issued) do
        {:ok, :ok} ->
          confirm(permit, capacity, persist)

        _ ->
          capacity.(:returned)
          {:error, :issue_unavailable}
      end
    else
      _ -> {:error, :denied}
    end
  end

  defp confirm(permit, capacity, persist) do
    if permit.() do
      :ok
    else
      settle(:returned, capacity, persist)
      {:error, :denied}
    end
  end

  defp settle(phase, capacity, persist) do
    case persist.(phase) do
      {:ok, :ok} -> capacity.(phase)
      _ -> {:error, :settlement_unavailable}
    end
  end
end
