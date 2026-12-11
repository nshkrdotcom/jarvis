defmodule Jarvis.Contracts.Canonical do
  @moduledoc """
  The paired journal's bounded field encoding (0710). UTF-8 strings are
  binaries. Use `{:bytes, binary}` for hashes, file bytes and encoded cursors.
  """

  @max_bytes 256 * 1024

  def encode(value) do
    {data, _remaining} = field(value, 0, @max_bytes)
    {:ok, IO.iodata_to_binary(data)}
  catch
    {:encoding_error, reason} -> {:error, reason}
  end

  defp field(_, depth, _) when depth > 12, do: invalid()
  defp field(nil, _, budget), do: take(<<0>>, budget)
  defp field(false, _, budget), do: take(<<1>>, budget)
  defp field(true, _, budget), do: take(<<2>>, budget)

  defp field(i, _, budget)
       when is_integer(i) and i in -9_223_372_036_854_775_808..9_223_372_036_854_775_807,
       do: take(<<3, i::signed-big-64>>, budget)

  defp field({:bytes, bytes}, _, budget) when is_binary(bytes), do: blob(4, bytes, budget)

  defp field(text, _, budget) when is_binary(text) do
    encoded = blob(5, text, budget)
    if String.valid?(text), do: encoded, else: invalid()
  end

  defp field(list, depth, budget) when is_list(list) and length(list) <= 256 do
    sequence(6, length(list), list, depth, budget)
  end

  defp field(map, depth, budget)
       when is_map(map) and not is_struct(map) and map_size(map) <= 256 do
    if Enum.all?(Map.keys(map), &is_binary/1) do
      fields =
        map |> Enum.sort_by(&elem(&1, 0)) |> Enum.flat_map(fn {key, value} -> [key, value] end)

      sequence(7, map_size(map), fields, depth, budget)
    else
      invalid()
    end
  end

  defp field(_, _, _), do: invalid()

  defp sequence(tag, count, values, depth, budget) do
    {header, remaining} = take(<<tag, count::32>>, budget)
    {children, rest} = Enum.map_reduce(values, remaining, &field(&1, depth + 1, &2))
    {[header, children], rest}
  end

  defp blob(tag, data, budget) do
    size = byte_size(data)
    if size + 5 > budget, do: throw({:encoding_error, :too_large})
    {[<<tag, size::32>>, data], budget - size - 5}
  end

  defp take(data, budget) do
    remaining = budget - byte_size(data)
    if remaining < 0, do: throw({:encoding_error, :too_large})
    {data, remaining}
  end

  defp invalid, do: throw({:encoding_error, :invalid_encoding})
end
