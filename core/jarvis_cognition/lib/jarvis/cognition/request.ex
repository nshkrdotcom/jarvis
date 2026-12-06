defmodule Jarvis.Cognition.Request do
  @moduledoc """
  An inference task descriptor. It deliberately carries no prompt, memory
  contents, credentials or executable tools. V0 has no inference dispatch.
  """
  @enforce_keys [:id, :kind, :locality]
  defstruct @enforce_keys ++ [deadline_ms: nil]

  @type t :: %__MODULE__{
          id: String.t(),
          kind: :classify | :summarize | :plan,
          locality: :local_only | :disclosure_required,
          deadline_ms: integer() | nil
        }
end
