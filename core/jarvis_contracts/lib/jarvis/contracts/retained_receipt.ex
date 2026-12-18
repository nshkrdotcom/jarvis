defmodule Jarvis.Contracts.RetainedReceipt do
  @moduledoc """
  A sealed page has one disposition per item or a single retirement reason.
  The journal frontier may be beyond the submitted page after lost delivery.
  """
  alias Jarvis.Contracts.EvidenceIdentity
  alias EvidenceIdentity.{Gap, Checkpoint}

  @enforce_keys [:status, :first_seq, :end_seq, :next_seq, :frontier_checkpoint, :dispositions]
  defstruct @enforce_keys ++ [:retirement]

  # Lost delivery can repeat an earlier range, but no receipt can bridge a
  # hole in the submitted stream or move the acknowledged frontier back.
  defguardp valid_frontier(first, last, position, next)
            when first in 1..9_223_372_036_854_775_807 and
                   next in 1..9_223_372_036_854_775_807 and
                   is_integer(last) and first <= last and last < next and
                   is_integer(position) and first <= position and position <= next

  def advance(
        %__MODULE__{
          first_seq: first,
          end_seq: last,
          next_seq: next,
          frontier_checkpoint: checkpoint
        } = receipt,
        %{first: first, last: last, following: following, items: items},
        %{next_seq: position, checkpoint: _} = cursor
      )
      when valid_frontier(first, last, position, next) and
             is_binary(checkpoint) and byte_size(checkpoint) <= 4096 and
             is_list(items) and length(items) in 1..32 do
    if consistent?(receipt, following, cursor) and covers?(receipt, items) do
      {:ok, %{cursor | next_seq: next, checkpoint: checkpoint}}
    else
      {:error, :receipt_conflict}
    end
  end

  def advance(_, _, _), do: {:error, :receipt_conflict}

  defp consistent?(
         %{next_seq: next, end_seq: last, frontier_checkpoint: checkpoint} = receipt,
         following,
         cursor
       ) do
    same = next != cursor.next_seq or checkpoint == cursor.checkpoint
    # Retired positions no longer retain a digest for comparing submitted bytes.
    same and (receipt.status == :retired or next > last + 1 or checkpoint == following)
  end

  defp covers?(%{status: :retired, retirement: reason, dispositions: []}, _),
    do: reason in [:restore_loss, :withdrawn, :compacted_prefix]

  defp covers?(%{status: :committed, retirement: nil} = receipt, items),
    do: positions(items, receipt.dispositions, receipt.first_seq) == receipt.end_seq + 1

  defp covers?(_, _), do: false

  defp positions([], [], next), do: next

  defp positions(
         [%Gap{reason: reason, count: count} | items],
         [%{seq: seq, end_seq: last, status: :gap, artifact: nil, reason: reason} | rows],
         seq
       )
       when is_nil(count) or (is_integer(count) and count > 0) do
    if last == seq + (count || 1) - 1, do: positions(items, rows, last + 1)
  end

  defp positions(
         [%Checkpoint{} | items],
         [%{seq: seq, end_seq: seq, status: :checkpoint, artifact: nil} | rows],
         seq
       ),
       do: positions(items, rows, seq + 1)

  defp positions(
         [%EvidenceIdentity{} | items],
         [%{seq: seq, end_seq: seq, status: status, artifact: id} | rows],
         seq
       ) do
    if artifact?(status, id), do: positions(items, rows, seq + 1)
  end

  defp positions(_, _, _), do: :conflict

  defp artifact?(:retired, nil), do: true

  defp artifact?(status, id) when status in [:accepted, :duplicate] and is_binary(id),
    do: Regex.match?(~r/\A[0-9a-f]{32}\z/, id)

  defp artifact?(_, _), do: false
end
