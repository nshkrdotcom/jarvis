defmodule Jarvis.Core.Policy do
  @moduledoc "Pure admission and operation policy. The runtime independently binds consent to the exact preview."
  alias Jarvis.{Command, Observation}

  def observation(observation, projects) do
    with :ok <- Observation.validate(observation) do
      case observation do
        %Observation{kind: :workspace, data: %{project_id: id}} ->
          enrolled_or_clear(id, projects)

        %Observation{kind: kind, data: %{project_id: id}}
        when kind in [
               :resource,
               :application,
               :work_sample,
               :project_status,
               :checkout_commit,
               :checkout_backfill,
               :checkout_reconcile
             ] ->
          enrolled(id, projects)

        _ ->
          :ok
      end
    end
  end

  def command(command, projects) do
    with :ok <- Command.validate(command), do: enrolled(command.project_id, projects)
  end

  def enrolled(id, projects),
    do: if(MapSet.member?(projects, id), do: :ok, else: {:error, :unknown_project})

  defp enrolled_or_clear(nil, _), do: :ok
  defp enrolled_or_clear(id, projects), do: enrolled(id, projects)

  def dispatch(:paused, _, _), do: {:error, :paused}
  def dispatch(:running, id, projects), do: enrolled(id, projects)
end
