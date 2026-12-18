defmodule Jarvis.Intake do
  @moduledoc """
  Instance-local reservation state for the fresh profile gate. The gate owns
  this value and supplies authenticated caller PIDs and monotonic times.
  Reserve before a source reads. Register a downstream holder before sending
  the page. Each holder releases only after dropping its copy or a confirmed
  process DOWN. No page body or evidence identifier belongs in this state.
  """

  defstruct tickets: %{}, waiters: []
  @wait_ms 1_000
  @read_ms 5_000
  @wire_page 512 * 1024
  @decoded_page 256 * 1024
  @budget 1024 * 1024

  defguardp valid_page(wire, decoded)
            when is_integer(wire) and wire in 1..@wire_page and is_integer(decoded) and
                   decoded in 0..@decoded_page

  # The gate authenticates one current lease per stream. Keep only the call
  # handle and size bounds. Never queue another request behind the same lease.
  def request(state, stream, lease, {reader, _} = from, input, wire, decoded, now)
      when is_reference(lease) and is_pid(reader) and is_pid(input) and valid_page(wire, decoded) and
             is_integer(now) do
    if occupied?(state, lease) or Enum.any?(state.waiters, &(&1.lease == lease)) do
      {:error, :busy}
    else
      waiter = %{
        stream: stream,
        lease: lease,
        from: from,
        input: input,
        wire: wire,
        decoded: decoded,
        deadline: now + @wait_ms
      }

      {:ok, %{state | waiters: state.waiters ++ [waiter]}}
    end
  end

  def request(_, _, _, _, _, _, _, _), do: {:error, :invalid_request}

  # Oldest eligible request wins. Smaller requests can use remaining bytes
  # while an older, larger one keeps its place. Expiry precedes reallocation.
  def dispatch(state, leases, now) do
    initial = {expire(%{state | waiters: []}, now), []}

    Enum.reduce(state.waiters, initial, fn waiter, {acc, replies} ->
      case grant(acc, waiter, leases, now) do
        :wait -> {%{acc | waiters: [waiter | acc.waiters]}, replies}
        {:reply, result, next} -> {next, [{waiter.from, result} | replies]}
      end
    end)
    |> then(fn {next, replies} ->
      {%{next | waiters: Enum.reverse(next.waiters)}, Enum.reverse(replies)}
    end)
  end

  defp grant(state, w, leases, now) do
    {reader, _} = w.from

    cond do
      leases[w.stream] != {reader, w.lease} or not Process.alive?(w.input) ->
        {:reply, {:error, :stale_epoch}, state}

      w.deadline <= now ->
        {:reply, {:error, :busy}, state}

      full?(usage(state), w.wire, w.decoded) ->
        :wait

      true ->
        token = make_ref()

        ticket = %{
          lease: w.lease,
          reader: reader,
          input: w.input,
          consumer: nil,
          wire: w.wire,
          decoded: w.decoded,
          phase: :reserved,
          deadline: now + @read_ms,
          revoked: false
        }

        {:reply, {:ok, token}, put_in(state.tickets[token], ticket)}
    end
  end

  defp occupied?(state, lease),
    do: Enum.any?(state.tickets, fn {_, ticket} -> ticket.lease == lease end)

  def begin_read(state, token, input, now) when is_pid(input) and is_integer(now) do
    case state.tickets[token] do
      %{phase: :reserved, input: ^input, deadline: deadline} = ticket when deadline > now ->
        {:ok, put_in(state.tickets[token], %{ticket | phase: :reading})}

      %{phase: :reserved, deadline: deadline} when deadline <= now ->
        {:error, :expired, expire(state, now)}

      _ ->
        {:error, :stale_ticket, state}
    end
  end

  def attach_consumer(state, token, reader, consumer, now)
      when is_pid(reader) and is_pid(consumer) and reader != consumer and is_integer(now) do
    case state.tickets[token] do
      %{phase: :reading, revoked: false, reader: ^reader, deadline: deadline} = ticket
      when deadline > now ->
        {:ok, put_in(state.tickets[token], %{ticket | phase: :forwarded, consumer: consumer})}

      _ ->
        {:error, :stale_ticket, state}
    end
  end

  def release(state, token, holder) when is_pid(holder) do
    case state.tickets[token] do
      %{phase: :reserved, reader: ^holder} ->
        forget_ticket(state, token)

      %{phase: :reserved, input: ^holder} ->
        forget_ticket(state, token)

      %{reader: reader, input: input, consumer: consumer} = ticket
      when holder == reader or holder == input or holder == consumer ->
        # The direct source path has the same reader and input PID. The HTTP
        # path keeps the real request PID separately across worker termination.
        next =
          Enum.reduce([:reader, :input, :consumer], ticket, fn key, acc ->
            if acc[key] == holder, do: Map.put(acc, key, nil), else: acc
          end)

        if is_nil(next.reader) and is_nil(next.input) and is_nil(next.consumer),
          do: forget_ticket(state, token),
          else: put_in(state.tickets[token], next)

      _ ->
        state
    end
  end

  def owner_down(state, holder) when is_pid(holder) do
    Enum.reduce(Map.keys(state.tickets), state, &release(&2, &1, holder))
  end

  def invalidate(state, lease) do
    Enum.reduce(state.tickets, state, fn
      {token, %{lease: ^lease, phase: :reserved}}, acc ->
        forget_ticket(acc, token)

      {token, %{lease: ^lease} = ticket}, acc ->
        put_in(acc.tickets[token], %{ticket | revoked: true})

      _, acc ->
        acc
    end)
  end

  def expire(state, now) do
    Enum.reduce(state.tickets, state, fn
      {token, %{phase: :reserved, deadline: deadline}}, acc when deadline <= now ->
        forget_ticket(acc, token)

      _, acc ->
        acc
    end)
  end

  def usage(state) do
    Enum.reduce(state.tickets, %{pages: 0, wire: 0, decoded: 0}, fn {_, t}, n ->
      %{pages: n.pages + 1, wire: n.wire + t.wire, decoded: n.decoded + t.decoded}
    end)
  end

  defp forget_ticket(state, token), do: %{state | tickets: Map.delete(state.tickets, token)}

  defp full?(used, wire, decoded) do
    used.pages >= 4 or used.wire + used.decoded + wire + decoded > @budget
  end
end
