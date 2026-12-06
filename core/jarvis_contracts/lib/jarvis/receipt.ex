defmodule Jarvis.Receipt do
  @moduledoc "Bounded operation outcome; simulated and uncertain outcomes are never verified."
  alias Jarvis.Contract
  @enforce_keys [:operation_id, :status]
  defstruct @enforce_keys ++ [evidence_ref: nil, at_ms: nil]
  @statuses ~w(verified failed cancelled uncertain simulated completed stale)a
  @type t :: %__MODULE__{
          operation_id: String.t(),
          status: atom(),
          evidence_ref: String.t() | nil,
          at_ms: integer() | nil
        }

  def from_record(%{"operation_id" => id, "status" => status, "at_ms" => at}) do
    atom = Enum.find(@statuses, &(Atom.to_string(&1) == status))

    if Contract.id?(id) and not is_nil(atom) and Contract.utc_ms?(at),
      do: {:ok, %__MODULE__{operation_id: id, status: atom, at_ms: at}},
      else: {:error, :invalid_receipt}
  end

  def from_record(_), do: {:error, :invalid_receipt}
end
