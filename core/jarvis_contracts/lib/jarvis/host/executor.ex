defmodule Jarvis.Host.Executor do
  @moduledoc "Trusted host implementation of the enrolled, read-only project scan. No program names, paths or shell strings cross this API."
  @callback scan(project_id :: String.t(), operation_id :: String.t(), config :: term()) ::
              {:ok, map()} | {:error, atom()}
  @callback reconcile(operation_id :: String.t(), config :: term()) ::
              {:ok, map()} | {:error, atom()}
  @optional_callbacks reconcile: 2
end
