defmodule Jarvis.Core.World do
  @moduledoc "Pure source state and observed-focus reducer; times are monotonic milliseconds."
  alias Jarvis.{Contract, Episode, Observation, Proposal}
  alias Jarvis.Core.Policy

  defstruct mode: :running,
            projects: MapSet.new(),
            streams: %{},
            episodes: [],
            episode_limit: 64,
            checkout_source: nil,
            checkout_grants: MapSet.new()

  @type t :: %__MODULE__{}

  def new(opts) when is_list(opts) do
    sources = Keyword.get(opts, :sources, [])
    projects = Keyword.get(opts, :projects, [])
    limit = Keyword.get(opts, :episode_limit, 64)
    checkout = Keyword.get(opts, :checkout_source)

    if valid_ids?(sources, 32) and valid_ids?(projects, 256) and limit in 0..256 and
         (is_nil(checkout) or (checkout == "checkout" and checkout in sources)) do
      {:ok,
       %__MODULE__{
         projects: MapSet.new(projects),
         streams: Map.new(sources, &{&1, stream()}),
         episode_limit: limit,
         checkout_source: checkout
       }}
    else
      {:error, :invalid_configuration}
    end
  end

  def new(_), do: {:error, :invalid_configuration}

  @doc "Trusted host replaces checkout authority; changed scopes invalidate the old generation."
  def checkout_grants(world, projects, now) do
    if not is_nil(world.checkout_source) and valid_ids?(projects, 256) and
         MapSet.subset?(MapSet.new(projects), world.projects) do
      grants = MapSet.new(projects)

      replace_grants(grants, world, now)
    else
      {:error, :invalid_checkout_authority}
    end
  end

  def checkout_authorized?(world, source, project) do
    source == world.checkout_source and not is_nil(source) and
      MapSet.member?(world.checkout_grants, project) and MapSet.member?(world.projects, project)
  end

  def connect(%{mode: :paused}, _, _, _), do: {:error, :paused}

  def connect(world, id, generation, now) do
    with true <- Contract.id?(generation) || {:error, :invalid_generation},
         {:ok, s} <- fetch(world, id),
         true <- s.generation != generation || {:error, :generation_reused} do
      world = close(world, id, s, s.last_seen_at_ms || now, :reconnect)

      {:ok,
       put(world, id, %{
         stream()
         | generation: generation,
           last_seen_at_ms: now,
           semantic_at_ms: now
       })}
    end
  end

  def disconnect(world, id, generation, now) do
    with {:ok, s} <- fetch(world, id), :ok <- generation(s, generation) do
      world = close(world, id, s, s.last_seen_at_ms || now, :disconnect)
      {:ok, put(world, id, %{stream() | last_seen_at_ms: s.last_seen_at_ms, missing: s.missing})}
    end
  end

  def ingest(%{mode: :paused}, _, _), do: {:error, :paused}

  def ingest(world, observation, now) do
    with :ok <- Policy.observation(observation, world.projects),
         {:ok, s} <- fetch(world, observation.source_id),
         :ok <- generation(s, observation.generation),
         true <- observation.sequence > s.last_sequence || {:error, :stale_sequence},
         :ok <- source_policy(world, s, observation) do
      id = observation.source_id
      missing = observation.sequence - s.last_sequence - 1

      {world, s} =
        if missing > 0 do
          {close(world, id, s, s.last_seen_at_ms || now, :gap),
           %{stream() | generation: s.generation, missing: s.missing + missing}}
        else
          {world, s}
        end

      before = semantic_source(s)
      {world, s} = apply_observation(world, id, s, observation, now)
      unchanged? = before == semantic_source(s)
      semantic_at = if unchanged?, do: s.semantic_at_ms || now, else: now
      semantic_sequence = if unchanged?, do: s.semantic_sequence, else: observation.sequence

      s = %{
        s
        | last_sequence: observation.sequence,
          last_seen_at_ms: now,
          semantic_at_ms: semantic_at,
          semantic_sequence: semantic_sequence
      }

      {:ok, put(world, id, s)}
    end
  end

  def expire(world, now, ttl) do
    Enum.reduce(world.streams, world, fn {id, s}, acc ->
      cond do
        s.generation && is_integer(s.last_seen_at_ms) && now - s.last_seen_at_ms >= ttl ->
          {:ok, next} = disconnect(acc, id, s.generation, now)
          next

        is_integer(s.resource_seen_at_ms) and now - s.resource_seen_at_ms >= ttl ->
          put(acc, id, %{s | resource: nil, resource_at_ms: nil, resource_seen_at_ms: nil})

        true ->
          acc
      end
    end)
  end

  def pause(world, now) do
    Enum.reduce(world.streams, %{world | mode: :paused}, fn {id, s}, acc ->
      close(acc, id, s, s.last_seen_at_ms || now, :paused)
      |> put(id, stream())
    end)
  end

  def resume(world), do: %{world | mode: :running}

  @doc "End selected-context intervals at the last observation; require a fresh activity sample."
  def cut_context(world, project, now) do
    Enum.reduce(world.streams, world, fn {id, stream}, acc ->
      if stream.project_id == project and stream.generation != nil do
        acc
        |> close(id, stream, stream.last_seen_at_ms || now, :task_changed)
        |> put(id, %{
          stream
          | started_at_ms: nil,
            engaged: nil,
            semantic_at_ms: now,
            resource: nil,
            resource_at_ms: nil,
            resource_seen_at_ms: nil
        })
      else
        acc
      end
    end)
  end

  def command(world, command) do
    with :ok <- Policy.command(command, world.projects) do
      case command.kind do
        :project_status ->
          sources =
            open_streams(world, command)

          {:ok,
           %{
             project_id: command.project_id,
             focused_sources: Enum.sort(sources),
             mode: world.mode
           }}

        :propose_verification when world.mode == :running ->
          {:ok,
           %Proposal{
             request_id: command.request_id,
             capability_id: "project.verify",
             capability_version: 0,
             arguments: %{project_id: command.project_id}
           }}

        _ ->
          {:error, :paused}
      end
    end
  end

  def snapshot(world) do
    sources =
      Map.new(world.streams, fn {id, s} ->
        {id,
         %{
           connected?: s.generation != nil,
           session: s.session,
           project_id: s.project_id,
           engaged: s.engaged,
           observing_focus?: s.started_at_ms != nil,
           last_sequence: s.last_sequence,
           last_seen_at_ms: s.last_seen_at_ms,
           missing_observations: s.missing
         }}
      end)

    %{mode: world.mode, sources: sources, episodes: world.episodes}
  end

  defp valid_ids?(ids, max),
    do:
      is_list(ids) and length(ids) <= max and Enum.all?(ids, &Contract.id?/1) and
        Enum.uniq(ids) == ids

  defp stream,
    do: %{
      generation: nil,
      last_sequence: 0,
      last_seen_at_ms: nil,
      semantic_at_ms: nil,
      semantic_sequence: 0,
      missing: 0,
      session: :unknown,
      project_id: nil,
      started_at_ms: nil,
      engaged: nil,
      application: nil,
      resource: nil,
      resource_at_ms: nil,
      resource_seen_at_ms: nil
    }

  @doc false
  def semantic_source(stream),
    do:
      Map.take(stream, [
        :generation,
        :missing,
        :session,
        :project_id,
        :started_at_ms,
        :engaged,
        :application,
        :resource,
        :resource_at_ms
      ])

  defp fetch(world, id) do
    case Map.fetch(world.streams, id) do
      {:ok, s} -> {:ok, s}
      :error -> {:error, :unknown_source}
    end
  end

  defp generation(%{generation: nil}, _), do: {:error, :disconnected}
  defp generation(%{generation: g}, g), do: :ok
  defp generation(_, _), do: {:error, :stale_generation}
  defp put(world, id, s), do: %{world | streams: Map.put(world.streams, id, s)}

  defp apply_observation(world, id, s, %Observation{kind: :session, data: %{state: state}}, now) do
    if state == :active do
      {world, %{s | session: :active}}
    else
      {close(world, id, s, now, :session_inactive),
       %{
         s
         | session: state,
           engaged: nil,
           started_at_ms: nil,
           project_id: nil,
           application: nil,
           resource: nil,
           resource_at_ms: nil,
           resource_seen_at_ms: nil
       }}
    end
  end

  defp apply_observation(
         world,
         id,
         %{session: :active} = s,
         %Observation{kind: :workspace, data: %{project_id: project}},
         now
       ) do
    if s.project_id == project do
      {world, s}
    else
      {close(world, id, s, now, :workspace_changed),
       %{
         s
         | project_id: project,
           application: nil,
           resource: nil,
           resource_at_ms: nil,
           resource_seen_at_ms: nil,
           started_at_ms: if(project && s.engaged == true, do: now, else: nil)
       }}
    end
  end

  defp apply_observation(
         world,
         id,
         %{session: :active} = s,
         %Observation{kind: :activity, data: %{engaged: engaged}},
         now
       ) do
    if engaged do
      {world,
       %{
         s
         | engaged: true,
           started_at_ms: if(s.project_id, do: s.started_at_ms || now, else: nil)
       }}
    else
      {close(world, id, s, now, :idle),
       %{
         s
         | engaged: false,
           started_at_ms: nil,
           application: nil,
           resource: nil,
           resource_at_ms: nil,
           resource_seen_at_ms: nil
       }}
    end
  end

  defp apply_observation(
         world,
         _,
         %{session: :active, engaged: true, project_id: project} = s,
         %Observation{kind: :resource, data: %{project_id: project} = data},
         now
       ) do
    resource = if data.resource_id, do: {data.resource_id, data.revision}, else: nil

    seen = if(resource, do: now, else: nil)

    if s.resource == resource do
      {world, %{s | resource_seen_at_ms: seen}}
    else
      {world, %{s | resource: resource, resource_at_ms: seen, resource_seen_at_ms: seen}}
    end
  end

  defp apply_observation(world, _, s, %Observation{kind: :application, data: data}, _) do
    {world, %{s | application: data.application}}
  end

  defp apply_observation(world, _, s, _, _), do: {world, s}

  defp source_policy(world, stream, %Observation{source_id: source} = observation) do
    if source == world.checkout_source do
      contiguous = observation.sequence == stream.last_sequence + 1

      permitted =
        allowed_observation?(observation, world, source)

      if contiguous and permitted, do: :ok, else: {:error, :checkout_source_not_authorized}
    else
      if observation.kind in [
           :checkout_commit,
           :checkout_backfill,
           :checkout_older,
           :checkout_reconcile,
           :checkout_manifest,
           :checkout_investigation,
           :checkout_verification
         ],
         do: {:error, :checkout_source_not_authorized},
         else: resource_source(stream, observation)
    end
  end

  defp resource_source(s, %Observation{kind: :resource, sequence: sequence, data: data}) do
    if sequence > s.last_sequence + 1 or
         (s.session == :active and s.engaged == true and s.project_id == data.project_id),
       do: :ok,
       else: {:error, :resource_source_not_active}
  end

  defp resource_source(s, %Observation{kind: kind, sequence: sequence, data: data})
       when kind in [:application, :work_sample, :project_status] do
    if sequence == s.last_sequence + 1 and s.session == :active and s.engaged == true and
         s.project_id == data.project_id and
         (kind != :work_sample or s.application == data.sample["application"]),
       do: :ok,
       else: {:error, :work_source_not_active}
  end

  defp resource_source(_, _), do: :ok

  defp close(world, id, %{project_id: p, started_at_ms: start}, now, reason)
       when is_binary(p) and is_integer(start) do
    episode = %Episode{
      source_id: id,
      project_id: p,
      started_at_ms: start,
      ended_at_ms: max(start, now),
      reason: reason
    }

    %{world | episodes: Enum.take([episode | world.episodes], world.episode_limit)}
  end

  defp close(world, _, _, _, _), do: world

  defp replace_grants(grants, world, now) do
    if grants == world.checkout_grants do
      {:ok, world}
    else
      source = world.checkout_source
      generation = world.streams[source].generation

      world =
        if generation do
          {:ok, next} = disconnect(world, source, generation, now)
          next
        else
          world
        end

      {:ok, %{world | checkout_grants: grants}}
    end
  end

  defp open_streams(world, command) do
    for {id, s} <- world.streams,
        s.started_at_ms != nil and s.project_id == command.project_id,
        do: id
  end

  defp allowed_observation?(observation, world, source) do
    case observation do
      %Observation{kind: :heartbeat} ->
        true

      %Observation{kind: kind, data: data}
      when kind in [:checkout_reconcile, :checkout_manifest, :checkout_investigation] ->
        checkout_authorized?(world, source, data.project_id)

      %Observation{kind: kind, data: data}
      when kind in [
             :project_status,
             :checkout_commit,
             :checkout_backfill,
             :checkout_older,
             :checkout_verification,
             :work_sample
           ] ->
        checkout_authorized?(world, source, data.project_id) and
          (kind == :project_status or
             (is_nil(data.sample["application"]) and is_binary(data.sample["representation"])))

      _ ->
        false
    end
  end
end
