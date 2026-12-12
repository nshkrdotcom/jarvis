defmodule Jarvis.LivePacket do
  @moduledoc "Bind live measurements before deriving or validating any relationship."
  alias Jarvis.Contract
  alias Jarvis.Core.ActivitySupport
  alias Jarvis.Core.ActivitySupport.Event

  def validate_input(
        %{events: [%Event{context: {scope, window, epoch} = context} | _] = events} = packet,
        scope,
        epoch,
        locator
      )
      when map_size(packet) == 1 and is_list(events) and length(events) in 1..128 do
    with true <- Contract.id?(scope) and Contract.id?(window) and Contract.sequence?(epoch),
         true <- window == locator or locator == :foreground,
         true <- Enum.all?(events, &observed?(&1, context)),
         true <- Enum.uniq_by(events, & &1.ref) == events do
      :ok
    else
      _ -> {:error, :invalid_context}
    end
  end

  def validate_input(_, _, _, _), do: {:error, :invalid_packet}

  # Keep only a short, monotonic-time-bounded history. A later page cannot
  # refresh the lifetime of an earlier observation. Order is receipt order.
  def advance(previous, events, now) do
    history =
      previous
      |> Enum.filter(fn {seen, _} -> seen + 120_000 > now end)
      |> Enum.concat(Enum.map(events, &{now, &1}))
      |> Enum.take(-128)

    recent = Enum.map(history, &elem(&1, 1))
    last = List.last(events)
    window = elem(last.context, 1)
    context = current_segment(recent, last.context)

    measured = %{
      window: window,
      observed_us: last.observed_us,
      role: last.role,
      count: length(events),
      recent: recent |> Enum.take(-8) |> Enum.map(&summary/1)
    }

    result = Map.put(derive(context, last.context), :measured, measured)
    {history, action_context(context), result}
  end

  # Classification concerns the latest action. Include at most the previous
  # attempt and blocker for a new invocation, or the latest invocation for
  # a response. Keep the longer sequence in the measured view.
  defp action_context([]), do: []

  defp action_context(events) do
    case List.last(events).role do
      role when role in [:queue_ack, :blocker] -> Enum.take(events, -2)
      _ -> Enum.take(events, -3)
    end
  end

  defp summary(event) do
    %{
      role: event.role,
      window: elem(event.context, 1),
      observed_us: event.observed_us,
      ref: event.ref
    }
  end

  defp current_segment(events, context) do
    events
    |> Enum.reverse()
    |> Enum.take_while(&(&1.context == context and &1.role not in [:gap, :focus]))
    |> Enum.reverse()
  end

  defp observed?(%Event{context: context, basis: :observed, observed_us: time} = event, context) do
    Contract.sequence?(time) and ActivitySupport.valid_event?(event) and
      (event.role not in [:gap, :focus] or is_nil(event.target))
  end

  defp observed?(_, _), do: false

  # Only the most recent material sequence can explain the current action.
  defp derive(events, context) do
    recent = events |> Enum.reject(&(&1.role == :frame)) |> Enum.take(-3)

    case Enum.reverse(recent) do
      [%{role: :invoke}, %{role: :blocker}, %{role: :invoke}] ->
        support(:retry, recent, context, events)

      [%{role: :queue_ack}, %{role: :invoke} | _] ->
        support(:queued, Enum.take(recent, -2), context, events)

      _ ->
        unresolved()
    end
  end

  def validate(relation, refs, context, events) do
    case derive(events, context) do
      %{relation: ^relation, refs: ^refs} = supported -> supported
      _ -> unresolved()
    end
  end

  defp support(relation, selected, context, events) do
    case ActivitySupport.check(relation, Enum.map(selected, & &1.ref), context, events) do
      {:ok, value} -> value
      _ -> unresolved()
    end
  end

  defp unresolved, do: %{relation: :unresolved, completion: :unknown, refs: [], frame_refs: []}
end
