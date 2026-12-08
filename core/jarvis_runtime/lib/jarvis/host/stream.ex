defmodule Jarvis.Host.Stream do
  @moduledoc """
  Trusted host adapter for coarse, explicitly pinned activity. Each binding
  belongs to one serialized host process. Never submit raw input, titles or paths.
  A binding must be discarded on any failed sample or transport interruption.
  """
  alias Jarvis.{Contract, Observation}
  alias Jarvis.Cognition.Request

  @enforce_keys [:server, :source_id, :generation, :project_id]
  defstruct @enforce_keys ++ [sequence: 0]

  def open(server, source, project) do
    with true <- Contract.id?(source) and Contract.id?(project),
         {:ok, _} <- Jarvis.recall(server, project),
         {:ok, generation} <- Jarvis.connect_source(server, source) do
      {:ok,
       %__MODULE__{server: server, source_id: source, generation: generation, project_id: project}}
    else
      false -> {:error, :invalid_binding}
      error -> error
    end
  end

  def sample(%__MODULE__{} = stream, state) when state in [:active, :idle] do
    active = state == :active

    observations = [
      {:session, %{state: state}},
      {:workspace, %{project_id: if(active, do: stream.project_id, else: nil)}},
      {:activity, %{engaged: active}}
    ]

    batch =
      observations
      |> Enum.with_index(stream.sequence + 1)
      |> Enum.map(fn {{kind, data}, sequence} ->
        %Observation{
          source_id: stream.source_id,
          generation: stream.generation,
          sequence: sequence,
          kind: kind,
          data: data
        }
      end)

    case Jarvis.ingest_batch(stream.server, batch) do
      :ok -> {:ok, %{stream | sequence: stream.sequence + length(batch)}}
      error -> error
    end
  end

  def sample(_, _), do: {:error, :invalid_sample}

  @doc "Report one host-validated enrolled resource revision on the active binding; nil clears it."
  def resource(%__MODULE__{} = stream, id, revision) do
    observation = %Observation{
      source_id: stream.source_id,
      generation: stream.generation,
      sequence: stream.sequence + 1,
      kind: :resource,
      data: %{project_id: stream.project_id, resource_id: id, revision: revision}
    }

    case Jarvis.ingest(stream.server, observation) do
      :ok -> {:ok, %{stream | sequence: stream.sequence + 1}}
      error -> error
    end
  end

  def close(%__MODULE__{} = stream),
    do: Jarvis.disconnect_source(stream.server, stream.source_id, stream.generation)

  @doc "Submit a completion-only briefing of the latest closed episode on an explicit local route."
  def brief(server, project, route_id, operation_id) do
    with true <- Contract.id?(route_id) || {:error, :local_route_required},
         %{routes: routes} <- Jarvis.snapshot(server),
         true <-
           Enum.any?(routes, &(&1["id"] == route_id and &1["mode"] == "local")) ||
             {:error, :local_route_required},
         {:ok, %{"last_episode" => episode}} when not is_nil(episode) <-
           Jarvis.recall(server, project) do
      Jarvis.submit_cognition(server, %Request{
        id: operation_id,
        kind: :brief_project,
        project_id: project,
        route: route_id,
        fields: ["project_id", "last_episode"],
        instruction:
          "Describe the operator-pinned activity interval in two concise sentences. " <>
            "Recent input does not prove work, actual foreground focus, or which task occurred. " <>
            "Do not infer file contents, actions, or intent. State what is unknown.",
        timeout_ms: 60_000
      })
    else
      {:ok, _} -> {:error, :no_closed_episode}
      {:error, _} = error -> error
      _ -> {:error, :local_route_required}
    end
  end
end
