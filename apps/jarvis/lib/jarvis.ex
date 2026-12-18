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

  @doc "Reserve the declared page bounds before I/O. A lease owner may nominate the local process that will actually read the raw input."
  def reserve_page(i, lease, spec, input \\ self()),
    do: GenServer.call(i, {:reserve, lease, spec, input})

  def begin_read(i, ticket), do: GenServer.call(i, {:begin_read, ticket})
  def release_page(i, ticket), do: GenServer.call(i, {:release, ticket})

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

  @doc "Send a supported owner operation without blocking the host session. The caller owns the OTP request id and must implement the existing read-permit callback for semantic requests."
  def request_owner(i, operation, actor, nonce),
    do: :gen_server.send_request(i, view_request(operation, actor, nonce))

  defp view_request({:collection, scope}, _actor, _nonce), do: {:collection, scope}

  defp view_request({:working, scope}, _actor, _nonce) do
    {:current_work, scope}
  end

  defp view_request({kind, scope, request}, actor, _nonce) when kind in [:timeline, :corpus] do
    {kind, scope, Map.put(request, :actor, actor)}
  end

  defp view_request({kind, scope, question}, actor, nonce)
       when kind in [:semantic_answer, :synthesize_answer] do
    {kind, scope, question, actor, nonce}
  end

  defp view_request({:correct_task, _, _, _, _} = handle, _actor, _nonce) do
    handle
  end

  defp view_request({:select_memory, _, _, _, _} = handle, _actor, _nonce) do
    handle
  end

  defp view_request({:resume_task, _, _, _, _} = handle, _actor, _nonce) do
    handle
  end

  defp view_request({:answer, _, _} = handle, _actor, _nonce) do
    handle
  end

  defp view_request(_, _, _), do: :unsupported_owner_request

  def child_spec(%{owner: _} = opts),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, type: :worker}

  @doc "Start the current journal-backed profile authority."
  def start_link(%{owner: _} = opts), do: Jarvis.ProfileGate.start_link(opts)
end
