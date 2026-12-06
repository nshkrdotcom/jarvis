defmodule Jarvis.Host.Executor do
  @moduledoc """
  Future executor boundary. V0 does not call these callbacks and does not
  accept approvals, execution grants or receipts from an external peer.

  The host must implement independent authorization and resource isolation
  before providing an executor. Model output must never be its authority.
  """
  @callback available_capabilities(config :: term()) :: [String.t()]
  @callback reconcile(operation_id :: String.t(), config :: term()) ::
              {:ok, Jarvis.Receipt.t()} | {:error, :unknown | :unavailable}
  @callback cancel(operation_id :: String.t(), config :: term()) ::
              :ok | {:error, :unknown | :unavailable}
end
