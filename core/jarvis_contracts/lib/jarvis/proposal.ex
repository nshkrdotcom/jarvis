defmodule Jarvis.Proposal do
  @moduledoc """
  A typed candidate operation, not a grant, approval, or execution request.

  The initial library has no dispatch path. A future authorization broker
  must bind exact arguments, session, target and policy before any effect.
  """
  @enforce_keys [:request_id, :capability_id, :capability_version, :arguments]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          request_id: String.t(),
          capability_id: String.t(),
          capability_version: pos_integer(),
          arguments: %{project_id: String.t()}
        }
end
