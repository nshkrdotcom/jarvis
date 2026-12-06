defmodule Jarvis.Cognition.Backend do
  @moduledoc """
  Future provider adapter interface. Backend discovery is deliberately not
  enabled. A backend's claimed locality is not evidence of containment.
  """
  @callback health(config :: term()) :: :ready | :unavailable
  @callback describe(config :: term()) :: %{locality: :local | :remote, id: String.t()}
end
