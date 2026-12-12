defmodule Jarvis.Core.ActivitySupport do
  @moduledoc """
  Evidence sufficiency for the P0 retry and queue relations in a frozen packet.
  The context builder supplies ordered, permission-checked normalized events.
  The completion supplies a proposed relation and request-local refs. A useful
  proposal still needs separately validated text and a current release fence.
  """

  defmodule Event do
    @moduledoc """
    A reference into one packet. Context identifies scope, window incarnation
    and live epoch. A target identifies the same operation across its control
    and response. An unresolved association has a nil target. Vision findings
    point to the original frame from which the finding was made.
    """
    @enforce_keys [:ref, :context, :occurrence, :role, :target, :basis]
    defstruct @enforce_keys ++ [observed_us: nil]
  end

  alias Jarvis.Contract

  def check(relation, refs, {scope, window, epoch} = context, events)
      when relation in [:retry, :queued] and is_list(events) and length(events) in 1..128 and
             is_list(refs) and length(refs) in 2..3 do
    with true <- Contract.id?(scope) and Contract.id?(window) and Contract.sequence?(epoch),
         true <- Enum.all?(events, &valid_event?/1),
         true <- Enum.uniq_by(events, & &1.ref) == events,
         selected = Enum.filter(events, &(&1.ref in refs)),
         true <- Enum.map(selected, & &1.ref) == refs,
         true <- matches?(relation, selected),
         interval = through_refs(events, hd(refs), List.last(refs)),
         true <- Enum.all?(interval, &(&1.context == context and &1.role not in [:focus, :gap])),
         true <- coherent?(selected, interval),
         {:ok, frames} <- supporting_frames(selected, interval) do
      {:ok,
       %{
         relation: relation,
         class: :inferred,
         refs: refs,
         frame_refs: frames,
         completion: :unknown
       }}
    else
      _ -> {:error, :insufficient_evidence}
    end
  end

  def check(_, _, _, _), do: {:error, :insufficient_evidence}

  @doc false
  def valid_event?(%Event{
        ref: ref,
        occurrence: occurrence,
        role: role,
        target: target,
        basis: basis
      }) do
    Contract.id?(ref) and Contract.id?(occurrence) and (is_nil(target) or Contract.id?(target)) and
      role in [:focus, :invoke, :blocker, :queue_ack, :frame, :gap, :interaction] and
      valid_basis?(basis)
  end

  def valid_event?(_), do: false

  @doc "Replace private target identifiers with request-local equality labels."
  def model_rows(events) do
    targets =
      events
      |> Enum.map(& &1.target)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.with_index(1)
      |> Map.new(fn {id, n} -> {id, "t#{n}"} end)

    Enum.map(events, fn e ->
      %{
        ref: e.ref,
        role: Atom.to_string(e.role),
        target: targets[e.target],
        basis: if(e.basis == :observed, do: "observed", else: "inferred")
      }
    end)
  end

  defp valid_basis?(:observed), do: true
  defp valid_basis?({:vision, ref}), do: Contract.id?(ref)
  defp valid_basis?(_), do: false

  defp matches?(:retry, [
         %Event{role: :invoke, basis: :observed},
         %Event{role: :blocker},
         %Event{role: :invoke, basis: :observed}
       ]),
       do: true

  defp matches?(:queued, [%Event{role: :invoke, basis: :observed}, %Event{role: :queue_ack}]),
    do: true

  defp matches?(_, _), do: false

  defp through_refs(events, first, last) do
    [start | tail] = Enum.drop_while(events, &(&1.ref != first))
    {middle, [stop | _]} = Enum.split_while(tail, &(&1.ref != last))
    [start | middle] ++ [stop]
  end

  defp coherent?([first | _] = selected, interval) do
    target = first.target
    # An extra invocation or a conflicting response in the same window can
    # break the proposed chain. Leave this narrow relation unresolved.
    material = Enum.filter(interval, &(&1.role in [:invoke, :blocker, :queue_ack]))

    target != nil and Enum.all?(selected, &(&1.target == target)) and
      Enum.uniq_by(selected, & &1.occurrence) == selected and material == selected
  end

  defp supporting_frames(selected, interval) do
    Enum.reduce_while(selected, {:ok, []}, fn
      %Event{basis: :observed}, acc ->
        {:cont, acc}

      %Event{basis: {:vision, frame_ref}} = finding, {:ok, acc} ->
        earlier = Enum.take_while(interval, &(&1.ref != finding.ref))

        case Enum.find(earlier, &(&1.ref == frame_ref)) do
          %Event{role: :frame, basis: :observed, occurrence: occurrence}
          when occurrence == finding.occurrence ->
            {:cont, {:ok, acc ++ [frame_ref]}}

          _ ->
            {:halt, {:error, :insufficient_evidence}}
        end
    end)
  end
end
