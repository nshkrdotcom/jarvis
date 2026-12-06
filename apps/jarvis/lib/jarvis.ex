defmodule Jarvis do
  @moduledoc """
  A host-embedded, platform-independent cognitive runtime.

  V0 owns only deterministic, volatile state. The host owns authentication,
  sensor lifecycles, presentation, native capabilities and execution. This API
  is for trusted Elixir code, not a wire protocol or isolation mechanism.

  Start an instance explicitly (prefer a host supervision tree). Each instance
  has its own registered sources, projects and bounded history.
  """
  @type server :: GenServer.server()
  @type result :: :ok | {:error, atom()}

  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: Keyword.get(opts, :id, Keyword.get(opts, :name, __MODULE__)),
      start: {__MODULE__, :start_link, [opts]},
      type: :worker
    }
  end

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []), do: Jarvis.Runtime.start_link(opts)

  @doc "Open a registered source and obtain a fresh runtime-issued generation."
  @spec connect_source(server(), String.t()) :: {:ok, String.t()} | {:error, atom()}
  def connect_source(server, source_id), do: GenServer.call(server, {:connect, source_id})

  @doc "Invalidate a source generation and close its observed focus interval."
  @spec disconnect_source(server(), String.t(), String.t()) :: result()
  def disconnect_source(server, source_id, generation),
    do: GenServer.call(server, {:disconnect, source_id, generation})

  @doc "Admit a canonical observation. No raw capture payloads are accepted."
  @spec ingest(server(), Jarvis.Observation.t()) :: result()
  def ingest(server, observation), do: GenServer.call(server, {:ingest, observation})

  @doc "Read the minimal host projection; never broadcast this without host policy."
  @spec snapshot(server()) :: map()
  def snapshot(server), do: GenServer.call(server, :snapshot)

  @doc "Resolve a typed command to read-only information or a non-authorizing proposal."
  @spec command(server(), Jarvis.Command.t()) ::
          {:ok, map() | Jarvis.Proposal.t()} | {:error, atom()}
  def command(server, command), do: GenServer.call(server, {:command, command})

  @doc "Stop admitting observations and proposals; invalidate source generations."
  @spec pause(server()) :: :ok
  def pause(server), do: GenServer.call(server, :pause)

  @doc "Resume the runtime. The host must reconnect each source."
  @spec resume(server()) :: :ok
  def resume(server), do: GenServer.call(server, :resume)
end
