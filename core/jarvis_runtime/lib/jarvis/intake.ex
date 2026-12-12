defmodule Jarvis.Intake do
  @moduledoc """
  Instance-local reservation state for the fresh profile gate. The gate owns
  this value and supplies authenticated caller PIDs and monotonic times.
  Reserve before a source reads. Register a downstream holder before sending
  the page. Each holder releases only after dropping its copy or a confirmed
  process DOWN. No page body or evidence identifier belongs in this state.
  """

  defstruct tickets: %{}
  @page 256 * 1024
  @budget 4 * @page

  defguardp valid_page(wire, decoded)
            when is_integer(wire) and wire in 1..@page and is_integer(decoded) and
                   decoded in 0..@page

  def reserve(state, lease, reader, wire, decoded, deadline, now)
      when is_reference(lease) and is_pid(reader) and valid_page(wire, decoded) and
             is_integer(deadline) and is_integer(now) do
    state = expire(state, now)
    used = usage(state)

    cond do
      deadline <= now ->
        {:error, :expired, state}

      Enum.any?(state.tickets, fn {_, ticket} -> ticket.lease == lease end) ->
        {:error, :busy, state}

      full?(used, wire, decoded) ->
        {:error, :busy, state}

      true ->
        token = make_ref()

        ticket = %{
          lease: lease,
          reader: reader,
          consumer: nil,
          wire: wire,
          decoded: decoded,
          phase: :reserved,
          deadline: deadline,
          revoked: false
        }

        {:ok, token, put_in(state.tickets[token], ticket)}
    end
  end

  def reserve(state, _, _, _, _, _, _), do: {:error, :invalid_request, state}

  def begin_read(state, token, reader, now) when is_pid(reader) and is_integer(now) do
    case state.tickets[token] do
      %{phase: :reserved, reader: ^reader, deadline: deadline} = ticket when deadline > now ->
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
      %{reader: ^holder} = ticket -> drop_holder(state, token, %{ticket | reader: nil})
      %{consumer: ^holder} = ticket -> drop_holder(state, token, %{ticket | consumer: nil})
      _ -> state
    end
  end

  defp drop_holder(state, token, %{reader: nil, consumer: nil}), do: forget_ticket(state, token)
  defp drop_holder(state, token, ticket), do: put_in(state.tickets[token], ticket)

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
