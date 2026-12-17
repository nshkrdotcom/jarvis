defmodule Jarvis.Journal.Corpus do
  @moduledoc "Owner-authorized bounded original-record export; no second store or model calls."
  import Jarvis.Journal.SQL
  alias Jarvis.Journal.{Evidence, Retention}
  alias Jarvis.Core.TimelineCursor

  def page(p, scope, grants, %{from_us: from, until_us: until, cursor: cursor, actor: actor})
      when is_integer(from) and is_integer(until) and from < until and is_binary(actor) and
             byte_size(actor) == 64 do
    p = Retention.sample(p, scope)

    snapshot(p.db, fn ->
      Evidence.fence!(p, scope)
      [[cut]] = query(p.db, "scope_cut", [scope])

      binding = [
        "corpus/1",
        p.store,
        p.gate_epoch,
        scope,
        Evidence.scope_descriptor!(p, scope).scope_epoch,
        p.revision,
        to_string(Map.get(p, :read_mode, :armed)),
        actor,
        from,
        until
      ]

      now = System.monotonic_time(:millisecond)
      {cut, t, id} = position(p, binding, cursor, cut, from, until, now)
      rows = query(p.db, "corpus_originals", [scope, cut, from, until, t, t, id])
      scanned = Enum.take(rows, 4)

      records =
        for row <- scanned,
            Evidence.descriptor(p, scope, row, grants, "owner_display") != nil,
            do: record(p, scope, row)

      next =
        if length(rows) > 4 do
          [_, last, _, _, _, time | _] = List.last(scanned)
          TimelineCursor.issue(p.secret, binding, {cut, time, last}, now)
        end

      %{cut: cut, records: records, next: next, omitted: length(scanned) - length(records)}
    end)
  end

  def page(_, _, _, _), do: {:error, :invalid_cursor}

  def jsonl(%{records: rows}), do: Enum.map_join(rows, "", &(JSON.encode!(&1) <> "\n"))

  defp position(_, _, nil, cut, _, until, _), do: {cut, until, ""}

  defp position(p, binding, cursor, cut, from, until, now) do
    case TimelineCursor.verify(p.secret, binding, cursor, now) do
      {:ok, {previous, time, id}} when previous <= cut and time >= from and time < until ->
        {previous, time, id}

      _ ->
        fail(:invalid_cursor)
    end
  end

  defp record(p, scope, [ord, id, kind, source, rep, occurred, recorded, resource]) do
    parts =
      for [key] <- query(p.db, "corpus_parts", [scope, id]) do
        part = Evidence.verified_part(p.db, scope, id, key) || fail(:integrity)

        %{
          key: key,
          media: part.media,
          fidelity: part.fidelity,
          extent: part.source_extent,
          sha256: Base.encode16(:crypto.hash(:sha256, part.bytes), case: :lower),
          bytes_base64: Base.encode64(part.bytes)
        }
      end

    %{
      version: 1,
      ord: ord,
      id: id,
      kind: kind,
      source: source,
      representation: rep,
      resource: resource,
      association: association(p, scope, rep, parts),
      occurred_us: occurred,
      recorded_us: recorded,
      parts: parts
    }
  end

  defp association(p, scope, rep, parts) do
    with %{bytes_base64: data} <- Enum.find(parts, &(&1.key == "fields")),
         {:ok, key} <-
           Jarvis.Journal.Continuity.association_key(p, scope, rep, Base.decode64!(data)) do
      key
    else
      _ -> nil
    end
  end
end
