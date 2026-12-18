defmodule Jarvis do
  @moduledoc "Platform-neutral, explicitly hosted cognitive runtime. This trusted in-VM API is not a wire protocol or security sandbox."
  @type server :: GenServer.server()

  def register_host(i, cap, sessions, sources, controller),
    do: GenServer.call(i, {:register, cap, sessions, sources, controller})

  def collection_state(i, frame), do: GenServer.call(i, {:controller, frame})
  def gate_health(i), do: GenServer.call(i, :health)

  def delegate_source(i, pid, scope, source, stream),
    do: GenServer.call(i, {:delegate, pid, {scope, source, stream}})

  def open_source(i, token), do: GenServer.call(i, {:open, token})
  def reserve_page(i, lease, spec), do: GenServer.call(i, {:reserve, lease, spec})
  def begin_read(i, ticket), do: GenServer.call(i, {:begin_read, ticket})
  def release_page(i, ticket), do: GenServer.call(i, {:release, ticket})

  def observe_live(i, ticket, first, packet),
    do: GenServer.call(i, {:observe_live, ticket, first, packet})

  def admit(i, ticket, seq, previous, following, items),
    do: GenServer.call(i, {:admit, ticket, seq, previous, following, items})

  def maintenance_enter(i), do: GenServer.call(i, :maintenance_enter)
  def maintenance_leave(i), do: GenServer.call(i, :maintenance_leave)

  def correct_task(i, scope, task, expected, correction),
    do: GenServer.call(i, {:correct_task, scope, task, expected, correction})

  def select_memory(i, scope, task, revision, claim),
    do: GenServer.call(i, {:select_memory, scope, task, revision, claim})

  def resume_task(i, scope, task, cut, until_us),
    do: GenServer.call(i, {:resume_task, scope, task, cut, until_us})

  def answer(i, scope, question), do: GenServer.call(i, {:answer, scope, question})
  def collection(i, scope), do: GenServer.call(i, {:collection, scope})
  def current_work(i, scope), do: GenServer.call(i, {:current_work, scope})
  def timeline(i, scope, request), do: GenServer.call(i, {:timeline, scope, request})
  def corpus(i, scope, request), do: GenServer.call(i, {:corpus, scope, request})
  def current_activity(i), do: GenServer.call(i, :current_activity)
  def editor_history(i, query \\ nil), do: GenServer.call(i, {:editor_history, query})
  def live_view(i, handle), do: GenServer.call(i, {:view, handle})

  def child_spec(%{owner: _} = opts),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, type: :worker}

  @doc "Start the current journal-backed profile authority."
  def start_link(%{owner: _} = opts), do: Jarvis.ProfileGate.start_link(opts)
end
