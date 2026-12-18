defmodule Jarvis.Contracts.EvidenceIdentity do
  @moduledoc """
  Identity of an already authorized, bounded source item in the fresh journal.
  The adapter supplies stable occurrence and representation IDs. Admission
  separately validates the source schema, actual grants, fences and cursor.
  """

  alias Jarvis.Contracts.Canonical

  @enforce_keys [
    :kind,
    :schema,
    :upstream_key,
    :upstream_rev,
    :representation,
    :origins,
    :resource,
    :occurred_us,
    :time_basis,
    :uncertainty_us,
    :fields,
    :parts
  ]
  defstruct @enforce_keys

  def item(<<_::256>> = secret, scope, source, %__MODULE__{} = item) do
    with true <- Enum.all?([scope, source, item.kind, item.representation], &id?/1),
         true <- item.resource == nil or id?(item.resource),
         true <- is_integer(item.schema) and item.schema > 0 and is_map(item.fields),
         true <- is_nil(item.occurred_us) or is_integer(item.occurred_us),
         true <-
           is_nil(item.uncertainty_us) or
             (is_integer(item.uncertainty_us) and item.uncertainty_us >= 0),
         true <- item.time_basis in ~w(source_utc source_offset observed_by_host unknown),
         true <- upstream?(item.upstream_key, 0) and upstream?(item.upstream_rev, 0),
         {:ok, key_term} <-
           Canonical.encode(["jarvis.native/1", scope, source, item.upstream_key]),
         key = :crypto.mac(:hmac, :sha256, secret, key_term),
         {:ok, rev_term} <-
           Canonical.encode([
             "jarvis.revision/2",
             {:bytes, key},
             item.upstream_rev,
             item.representation
           ]),
         rev = :crypto.mac(:hmac, :sha256, secret, rev_term),
         {:ok, origins} <- origins(item.origins),
         {:ok, parts} <- parts(item.parts),
         {:ok, digest} <-
           hash([
             "jarvis.item/3",
             scope,
             source,
             item.kind,
             item.schema,
             {:bytes, key},
             {:bytes, rev},
             item.representation,
             origins,
             item.resource,
             item.occurred_us,
             item.time_basis,
             item.uncertainty_us,
             item.fields,
             parts
           ]) do
      {:ok, %{native_key: key, native_rev: rev, digest: digest}}
    else
      false -> {:error, :invalid_item}
      {:error, _} = error -> error
    end
  end

  def item(_, _, _, _), do: {:error, :invalid_item}

  defmodule Gap do
    @moduledoc "A coverage marker; it never carries source content."
    @enforce_keys [:reason, :count, :start_us, :end_us]
    defstruct @enforce_keys
  end

  defmodule Checkpoint do
    @moduledoc "A filtered-through source position; not an observation or coverage loss."
    defstruct []
  end

  def checkpoint_identity(scope, source, stream, seq) do
    hash(["jarvis.filtered/1", scope, source, stream, seq])
  end

  @gap_reasons ~w(overflow source_restart unavailable withheld paused locked suspended
                  unattributed incomplete)

  @doc "Canonical digest and logical width of an explicitly declared gap."
  def gap(scope, source, stream, first, %Gap{} = gap) do
    with true <- Enum.all?([scope, source, stream], &id?/1),
         true <- gap.reason in @gap_reasons,
         true <- is_integer(first) and first > 0,
         true <- is_nil(gap.count) or (is_integer(gap.count) and gap.count > 0),
         true <- is_nil(gap.start_us) or is_integer(gap.start_us),
         true <- is_nil(gap.end_us) or is_integer(gap.end_us),
         true <- is_nil(gap.start_us) or is_nil(gap.end_us) or gap.start_us <= gap.end_us,
         width = gap.count || 1,
         true <- first <= 9_223_372_036_854_775_807 - width,
         {:ok, digest} <-
           hash([
             "jarvis.gap/1",
             scope,
             source,
             stream,
             gap.reason,
             first,
             gap.count,
             gap.start_us,
             gap.end_us
           ]) do
      {:ok, %{digest: digest, width: width}}
    else
      _ -> {:error, :invalid_gap}
    end
  end

  @doc "Checkpoint arguments are canonical bytes, or nil at genesis."
  def batch(scope, source, stream, first_seq, digests, previous, following)
      when is_integer(first_seq) and first_seq > 0 and is_list(digests) and
             length(digests) in 1..32 do
    with true <- Enum.all?([scope, source, stream], &id?/1),
         true <- Enum.all?(digests, &match?(<<_::256>>, &1)),
         {:ok, from} <- checkpoint(previous),
         {:ok, to} <- checkpoint(following) do
      hash([
        "jarvis.batch/2",
        scope,
        source,
        stream,
        first_seq,
        Enum.map(digests, &{:bytes, &1}),
        {:bytes, from},
        {:bytes, to}
      ])
    else
      false -> {:error, :invalid_batch}
      {:error, _} = error -> error
    end
  end

  def batch(_, _, _, _, _, _, _), do: {:error, :invalid_batch}

  defp checkpoint(nil), do: hash(["jarvis.checkpoint/1", nil])
  defp checkpoint(bytes) when is_binary(bytes), do: hash(["jarvis.checkpoint/1", {:bytes, bytes}])
  defp checkpoint(_), do: {:error, :invalid_checkpoint}

  defp id?(s), do: is_binary(s) and byte_size(s) in 1..255 and String.valid?(s)

  defp upstream?(_, depth) when depth > 12, do: false
  defp upstream?(value, _) when is_binary(value) or is_integer(value), do: true
  defp upstream?({:bytes, b}, _) when is_binary(b), do: true

  defp upstream?(list, depth) when is_list(list) and length(list) <= 256,
    do: Enum.all?(list, &upstream?(&1, depth + 1))

  defp upstream?(_, _), do: false

  defp origins(rows) when is_list(rows) and length(rows) in 1..256 do
    Enum.reduce_while(rows, {:ok, %{}}, fn
      [domain, first, last, occurrence, from, to] = row, {:ok, acc} ->
        ordered =
          is_nil(occurrence) or
            (match?({:bytes, <<_::256>>}, occurrence) and first == 0 and last == 0)

        interval =
          valid_interval?(from, to)

        encode_origin(domain, first, last, ordered, interval, acc, row)

      _, _ ->
        {:halt, {:error, :invalid_origin}}
    end)
    |> case do
      {:ok, indexed} -> {:ok, indexed |> Map.values() |> Enum.sort() |> Enum.map(&elem(&1, 1))}
      error -> error
    end
  end

  defp origins(_), do: {:error, :invalid_origin}

  defp parts(parts) when is_list(parts) and length(parts) <= 256 do
    encode_parts(parts)
    |> case do
      {:ok, _, _, tuples} -> {:ok, Enum.reverse(tuples)}
      error -> error
    end
  end

  defp parts(_), do: {:error, :invalid_part}

  defp hash(term) do
    with {:ok, bytes} <- Canonical.encode(term), do: {:ok, :crypto.hash(:sha256, bytes)}
  end

  defp encode_origin(domain, first, last, ordered, interval, acc, row) do
    with true <-
           id?(domain) and is_integer(first) and is_integer(last) and first >= 0 and
             last >= first,
         true <- ordered and interval and not Map.has_key?(acc, {domain, first}),
         {:ok, encoded} <- Canonical.encode(row) do
      {:cont, {:ok, Map.put(acc, {domain, first}, {encoded, row})}}
    else
      _ -> {:halt, {:error, :invalid_origin}}
    end
  end

  defp encode_parts(parts) do
    Enum.reduce_while(parts, {:ok, MapSet.new(), 0, []}, fn
      %{key: key, media: media, fidelity: fidelity, bytes: bytes, extent: extent} = part,
      {:ok, keys, size, tuples}
      when map_size(part) == 5 and is_binary(bytes) ->
        total = size + byte_size(bytes)

        cond do
          total > 256 * 1024 ->
            {:halt, {:error, :too_large}}

          not id?(key) or not id?(media) or
            fidelity not in ~w(bytes source_text partial redacted derived) or
              MapSet.member?(keys, key) ->
            {:halt, {:error, :invalid_part}}

          true ->
            tuple = [
              key,
              media,
              fidelity,
              byte_size(bytes),
              {:bytes, :crypto.hash(:sha256, bytes)},
              extent
            ]

            {:cont, {:ok, MapSet.put(keys, key), total, [tuple | tuples]}}
        end

      _, _ ->
        {:halt, {:error, :invalid_part}}
    end)
  end

  defp valid_interval?(from, to) do
    (is_nil(from) and is_nil(to)) or (is_integer(from) and is_integer(to) and from < to)
  end
end
