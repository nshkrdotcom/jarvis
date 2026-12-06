defmodule Jarvis.Core.World do
  @moduledoc """
  Pure, bounded world-state reducer. Every operation takes explicit state and
  (when relevant) a monotonic clock value. No side effects or host dependencies.

  Only runtime-registered sources and projects are represented. A gap makes
  the previous focus uncertain; only a fresh session observation restores it.
  """
  alias Jarvis.{Capability, Contract, Episode, Observation, Proposal}
  alias Jarvis.Core.Policy

  @max_sources 32
  @max_projects 256
  @max_episodes 256
  @default_episodes 64

  defstruct mode: :running,
            projects: MapSet.new(),
            streams: %{},
            episodes: [],
            episode_limit: @default_episodes

  @type t :: %__MODULE__{}

  @spec new(keyword()) :: {:ok, t()} | {:error, :invalid_configuration}
  def new(opts) when is_list(opts) do
    sources = Keyword.get(opts, :sources, [])
    projects = Keyword.get(opts, :projects, [])
    limit = Keyword.get(opts, :episode_limit, @default_episodes)

    if valid_ids?(sources, @max_sources) and valid_ids?(projects, @max_projects) and
         is_integer(limit) and limit in 0..@max_episodes do
      {:ok,
       %__MODULE__{
         projects: MapSet.new(projects),
         streams: Map.new(sources, &{&1, stream()}),
         episode_limit: limit
       }}
    else
      {:error, :invalid_configuration}
    end
  end

  def new(_), do: {:error, :invalid_configuration}

  @spec connect(t(), term(), term(), integer()) :: {:ok, t()} | {:error, atom()}
  def connect(%__MODULE__{mode: :paused}, _, _, _), do: {:error, :paused}

  def connect(%__MODULE__{} = world, source_id, generation, now) when is_integer(now) do
    with true <- Contract.id?(generation) || {:error, :invalid_generation},
         {:ok, previous} <- fetch_stream(world, source_id) do
      if previous.generation == generation do
        {:error, :generation_reused}
      else
        world = finish(world, source_id, previous, now, :reconnect)
        {:ok, put_stream(world, source_id, %{stream() | generation: generation})}
      end
    end
  end

  @spec disconnect(t(), term(), term(), integer()) :: {:ok, t()} | {:error, atom()}
  def disconnect(%__MODULE__{} = world, source_id, generation, now) when is_integer(now) do
    with {:ok, current} <- fetch_stream(world, source_id),
         :ok <- match_generation(current, generation) do
      world = finish(world, source_id, current, now, :disconnect)
      {:ok, put_stream(world, source_id, disconnected(current))}
    end
  end

  @spec ingest(t(), term(), integer()) :: {:ok, t()} | {:error, atom()}
  def ingest(%__MODULE__{mode: :paused}, _, _), do: {:error, :paused}

  def ingest(%__MODULE__{} = world, observation, now) when is_integer(now) do
    with :ok <- Policy.observation(observation, world.projects),
         {:ok, current} <- fetch_stream(world, observation.source_id),
         :ok <- match_generation(current, observation.generation),
         :ok <- ordered(current, observation.sequence) do
      {world, current} = account_for_gap(world, current, observation, now)
      {world, current} = apply_observation(world, current, observation, now)
      current = %{current | last_sequence: observation.sequence, last_seen_at_ms: now}
      {:ok, put_stream(world, observation.source_id, current)}
    end
  end

  @spec pause(t(), integer()) :: t()
  def pause(%__MODULE__{} = world, now) when is_integer(now) do
    world.streams
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce(%{world | mode: :paused}, fn {id, current}, acc ->
      acc
      |> finish(id, current, now, :paused)
      |> put_stream(id, disconnected(current))
    end)
  end

  @spec resume(t()) :: t()
  def resume(%__MODULE__{} = world), do: %{world | mode: :running}

  @spec command(t(), term()) :: {:ok, map() | Proposal.t()} | {:error, atom()}
  def command(%__MODULE__{} = world, command) do
    with :ok <- Policy.command(command, world.projects) do
      case command.kind do
        :project_status ->
          focused_sources =
            world.streams
            |> Enum.filter(fn {_id, stream} -> stream.project_id == command.project_id end)
            |> Enum.map(&elem(&1, 0))
            |> Enum.sort()

          {:ok,
           %{project_id: command.project_id, focused_sources: focused_sources, mode: world.mode}}

        :propose_verification when world.mode == :running ->
          {:ok, capability} = Capability.lookup("project.verify")

          {:ok,
           %Proposal{
             request_id: command.request_id,
             capability_id: capability.id,
             capability_version: capability.version,
             arguments: %{project_id: command.project_id}
           }}

        :propose_verification ->
          {:error, :paused}
      end
    end
  end

  @spec snapshot(t()) :: map()
  def snapshot(%__MODULE__{} = world) do
    sources =
      Map.new(world.streams, fn {id, current} ->
        {id,
         %{
           connected?: not is_nil(current.generation),
           session: current.session,
           project_id: current.project_id,
           engaged: current.engaged,
           last_sequence: current.last_sequence,
           last_seen_at_ms: current.last_seen_at_ms,
           missing_observations: current.missing
         }}
      end)

    %{mode: world.mode, sources: sources, episodes: world.episodes}
  end

  defp valid_ids?(ids, max) when is_list(ids) do
    length(ids) <= max and Enum.all?(ids, &Contract.id?/1) and
      MapSet.size(MapSet.new(ids)) == length(ids)
  end

  defp valid_ids?(_, _), do: false

  defp stream do
    %{
      generation: nil,
      last_sequence: 0,
      last_seen_at_ms: nil,
      missing: 0,
      session: :unknown,
      project_id: nil,
      started_at_ms: nil,
      engaged: nil
    }
  end

  defp disconnected(current),
    do: %{
      stream()
      | last_sequence: current.last_sequence,
        missing: current.missing,
        last_seen_at_ms: current.last_seen_at_ms
    }

  defp fetch_stream(world, id) do
    case Map.fetch(world.streams, id) do
      {:ok, current} -> {:ok, current}
      :error -> {:error, :unknown_source}
    end
  end

  defp match_generation(%{generation: nil}, _), do: {:error, :disconnected}
  defp match_generation(%{generation: generation}, generation), do: :ok
  defp match_generation(_, _), do: {:error, :stale_generation}

  defp ordered(%{last_sequence: last}, seq) when seq > last, do: :ok
  defp ordered(_, _), do: {:error, :stale_sequence}

  defp put_stream(world, id, current), do: %{world | streams: Map.put(world.streams, id, current)}

  defp account_for_gap(world, current, observation, now) do
    missing = observation.sequence - current.last_sequence - 1

    if missing > 0 do
      world = finish(world, observation.source_id, current, current.last_seen_at_ms || now, :gap)
      current = %{clear_focus(current) | missing: current.missing + missing, session: :unknown}
      {world, current}
    else
      {world, current}
    end
  end

  defp apply_observation(world, current, %Observation{kind: :session, data: %{state: :active}}, _) do
    {world, %{current | session: :active}}
  end

  defp apply_observation(
         world,
         current,
         %Observation{kind: :session, data: %{state: state}} = obs,
         now
       ) do
    world = finish(world, obs.source_id, current, now, :session_inactive)
    {world, %{clear_focus(current) | session: state}}
  end

  defp apply_observation(
         world,
         %{session: :active} = current,
         %Observation{kind: :workspace, data: %{project_id: id}} = obs,
         now
       ) do
    if current.project_id == id do
      {world, current}
    else
      world = finish(world, obs.source_id, current, now, :workspace_changed)
      {world, %{clear_focus(current) | project_id: id, started_at_ms: if(id, do: now, else: nil)}}
    end
  end

  defp apply_observation(
         world,
         %{session: :active} = current,
         %Observation{kind: :activity, data: %{engaged: engaged}},
         _
       ) do
    {world, %{current | engaged: engaged}}
  end

  # A valid observation still advances the stream sequence while inactive,
  # but cannot create focus or engagement until session state is restored.
  defp apply_observation(world, current, _, _), do: {world, current}

  defp clear_focus(current), do: %{current | project_id: nil, started_at_ms: nil, engaged: nil}

  defp finish(world, id, %{project_id: project, started_at_ms: start}, now, reason)
       when is_binary(project) and is_integer(start) do
    episode = %Episode{
      source_id: id,
      project_id: project,
      started_at_ms: start,
      ended_at_ms: max(start, now),
      reason: reason
    }

    %{world | episodes: Enum.take([episode | world.episodes], world.episode_limit)}
  end

  defp finish(world, _, _, _, _), do: world
end
