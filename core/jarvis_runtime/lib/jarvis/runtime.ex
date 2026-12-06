defmodule Jarvis.Runtime do
  @moduledoc false
  use GenServer
  alias Jarvis.Core.World

  def start_link(opts) do
    name = Keyword.take(opts, [:name])
    GenServer.start_link(__MODULE__, opts, name)
  end

  @impl GenServer
  def init(opts) do
    clock = Keyword.get(opts, :clock, fn -> System.monotonic_time(:millisecond) end)

    with true <- is_function(clock, 0),
         {:ok, world} <- World.new(opts) do
      {:ok, %{world: world, clock: clock}}
    else
      _ -> {:stop, :invalid_configuration}
    end
  end

  @impl GenServer
  def handle_call({:connect, source_id}, _from, state) do
    generation = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

    case World.connect(state.world, source_id, generation, state.clock.()) do
      {:ok, world} -> {:reply, {:ok, generation}, %{state | world: world}}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:disconnect, source_id, generation}, _from, state) do
    transition(World.disconnect(state.world, source_id, generation, state.clock.()), state)
  end

  def handle_call({:ingest, observation}, _from, state) do
    transition(World.ingest(state.world, observation, state.clock.()), state)
  end

  def handle_call({:command, command}, _from, state) do
    {:reply, World.command(state.world, command), state}
  end

  def handle_call(:snapshot, _from, state), do: {:reply, World.snapshot(state.world), state}

  def handle_call(:pause, _from, state),
    do: {:reply, :ok, %{state | world: World.pause(state.world, state.clock.())}}

  def handle_call(:resume, _from, state),
    do: {:reply, :ok, %{state | world: World.resume(state.world)}}

  def handle_call(_, _from, state), do: {:reply, {:error, :unknown_request}, state}

  # Error paths never retain rejected payloads or echo them into replies.
  defp transition({:ok, world}, state), do: {:reply, :ok, %{state | world: world}}
  defp transition({:error, reason}, state), do: {:reply, {:error, reason}, state}
end
