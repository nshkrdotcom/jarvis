defmodule Jarvis.Contract do
  @moduledoc false

  @max_id_bytes 64
  @max_sequence 9_223_372_036_854_775_807

  # Opaque IDs are assigned by trusted host configuration; never pass a title,
  # path, typed text, email address or other content as an identifier.
  @spec id?(term()) :: boolean()
  def id?(value) when is_binary(value) and byte_size(value) in 1..@max_id_bytes do
    String.valid?(value) and Regex.match?(~r/\A[a-zA-Z0-9][a-zA-Z0-9_.-]*\z/, value)
  end

  def id?(_), do: false

  @spec sequence?(term()) :: boolean()
  def sequence?(value), do: is_integer(value) and value in 1..@max_sequence

  @spec keys?(term(), [atom() | String.t()]) :: boolean()
  def keys?(value, keys) when is_map(value) and not is_struct(value) do
    map_size(value) == length(keys) and Enum.all?(keys, &Map.has_key?(value, &1))
  end

  def keys?(_, _), do: false

  def text?(value, max),
    do:
      is_binary(value) and byte_size(value) in 1..max and String.valid?(value) and
        not String.contains?(value, <<0>>)

  def utc_ms?(value), do: is_integer(value) and value in 0..253_402_300_799_999

  @doc false
  def digest(term),
    do:
      :crypto.hash(:sha256, :erlang.term_to_binary(term, [:deterministic]))
      |> Base.encode16(case: :lower)
end
