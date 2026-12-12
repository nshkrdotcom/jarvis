defmodule Jarvis.Journal do
  @moduledoc """
  SQLite operations on a dedicated, exclusively held editor journal connection.
  Only the host creates the empty database. Gate owns the boot and writer fence.
  """
  alias Exqlite.Sqlite3, as: SQL
  alias Jarvis.Contracts.{Canonical, EvidenceIdentity}
  @compile {:no_warn_undefined, Exqlite.Sqlite3}
  @external_resource Path.join(__DIR__, "journal/schema.sql")
  @external_resource Path.join(__DIR__, "journal/queries.sql")
  @schema File.read!(Path.join(__DIR__, "journal/schema.sql"))
  @queries File.read!(Path.join(__DIR__, "journal/queries.sql"))
           |> String.split("-- ", trim: true)
           |> Map.new(fn section ->
             [name, sql] = String.split(section, "\n", parts: 2)
             {String.trim(name), sql}
           end)

  def configure(db) do
    case SQL.execute(db, """
         PRAGMA foreign_keys=ON;
         PRAGMA journal_mode=WAL;
         PRAGMA synchronous=FULL;
         PRAGMA secure_delete=ON;
         PRAGMA busy_timeout=500;
         """) do
      :ok -> :ok
      _ -> {:error, :storage}
    end
  end

  def create(db, p) do
    transaction(db, fn ->
      :ok = SQL.execute(db, @schema)
      write(db, "profile", [p.profile, p.store, p.guard, p.digest])
      {scope, source, _} = p.stream
      write(db, "scope", [scope])
      write(db, "binding", [scope, source, p.locator, p.rules])
      write(db, "stream", Tuple.to_list(p.stream))
      :created
    end)
  end

  def selection(p) do
    transaction(p.db, fn ->
      case query(p.db, "selection", [p.profile, p.store, p.guard]) do
        [[revision, digest]] -> %{revision: revision, digest: digest}
        _ -> fail(:recovery_required)
      end
    end)
  end

  @doc "Commit a verified immutable selection under exclusive disarmed ownership."
  def activate(p, id, <<_::256>> = owner, <<_::256>> = digest, time) do
    transaction(p.db, fn ->
      {:ok, encoded} =
        Canonical.encode([p.profile, p.store, p.revision, {:bytes, p.digest}, {:bytes, digest}])

      command = [id, owner, :crypto.hash(:sha256, encoded)]
      result = Integer.to_string(p.revision + 1)

      case query(p.db, "result", command) do
        [[^result]] ->
          :replayed

        [] ->
          write(p.db, "activate", [digest, p.profile, p.store, p.guard, p.revision, p.digest])
          write(p.db, "command", command ++ [result, time])
          :activated

        _ ->
          fail(:conflict)
      end
    end)
  end

  def boot(%{db: db} = p) do
    transaction(db, fn ->
      case query(db, "boot", [p.profile, p.store, p.guard, p.revision, p.digest]) do
        [[epoch]] -> Map.put(p, :gate_epoch, epoch)
        _ -> fail(:recovery_required)
      end
    end)
  end

  def mode(p, value) when value in ["ready", "disarmed"] do
    transaction(p.db, fn -> write(p.db, "mode", [value, p.gate_epoch]) end)
  end

  def handoff(p) do
    transaction(p.db, fn ->
      [gen, seq, checkpoint, _] = fence(p)
      write(p.db, "handoff", Tuple.to_list(p.stream) ++ [gen, p.gate_epoch, p.store])
      %{generation: gen + 1, next_seq: seq, checkpoint: checkpoint}
    end)
  end

  def close_writer(p, generation) do
    transaction(p.db, fn ->
      write(p.db, "handoff", Tuple.to_list(p.stream) ++ [generation, p.gate_epoch, p.store])
    end)
  end

  defp fence(p) do
    args =
      Tuple.to_list(p.stream) ++
        [p.locator, p.rules, p.policy_rev, p.scope_epoch, p.store, p.gate_epoch]

    case query(p.db, "fence", args) do
      [row] -> row
      _ -> fail(:stale_authority)
    end
  end

  def admit(p, generation, seq, previous, following, item, recorded_us) do
    transaction(p.db, fn ->
      {scope, source, stream} = p.stream
      [current, next, cursor, retired] = fence(p)
      if generation != current, do: fail(:stale_writer)

      validate_position(seq, previous, following)
      if seq <= retired, do: fail(:retired_prefix)
      validate(item, p.locator)
      {:ok, identity} = EvidenceIdentity.item(p.secret, scope, source, item)

      {:ok, digest} =
        EvidenceIdentity.batch(scope, source, stream, seq, [identity.digest], previous, following)

      key = [scope, source, stream, seq]

      cond do
        seq < next ->
          replay(p.db, key, digest, next)

        seq != next or previous != cursor ->
          fail(:cursor_conflict)

        true ->
          {status, id} = insert(p, identity, item, recorded_us)
          record_receipt(p.db, key, status, id, identity.digest, digest)
          write(p.db, "advance", [following, scope, source, stream, generation, seq, previous])
          %{status: status, artifact: id, end_seq: seq, next_seq: seq + 1}
      end
    end)
  end

  defp validate_position(seq, previous, following) do
    unless is_integer(seq) and seq > 0 and valid_cursor?(following) and
             (is_nil(previous) or valid_cursor?(previous)),
           do: fail(:invalid_batch)
  end

  defp valid_cursor?(value), do: is_binary(value) and byte_size(value) <= 4096

  defp record_receipt(db, [_, _, _, seq] = key, status, id, item_digest, batch_digest) do
    retired? = status == :retired

    receipt = [
      seq,
      unless(retired?, do: item_digest),
      id,
      if(retired?, do: "retired", else: "accepted")
    ]

    write(db, "receipt", key ++ receipt)
    if status == :duplicate, do: write(db, "duplicate", key)
    write(db, "ack", key ++ [seq, unless(retired?, do: batch_digest)])
  end

  defp validate(
         %EvidenceIdentity{
           kind: "editor.change",
           schema: 1,
           resource: locator,
           representation: "editor.text",
           time_basis: "source_utc",
           uncertainty_us: nil,
           fields: fields,
           occurred_us: t,
           origins: [[_, pos, pos, nil, t, stop]],
           parts: [
             %{
               key: "text",
               media: "text/plain",
               fidelity: "source_text",
               bytes: text,
               extent: nil
             }
           ]
         },
         locator
       )
       when fields == %{} and is_binary(text) and byte_size(text) <= 65_536 and stop == t + 1 do
    unless String.valid?(text), do: fail(:invalid_item)
  end

  defp validate(_, _), do: fail(:invalid_item)

  defp replay(db, key, digest, next) do
    case query(db, "replay", key) do
      [[nil, _, _, _]] ->
        %{status: :retired, artifact: nil, end_seq: List.last(key), next_seq: next}

      [[^digest, "accepted", id, duplicate]] ->
        %{
          status: if(duplicate, do: :duplicate, else: :accepted),
          artifact: id,
          end_seq: List.last(key),
          next_seq: next
        }

      _ ->
        fail(:replay_conflict)
    end
  end

  defp insert(p, identity, item, recorded_us) do
    {scope, source, _} = p.stream
    [[domain, pos, _, nil, time, _]] = item.origins
    key = [scope, source, identity.native_key, identity.native_rev]
    digest = identity.digest

    case query(p.db, "blocked", key ++ [scope, source, domain, pos, pos, time, time]) do
      [] ->
        case query(p.db, "existing", key) do
          [[id, ^digest]] ->
            {:duplicate, id}

          [] ->
            insert_artifact(p, identity, item, recorded_us)

          _ ->
            fail(:identity_conflict)
        end

      _ ->
        {:retired, nil}
    end
  end

  defp insert_artifact(p, identity, item, recorded_us) do
    {scope, source, _} = p.stream
    [[domain, pos, _, nil, time, stop]] = item.origins
    digest = identity.digest
    id = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

    write(p.db, "artifact", [
      scope,
      id,
      time,
      recorded_us,
      source,
      identity.native_key,
      identity.native_rev,
      digest
    ])

    {:ok, metadata} =
      Canonical.encode([
        item.upstream_key,
        item.upstream_rev,
        item.representation,
        item.resource,
        item.origins,
        item.time_basis
      ])

    part(p.db, scope, id, "metadata", "application/octet-stream", "bytes", metadata)
    part(p.db, scope, id, "text", "text/plain", "source_text", hd(item.parts).bytes)
    if allowed_index?(p), do: write(p.db, "index_text", [scope, id, hd(item.parts).bytes])
    write(p.db, "origin", [scope, id, source, domain, pos, pos, time, stop])
    write(p.db, "resource", [scope, item.resource, id])
    {:accepted, id}
  end

  defp part(db, scope, id, key, media, fidelity, bytes) do
    write(db, "part", [scope, id, key, media, fidelity, :crypto.hash(:sha256, bytes), bytes])
  end

  def forget_position(p, domain, pos) when is_binary(domain) and is_integer(pos) and pos >= 0 do
    transaction(p.db, fn ->
      fence(p)
      {scope, source, _} = p.stream
      {:ok, bytes} = Canonical.encode([domain, pos])
      block = Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
      query(p.db, "block", [scope, source, block, domain, pos, pos])
      rows = query(p.db, "victims", [scope, source, domain, pos, pos])
      if length(rows) > 256, do: fail(:maintenance_required)

      for [id] <- rows, name <- ~w(mark clear_ack clear_duplicate retire unindex purge) do
        query(p.db, name, [scope, id])
      end

      length(rows)
    end)
  end

  def history(p), do: originals(p, "history", [])

  def search(p, text) when is_binary(text) and byte_size(text) in 1..256 do
    with true <- String.valid?(text),
         true <- allowed_index?(p),
         tokens when length(tokens) in 1..8 <- String.split(text),
         true <- Enum.all?(tokens, &Regex.match?(~r/\A[\p{L}\p{N}]{1,48}\z/u, &1)) do
      expression = Enum.map_join(tokens, " AND ", fn word -> "\"" <> word <> "\"" end)
      originals(p, "search", [expression])
    else
      _ -> {:error, :invalid_search}
    end
  end

  def search(_, _), do: {:error, :invalid_search}

  defp allowed_index?(p) do
    rule = %{"purpose" => "index", "representation" => "editor.text", "locator" => p.locator}

    case JSON.decode(p.rules) do
      {:ok, rules} when is_list(rules) -> rule in rules
      _ -> false
    end
  end

  defp originals(p, name, args) do
    transaction(p.db, fn ->
      fence(p)
      {scope, source, _} = p.stream

      Enum.map(query(p.db, name, args ++ [scope, p.locator, source]), &verified_original/1)
    end)
  end

  defp verified_original([id, occurred, recorded, bytes, digest]) do
    unless :crypto.hash(:sha256, bytes) == digest, do: fail(:integrity)
    %{id: id, occurred_us: occurred, recorded_us: recorded, text: bytes}
  end

  defp transaction(db, run) do
    case SQL.execute(db, "BEGIN IMMEDIATE") do
      :ok ->
        try do
          value = run.()
          :ok = SQL.execute(db, "COMMIT")
          {:ok, value}
        rescue
          _ -> rollback(db, :storage)
        catch
          {:journal, reason} -> rollback(db, reason)
          _, _ -> rollback(db, :storage)
        end

      _ ->
        {:error, :busy}
    end
  end

  defp rollback(db, reason) do
    SQL.execute(db, "ROLLBACK")
    {:error, reason}
  end

  defp fail(reason), do: throw({:journal, reason})

  defp write(db, name, args) do
    [] = query(db, name, args)
    unless SQL.changes(db) == {:ok, 1}, do: fail(:write_conflict)
    :ok
  end

  defp query(db, name, args) do
    {:ok, stmt} = SQL.prepare(db, Map.fetch!(@queries, name))

    try do
      :ok = SQL.bind(stmt, args)
      rows(db, stmt, [])
    after
      SQL.release(db, stmt)
    end
  end

  defp rows(db, stmt, acc) do
    case SQL.step(db, stmt) do
      {:row, row} -> rows(db, stmt, [row | acc])
      :done -> Enum.reverse(acc)
      _ -> fail(:storage)
    end
  end
end
