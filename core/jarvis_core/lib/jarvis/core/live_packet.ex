defmodule Jarvis.LivePacket do
  @moduledoc "Bind live measurements before deriving or validating any relationship."
  alias Jarvis.Contract
  alias Jarvis.Core.ActivitySupport
  alias Jarvis.Core.ActivitySupport.Event

  def measure(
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
      last = List.last(events)

      measured = %{
        window: window,
        observed_us: last.observed_us,
        role: last.role,
        count: length(events)
      }

      {:ok, Map.put(derive(events, context), :measured, measured)}
    else
      _ -> {:error, :invalid_context}
    end
  end

  def measure(_, _, _, _), do: {:error, :invalid_packet}

  defp observed?(%Event{context: context, basis: :observed, observed_us: time} = event, context) do
    Contract.sequence?(time) and ActivitySupport.valid_event?(event) and
      (event.role not in [:gap, :focus] or is_nil(event.target))
  end

  defp observed?(_, _), do: false

  # Only the most recent material sequence can explain the current action.
  defp derive(events, context) do
    case events |> Enum.reject(&(&1.role == :frame)) |> Enum.take(-3) do
      [%{role: :invoke}, %{role: :blocker}, %{role: :invoke}] = selected ->
        validate(:retry, Enum.map(selected, & &1.ref), context, events)

      selected ->
        case Enum.take(selected, -2) do
          [%{role: :invoke} = a, %{role: :queue_ack} = b] ->
            validate(:queued, [a.ref, b.ref], context, events)

          _ ->
            unresolved()
        end
    end
  end

  def validate(relation, refs, context, events) do
    case ActivitySupport.check(relation, refs, context, events) do
      {:ok, value} -> value
      _ -> unresolved()
    end
  end

  defp unresolved, do: %{relation: :unresolved, completion: :unknown, refs: [], frame_refs: []}
end
