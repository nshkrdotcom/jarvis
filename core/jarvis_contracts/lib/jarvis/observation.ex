defmodule Jarvis.Observation do
  @moduledoc """
  A minimized, platform-neutral observation, submitted by an enrolled host adapter.

  `generation` is issued by the runtime at connection time. `sequence` starts
  at one for each generation. Observations contain no raw input or text.
  """
  alias Jarvis.Contract

  @enforce_keys [:source_id, :generation, :sequence, :kind, :data]
  defstruct @enforce_keys

  @type kind :: :session | :workspace | :activity | :heartbeat | :resource
  @type t :: %__MODULE__{
          source_id: String.t(),
          generation: String.t(),
          sequence: pos_integer(),
          kind: kind(),
          data: map()
        }

  @spec validate(term()) :: :ok | {:error, atom()}
  def validate(%__MODULE__{} = observation) do
    if Contract.id?(observation.source_id) and Contract.id?(observation.generation) and
         Contract.sequence?(observation.sequence) and
         valid_data?(observation.kind, observation.data) do
      :ok
    else
      {:error, :invalid_observation}
    end
  end

  def validate(_), do: {:error, :invalid_observation}

  defp valid_data?(:session, data) do
    Contract.keys?(data, [:state]) and data.state in [:active, :idle, :locked, :unknown]
  end

  defp valid_data?(:workspace, data) do
    Contract.keys?(data, [:project_id]) and
      (is_nil(data.project_id) or Contract.id?(data.project_id))
  end

  defp valid_data?(:activity, data) do
    Contract.keys?(data, [:engaged]) and is_boolean(data.engaged)
  end

  defp valid_data?(:resource, data) do
    Contract.keys?(data, [:project_id, :resource_id, :revision]) and
      Contract.id?(data.project_id) and
      ((is_nil(data.resource_id) and is_nil(data.revision)) or
         (Contract.id?(data.resource_id) and Contract.sequence?(data.revision)))
  end

  defp valid_data?(:heartbeat, data), do: Contract.keys?(data, [])

  defp valid_data?(_, _), do: false
end
