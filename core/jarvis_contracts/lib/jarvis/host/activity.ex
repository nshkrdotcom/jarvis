defmodule Jarvis.Host.Activity do
  @moduledoc "Canonical initial snapshot helper for authenticated host adapters. Native wire counters are separate from these canonical sequence numbers."
  alias Jarvis.Observation

  def seed(source_id, generation, session, project_id, engaged) do
    observations = [
      %Observation{
        source_id: source_id,
        generation: generation,
        sequence: 1,
        kind: :session,
        data: %{state: session}
      },
      %Observation{
        source_id: source_id,
        generation: generation,
        sequence: 2,
        kind: :workspace,
        data: %{project_id: project_id}
      },
      %Observation{
        source_id: source_id,
        generation: generation,
        sequence: 3,
        kind: :activity,
        data: %{engaged: engaged}
      }
    ]

    if Enum.all?(observations, &(Observation.validate(&1) == :ok)) and
         (session == :active or engaged == false),
       do: {:ok, observations},
       else: {:error, :invalid_snapshot}
  end

  def heartbeat(source_id, generation, sequence) do
    obs = %Observation{
      source_id: source_id,
      generation: generation,
      sequence: sequence,
      kind: :heartbeat,
      data: %{}
    }

    case Observation.validate(obs) do
      :ok -> {:ok, obs}
      error -> error
    end
  end
end
