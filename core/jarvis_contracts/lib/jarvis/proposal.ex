defmodule Jarvis.Proposal do
  @moduledoc "A candidate operation, not an approval or execution grant."
  alias Jarvis.{Capability, Contract}
  @enforce_keys [:request_id, :capability_id, :capability_version, :arguments]
  defstruct @enforce_keys
  @type t :: %__MODULE__{}

  def operation(%__MODULE__{} = proposal) do
    args =
      case proposal.arguments do
        %{project_id: id} = map when map_size(map) == 1 -> %{"project_id" => id}
        map when is_map(map) and not is_struct(map) -> map
        _ -> nil
      end

    with true <- Contract.id?(proposal.request_id) || {:error, :invalid_proposal},
         true <- is_map(args) || {:error, :invalid_proposal},
         :ok <-
           Capability.validate(
             proposal.capability_id,
             proposal.capability_version,
             args,
             args["project_id"]
           ) do
      {:ok, {proposal.request_id, proposal.capability_id, proposal.capability_version, args}}
    end
  end

  def operation(_), do: {:error, :invalid_proposal}
end
