defmodule Jarvis.LivePacket do
  @moduledoc "Resolve a bounded packet without accepting prose or inferring completion."
  alias Jarvis.Contract
  alias Jarvis.Core.ActivitySupport
  alias Jarvis.Core.ActivitySupport.Event

  def reduce(%{events: events, relation: relation, refs: refs} = packet, scope, epoch)
      when map_size(packet) == 3 and is_list(events) and length(events) in 1..128 and
             relation in [:retry, :queued, :unresolved] and is_list(refs) and length(refs) <= 3 do
    with true <- Enum.all?(refs, &Contract.id?/1),
         [%Event{context: {^scope, _, ^epoch} = context} | _] <- events,
         true <-
           current_context?(context, epoch),
         true <- Enum.all?(events, &match?(%Event{context: ^context}, &1)),
         true <- Enum.all?(events, &ActivitySupport.valid_event?/1),
         true <- Enum.uniq_by(events, & &1.ref) == events do
      case ActivitySupport.check(relation, refs, context, events) do
        {:ok, value} -> {:ok, value}
        _ -> {:ok, %{relation: :unresolved, completion: :unknown, refs: [], frame_refs: []}}
      end
    else
      _ -> {:error, :invalid_context}
    end
  end

  def reduce(_, _, _), do: {:error, :invalid_packet}

  defp current_context?(context, epoch) do
    Contract.id?(elem(context, 0)) and Contract.id?(elem(context, 1)) and
      Contract.sequence?(epoch)
  end
end
