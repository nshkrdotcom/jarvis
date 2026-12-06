defmodule Jarvis.Core.Policy do
  @moduledoc """
  Pure V0 policy. Default-deny; no raw capture, external disclosure or effects.
  Validation of data shapes is separate from authority to use those data.
  """
  alias Jarvis.{Command, Observation}

  @spec observation(term(), MapSet.t()) :: :ok | {:error, atom()}
  def observation(observation, projects) do
    with :ok <- Observation.validate(observation) do
      case observation do
        %Observation{kind: :workspace, data: %{project_id: project_id}} ->
          if is_nil(project_id) or MapSet.member?(projects, project_id),
            do: :ok,
            else: {:error, :unknown_project}

        _ ->
          :ok
      end
    end
  end

  @spec command(term(), MapSet.t()) :: :ok | {:error, atom()}
  def command(command, projects) do
    with :ok <- Command.validate(command) do
      if MapSet.member?(projects, command.project_id),
        do: :ok,
        else: {:error, :unknown_project}
    end
  end

  @spec effect(term()) :: {:error, :effects_disabled}
  def effect(_), do: {:error, :effects_disabled}

  @spec disclosure(term()) :: {:error, :disclosure_disabled}
  def disclosure(_), do: {:error, :disclosure_disabled}
end
