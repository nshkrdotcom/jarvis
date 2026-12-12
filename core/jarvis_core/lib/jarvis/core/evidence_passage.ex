defmodule Jarvis.Core.EvidencePassage do
  @moduledoc "Bounded, byte-exact excerpts of original UTF-8 evidence."

  def terms(question) when is_binary(question) do
    Regex.scan(~r/[\p{L}\p{N}\p{M}]+/u, question)
    |> List.flatten()
    |> Enum.filter(&(byte_size(&1) in 2..64))
    |> Enum.uniq_by(&fold/1)
    |> Enum.take(8)
  end

  def matching(bytes, terms, limit)
      when is_binary(bytes) and is_list(terms) and is_integer(limit) and limit > 0 do
    if String.valid?(bytes) do
      # Tokenize original byte ranges, then fold tokens for comparison. Never
      # apply offsets in the normalized string to the original evidence.
      wanted = MapSet.new(terms, &fold/1)

      groups =
        Regex.scan(~r/[\p{L}\p{N}\p{M}]+/u, bytes, return: :index)
        |> Enum.map(fn [{start, length}] ->
          {fold(binary_part(bytes, start, length)), {start, length}}
        end)
        |> Enum.filter(fn {token, _} -> MapSet.member?(wanted, token) end)
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
        |> Enum.map(fn {token, matches} -> {length(matches), -byte_size(token), hd(matches)} end)

      best =
        best_match(groups)

      case best do
        {start, length} when length <= limit -> around(bytes, start, length, limit)
        _ -> nil
      end
    end
  end

  defp fold(token),
    do: token |> String.normalize(:nfd) |> String.downcase() |> String.replace(~r/\p{M}/u, "")

  def prefix(bytes, limit) when is_binary(bytes) and is_integer(limit) and limit > 0 do
    if String.valid?(bytes) and byte_size(bytes) > 0, do: around(bytes, 0, 0, limit)
  end

  defp around(bytes, start, length, limit) do
    size = byte_size(bytes)
    before = if size <= limit, do: start, else: min(start, div(limit - length, 3))
    lo = boundary_forward(bytes, start - before, size)
    hi = boundary_back(bytes, min(size, lo + limit))

    if hi >= start + length and hi > lo do
      %{
        bytes: binary_part(bytes, lo, hi - lo),
        extent: [lo, hi],
        complete: lo == 0 and hi == size
      }
    end
  end

  defp continuation?(bytes, pos), do: Bitwise.band(:binary.at(bytes, pos), 0xC0) == 0x80
  defp boundary_forward(_, pos, size) when pos >= size, do: size

  defp boundary_forward(bytes, pos, size) do
    if continuation?(bytes, pos), do: boundary_forward(bytes, pos + 1, size), else: pos
  end

  defp boundary_back(bytes, pos) when pos == byte_size(bytes) or pos == 0, do: pos

  defp boundary_back(bytes, pos) do
    if continuation?(bytes, pos), do: boundary_back(bytes, pos - 1), else: pos
  end

  defp best_match(groups) do
    case Enum.min_by(groups, & &1, fn -> nil end) do
      {_, _, match} -> match
      nil -> nil
    end
  end
end
