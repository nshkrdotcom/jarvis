defmodule Jarvis.Command do
  @moduledoc """
  An explicit request supplied by a trusted host command adapter.

  Calling this API does not prove human consent or grant execution authority.
  These compatibility commands expose read-only status and inert verification proposals.
  """
  alias Jarvis.Contract
  @enforce_keys [:request_id, :kind, :project_id]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          request_id: String.t(),
          kind: :project_status | :propose_verification,
          project_id: String.t()
        }

  @spec validate(term()) :: :ok | {:error, atom()}
  def validate(%__MODULE__{} = command) do
    if Contract.id?(command.request_id) and Contract.id?(command.project_id) and
         command.kind in [:project_status, :propose_verification] do
      :ok
    else
      {:error, :invalid_command}
    end
  end

  def validate(_), do: {:error, :invalid_command}
end
