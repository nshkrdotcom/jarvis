defmodule Jarvis.Receipt do
  @moduledoc """
  Reserved host execution outcome contract. No executor or receipt ingestion
  is wired in V0. A receipt reports evidence, not automatic proof of success.
  """
  @enforce_keys [:operation_id, :status]
  defstruct @enforce_keys ++ [evidence_ref: nil]

  @type t :: %__MODULE__{
          operation_id: String.t(),
          status: :verified | :failed | :cancelled | :uncertain,
          evidence_ref: String.t() | nil
        }
end
