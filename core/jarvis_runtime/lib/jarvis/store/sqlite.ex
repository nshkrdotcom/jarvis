defmodule Jarvis.Store.SQLite do
  @moduledoc """
  Atomic private SQLite ledger. Work and interpretation records are stored as
  individually keyed rows; the metadata payload retains their exact membership
  and work order. Exact retained work originals are referenced by interpretation
  contexts on disk, expanded before logical validation. Legacy inline and v1
  row snapshots migrate on the first successful revision commit, never on open.
  Indexed range reads preserve the existing logical history projection.
  """
  @behaviour Jarvis.Store
  alias Exqlite.Sqlite3, as: SQL
  alias Jarvis.Core.Ledger
  alias Jarvis.Core.WorldModel.Knowledge
  alias Jarvis.Diagnostics, as: Trace
  @compile {:no_warn_undefined, Exqlite.Sqlite3}
  @max_bytes 16_000_000
  @max_row_bytes 262_144
  @row_format "jarvis_history_rows_v1"
  @ref_format "jarvis_history_refs_v2"
  @format "jarvis_history_archive_v3"
  @history_time "json_extract(payload,'$.observed_at_ms')"

  @doc false
  def backfill_fits?(data) do
    # History rows have their own independent per-record bound. Reserve
    # headroom in the remaining snapshot for non-history state and membership.
    byte_size(JSON.encode!(header(data))) <= @max_bytes - 1_000_000
  end

  @impl true
  def open(path) when is_binary(path) do
    with true <- Code.ensure_loaded?(SQL) || {:error, :sqlite_driver_missing},
         {:ok, conn} <- SQL.open(path) do
      case initialize(conn) do
        :ok ->
          {:ok, conn}

        _ ->
          SQL.close(conn)
          {:error, :store_initialization_failed}
      end
    end
  end

  def open(_), do: {:error, :invalid_store_path}

  defp initialize(conn) do
    with :ok <-
           SQL.execute(
             conn,
             "PRAGMA busy_timeout=100; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON;"
           ),
         :ok <-
           SQL.execute(
             conn,
             "CREATE TABLE IF NOT EXISTS jarvis_ledger (id INTEGER PRIMARY KEY CHECK(id=1), revision INTEGER NOT NULL, payload TEXT NOT NULL)"
           ),
         :ok <-
           SQL.execute(conn, """
           CREATE TABLE IF NOT EXISTS jarvis_history_rows (
             kind TEXT NOT NULL CHECK(kind IN ('work','interpretation')),
             id TEXT NOT NULL,
             project_id TEXT NOT NULL,
             payload TEXT NOT NULL,
             PRIMARY KEY(kind,id)
           );
           CREATE INDEX IF NOT EXISTS jarvis_history_project
             ON jarvis_history_rows(project_id,kind,id);
           CREATE INDEX IF NOT EXISTS jarvis_work_time
             ON jarvis_history_rows(project_id,#{@history_time} DESC,id DESC)
             WHERE kind='work';
           CREATE TABLE IF NOT EXISTS jarvis_archive (
             kind TEXT NOT NULL CHECK(kind IN ('work','interpretation')),
             id TEXT NOT NULL, project_id TEXT NOT NULL, at_ms INTEGER NOT NULL,
             anchor TEXT, commit_id TEXT, pending INTEGER NOT NULL CHECK(pending IN (0,1)),
             payload TEXT NOT NULL, PRIMARY KEY(kind,id)
           );
           CREATE INDEX IF NOT EXISTS jarvis_archive_time ON jarvis_archive(project_id,kind,at_ms DESC,id DESC);
           CREATE INDEX IF NOT EXISTS jarvis_archive_pending ON jarvis_archive(project_id,pending,at_ms,id) WHERE kind='work';
           CREATE INDEX IF NOT EXISTS jarvis_archive_anchor ON jarvis_archive(project_id,anchor) WHERE kind='interpretation';
           CREATE INDEX IF NOT EXISTS jarvis_archive_commit ON jarvis_archive(project_id,commit_id) WHERE kind='work';
           CREATE TABLE IF NOT EXISTS jarvis_resource_observations (
             project_id TEXT NOT NULL, resource_id TEXT NOT NULL, label TEXT NOT NULL,
             work_id TEXT NOT NULL, at_ms INTEGER NOT NULL, commit_id TEXT,
             PRIMARY KEY(project_id,resource_id,work_id)
           );
           CREATE INDEX IF NOT EXISTS jarvis_resource_recent ON jarvis_resource_observations(project_id,at_ms DESC,resource_id);
           CREATE INDEX IF NOT EXISTS jarvis_resource_work ON jarvis_resource_observations(work_id);
           """),
         {:ok, :done} <-
           query(conn, "INSERT OR IGNORE INTO jarvis_ledger VALUES (1,0,?)", [
             JSON.encode!(Ledger.new())
           ]) do
      :ok
    end
  end

  @impl true
  def load(conn) do
    started = System.monotonic_time(:millisecond)

    result =
      transaction(conn, "BEGIN", fn ->
        with {:ok, revision, stored} <- read_header(conn),
             {:ok, data} <- restore(conn, stored),
             true <-
               (Ledger.valid?(data) and data["revision"] == revision) || {:error, :ledger_invalid},
             :ok <- validate_archive(conn, Ledger.normalize(data)) do
          {:ok, {data, format_version(stored)}}
        end
      end)

    case result do
      {:ok, {data, version}} ->
        Trace.emit(:store_history, %{
          component: :sqlite,
          stage: :load,
          status: :ok,
          normalized: version > 0,
          format_version: version,
          reference_count: if(version >= 2, do: reference_count(history_rows(data)), else: 0),
          work_count: length(Map.get(data, "work_samples", [])),
          interpretation_count: map_size(Map.get(data, "world_knowledge", %{})),
          cold_work_count: archive_total(data, "work"),
          cold_interpretation_count: archive_total(data, "interpretation"),
          revision: data["revision"],
          duration_ms: System.monotonic_time(:millisecond) - started
        })

        {:ok, data}

      failure ->
        reason =
          case failure do
            {:error, code}
            when code in [
                   :invalid_store,
                   :ledger_invalid,
                   :history_header_invalid,
                   :history_manifest_mismatch,
                   :history_row_invalid,
                   :history_reference_invalid,
                   :legacy_rows_present
                 ] ->
              code

            _ ->
              :sqlite_read_failed
          end

        Trace.emit(:store_failure, %{component: :sqlite, stage: :load, reason: reason})
        {:error, :invalid_store}
    end
  end

  @impl true
  def save(conn, expected, data), do: persist(conn, expected, nil, data, {[], []})

  @doc false
  # The runtime owns this connection and supplies its last committed ledger.
  # Revision and manifest checks fence the incremental path. Other callers use
  # save/3, which reconstructs the prior value inside the write transaction.
  def save(conn, expected, previous, data), do: persist(conn, expected, previous, data, {[], []})

  @doc false
  def save(conn, expected, previous, data, movements),
    do: persist(conn, expected, previous, data, movements)

  defp persist(conn, expected, previous, data, movements) do
    started = System.monotonic_time(:millisecond)
    envelope = header(data)
    payload = JSON.encode!(envelope)

    result =
      with true <- valid_header?(envelope) || {:error, :history_header_invalid},
           true <- byte_size(payload) <= @max_bytes || {:error, :ledger_size_limit},
           true <- data["revision"] == expected + 1 || {:error, :revision_conflict} do
        transaction(conn, "BEGIN IMMEDIATE", fn ->
          with {:ok, revision, stored} <- read_header(conn),
               true <- revision == expected || {:error, :revision_conflict},
               {:ok, old} <- previous_rows(conn, stored, previous, expected),
               next = history_rows(data),
               :ok <-
                 write_archive(
                   conn,
                   previous || Ledger.normalize(stored["ledger"] || stored),
                   Ledger.normalize(data),
                   movements
                 ),
               {:ok, inserted, removed} <- write_delta(conn, old, next),
               :ok <-
                 index_resources(
                   conn,
                   old,
                   next,
                   movements,
                   format_version(stored),
                   previous || Ledger.normalize(stored["ledger"] || stored),
                   data
                 ),
               {:ok, :done} <-
                 query(
                   conn,
                   "UPDATE jarvis_ledger SET revision=?, payload=? WHERE id=1 AND revision=?",
                   [data["revision"], payload, expected]
                 ),
               {:ok, 1} <- SQL.changes(conn) do
            {:ok, {format_version(stored), inserted, removed, reference_count(next)}}
          else
            {:ok, n} when is_integer(n) -> {:error, :revision_conflict}
            {:error, reason} when is_atom(reason) -> {:error, reason}
            _ -> {:error, :sqlite_write_failed}
          end
        end)
      end

    case result do
      {:ok, {previous_format, inserted, removed, references}} ->
        migrated = previous_format != 3

        if migrated or inserted > 0 or removed > 0 do
          Trace.emit(:store_history, %{
            component: :sqlite,
            stage: if(migrated, do: :migration, else: :delta),
            status: :ok,
            normalized: true,
            format_version: 3,
            previous_format: previous_format,
            reference_count: references,
            revision: data["revision"],
            previous_revision: expected,
            work_count: length(Map.get(data, "work_samples", [])),
            interpretation_count: map_size(Map.get(data, "world_knowledge", %{})),
            rows_written: inserted,
            rows_deleted: removed,
            archived_count: length(elem(movements, 0)),
            promoted_count: length(elem(movements, 1)),
            cold_work_count: archive_total(data, "work"),
            cold_interpretation_count: archive_total(data, "interpretation"),
            bytes: byte_size(payload),
            duration_ms: System.monotonic_time(:millisecond) - started
          })
        end

        {:ok, conn}

      failure ->
        reason =
          case failure do
            {:error, code}
            when code in [
                   :ledger_size_limit,
                   :revision_conflict,
                   :invalid_store,
                   :history_header_invalid,
                   :history_manifest_mismatch,
                   :history_row_size_limit,
                   :history_row_write_failed,
                   :history_row_delete_failed,
                   :sqlite_commit_failed,
                   :archive_invalid
                 ] ->
              code

            _ ->
              :sqlite_write_failed
          end

        Trace.emit(:store_failure, %{
          component: :sqlite,
          stage: :history_transaction,
          reason: reason,
          previous_revision: expected,
          revision: data["revision"],
          bytes: byte_size(payload),
          duration_ms: System.monotonic_time(:millisecond) - started
        })

        {:error, :store_write_failed}
    end
  end

  # The envelope is deliberately not a valid legacy Ledger. An older binary
  # must fail closed rather than treating the separate history as empty.
  defp header(data) do
    %{
      "format" => @format,
      "ledger" => Map.drop(data, ~w(work_samples world_knowledge)),
      "work_order" => Enum.map(Map.get(data, "work_samples", []), & &1["id"]),
      "interpretation_ids" => Map.keys(Map.get(data, "world_knowledge", %{})) |> Enum.sort()
    }
  end

  defp format_version(%{"format" => @format}), do: 3
  defp format_version(%{"format" => @ref_format}), do: 2
  defp format_version(%{"format" => @row_format}), do: 1
  defp format_version(_), do: 0

  defp read_header(conn) do
    with {:ok, {:row, [revision, payload]}} <-
           query(conn, "SELECT revision,payload FROM jarvis_ledger WHERE id=1", []),
         true <- is_integer(revision) and revision >= 0,
         true <- is_binary(payload) and byte_size(payload) <= @max_bytes,
         {:ok, stored} when is_map(stored) <- JSON.decode(payload) do
      {:ok, revision, stored}
    else
      _ -> {:error, :invalid_store}
    end
  end

  defp restore(conn, %{"format" => format} = stored)
       when format in [@format, @ref_format, @row_format] do
    with true <- valid_header?(stored) || {:error, :history_header_invalid},
         {:ok, rows} <- read_rows(conn) do
      restore_rows(stored, rows)
    end
  end

  defp restore(conn, %{"schema" => 1} = stored) do
    # A legacy snapshot and separately populated history are ambiguous. Do
    # not silently merge, discard or overwrite either representation.
    case query(conn, "SELECT COUNT(*) FROM jarvis_history_rows", []) do
      {:ok, {:row, [0]}} -> {:ok, stored}
      {:ok, {:row, [_]}} -> {:error, :legacy_rows_present}
      _ -> {:error, :invalid_store}
    end
  end

  defp restore(_, _), do: {:error, :invalid_store}

  defp valid_header?(stored) do
    stored["format"] in [@format, @ref_format, @row_format] and
      Enum.sort(Map.keys(stored)) == ~w(format interpretation_ids ledger work_order) and
      is_map(stored["ledger"]) and
      not Map.has_key?(stored["ledger"], "work_samples") and
      not Map.has_key?(stored["ledger"], "world_knowledge") and
      valid_ids?(stored["work_order"], Knowledge.work_capacity()) and
      valid_ids?(stored["interpretation_ids"], Knowledge.interpretation_capacity()) and
      Enum.sort(stored["interpretation_ids"]) == stored["interpretation_ids"]
  end

  defp valid_ids?(ids, limit) do
    is_list(ids) and length(ids) <= limit and
      Enum.all?(ids, &Jarvis.Contract.id?/1) and Enum.uniq(ids) == ids
  end

  defp restore_rows(stored, rows) do
    work_ids = stored["work_order"]
    interpretation_ids = stored["interpretation_ids"]

    expected =
      MapSet.new(
        Enum.map(work_ids, &{"work", &1}) ++ Enum.map(interpretation_ids, &{"interpretation", &1})
      )

    if MapSet.new(Map.keys(rows)) == expected do
      with {:ok, interpretations} <-
             restore_interpretations(stored["format"], interpretation_ids, rows) do
        data =
          stored["ledger"]
          |> Map.put("work_samples", Enum.map(work_ids, &Map.fetch!(rows, {"work", &1})))
          |> Map.put("world_knowledge", interpretations)

        # The fast save/4 path derives the old physical representation from
        # the owner's exact logical ledger. Require the same canonical packing
        # at load so it can never mistake a different stored row for unchanged.
        if stored["format"] in [@format, @ref_format] and history_rows(data) != rows,
          do: {:error, :history_reference_invalid},
          else: {:ok, data}
      end
    else
      {:error, :history_manifest_mismatch}
    end
  end

  defp restore_interpretations(@row_format, ids, rows) do
    {:ok, Map.new(ids, &{&1, Map.fetch!(rows, {"interpretation", &1})})}
  end

  defp restore_interpretations(format, ids, rows) when format in [@format, @ref_format] do
    Enum.reduce_while(ids, {:ok, %{}}, fn id, {:ok, restored} ->
      row = Map.fetch!(rows, {"interpretation", id})

      case expand_context(row, rows) do
        {:ok, expanded} -> {:cont, {:ok, Map.put(restored, id, expanded)}}
        error -> {:halt, error}
      end
    end)
  end

  defp expand_context(%{"context" => %{"evidence" => evidence}} = row, rows)
       when is_list(evidence) do
    evidence
    |> Enum.reduce_while({:ok, []}, fn
      %{"work_ref" => id} = ref, {:ok, acc} when map_size(ref) == 1 ->
        case Map.get(rows, {"work", id}) do
          %{"kind" => "work_sample", "id" => ^id, "project_id" => project} = original ->
            if project == row["project_id"],
              do: {:cont, {:ok, [original | acc]}},
              else: {:halt, {:error, :history_reference_invalid}}

          _ ->
            {:halt, {:error, :history_reference_invalid}}
        end

      %{"kind" => _} = inline, {:ok, acc} ->
        if Map.has_key?(inline, "work_ref"),
          do: {:halt, {:error, :history_reference_invalid}},
          else: {:cont, {:ok, [inline | acc]}}

      _, _ ->
        {:halt, {:error, :history_reference_invalid}}
    end)
    |> case do
      {:ok, reversed} -> {:ok, put_in(row, ["context", "evidence"], Enum.reverse(reversed))}
      error -> error
    end
  end

  defp expand_context(_, _), do: {:error, :history_reference_invalid}

  defp read_rows(conn) do
    with {:ok, stmt} <-
           SQL.prepare(conn, "SELECT kind,id,project_id,payload FROM jarvis_history_rows") do
      try do
        read_rows(
          conn,
          stmt,
          %{},
          Knowledge.work_capacity() + Knowledge.interpretation_capacity()
        )
      after
        SQL.release(conn, stmt)
      end
    end
  end

  defp read_rows(conn, stmt, rows, remaining) do
    case SQL.step(conn, stmt) do
      :done ->
        {:ok, rows}

      {:row, [kind, id, project, payload]}
      when remaining > 0 and kind in ["work", "interpretation"] ->
        with true <- is_binary(payload) and byte_size(payload) <= @max_row_bytes,
             {:ok, row} when is_map(row) <- JSON.decode(payload),
             true <- row["id"] == id and row["project_id"] == project do
          read_rows(conn, stmt, Map.put(rows, {kind, id}, row), remaining - 1)
        else
          _ -> {:error, :history_row_invalid}
        end

      _ ->
        {:error, :history_row_invalid}
    end
  end

  defp history_rows(data, format \\ @format) do
    work = Map.new(Map.get(data, "work_samples", []), &{{"work", &1["id"]}, &1})

    interpretations =
      Map.new(Map.get(data, "world_knowledge", %{}), fn {id, row} ->
        compacted = if format in [@format, @ref_format], do: compact_context(row, work), else: row
        {{"interpretation", id}, compacted}
      end)

    Map.merge(work, interpretations)
  end

  # Only exact equality permits reference substitution. If an original is
  # no longer independently retained, preserve the frozen inline evidence.
  # Recompute from the next ledger on every commit so deleting a work row
  # cannot strand a surviving context. Ledger.valid?/1 verifies reconstructed
  # evidence and context digests, including order and prior commentary.
  defp compact_context(row, work) do
    update_in(row, ["context", "evidence"], fn evidence ->
      Enum.map(evidence, fn original ->
        id = original["id"]

        if original["kind"] == "work_sample" and
             original["project_id"] == row["project_id"] and
             Map.get(work, {"work", id}) == original,
           do: %{"work_ref" => id},
           else: original
      end)
    end)
  end

  defp reference_count(rows) do
    Enum.reduce(rows, 0, fn
      {{"interpretation", _}, row}, count ->
        count + Enum.count(row["context"]["evidence"], &Map.has_key?(&1, "work_ref"))

      _, count ->
        count
    end)
  end

  defp previous_rows(conn, %{"format" => format} = stored, nil, expected)
       when format in [@format, @ref_format, @row_format] do
    with true <- valid_header?(stored),
         {:ok, rows} <- read_rows(conn),
         {:ok, data} <- restore_rows(stored, rows),
         true <- Ledger.valid?(data) and data["revision"] == expected do
      {:ok, rows}
    else
      _ -> {:error, :invalid_store}
    end
  end

  defp previous_rows(_conn, %{"format" => format} = stored, previous, expected)
       when format in [@format, @ref_format, @row_format] do
    # Only the runtime uses this path, with its own last successful commit.
    # Do not accept a stale revision or a mismatched membership/order vector.
    if valid_header?(stored) and previous["revision"] == expected and
         Map.take(header(previous), ~w(work_order interpretation_ids)) ==
           Map.take(stored, ~w(work_order interpretation_ids)) do
      {:ok, history_rows(previous, format)}
    else
      {:error, :history_manifest_mismatch}
    end
  end

  defp previous_rows(conn, stored, _previous, expected) do
    # Legacy migration writes every retained row, then switches the envelope
    # in the same transaction. A rollback leaves the inline snapshot intact.
    with {:ok, data} <- restore(conn, stored),
         true <- Ledger.valid?(data) and data["revision"] == expected do
      {:ok, %{}}
    else
      _ -> {:error, :invalid_store}
    end
  end

  defp write_delta(conn, old, next) do
    removed = Map.keys(old) -- Map.keys(next)
    changed = Enum.reject(next, fn {key, value} -> Map.get(old, key) == value end)

    with :ok <- delete_rows(conn, removed),
         :ok <- put_rows(conn, changed) do
      {:ok, length(changed), length(removed)}
    end
  end

  defp delete_rows(conn, rows) do
    Enum.reduce_while(rows, :ok, fn {kind, id}, :ok ->
      with {:ok, :done} <-
             query(conn, "DELETE FROM jarvis_history_rows WHERE kind=? AND id=?", [kind, id]),
           {:ok, 1} <- SQL.changes(conn) do
        {:cont, :ok}
      else
        _ -> {:halt, {:error, :history_row_delete_failed}}
      end
    end)
  end

  defp put_rows(conn, rows) do
    Enum.reduce_while(rows, :ok, fn {{kind, id}, row}, :ok ->
      payload = JSON.encode!(row)

      if byte_size(payload) > @max_row_bytes do
        {:halt, {:error, :history_row_size_limit}}
      else
        case query(
               conn,
               """
               INSERT INTO jarvis_history_rows(kind,id,project_id,payload) VALUES (?,?,?,?)
               ON CONFLICT(kind,id) DO UPDATE SET project_id=excluded.project_id,payload=excluded.payload
               """,
               [kind, id, row["project_id"], payload]
             ) do
          {:ok, :done} -> {:cont, :ok}
          _ -> {:halt, {:error, :history_row_write_failed}}
        end
      end
    end)
  end

  @doc false
  def work_range(conn, expected, project, from, until_ms, limit)
      when is_integer(from) and is_integer(until_ms) and from < until_ms and limit in 1..32 do
    started = System.monotonic_time(:millisecond)

    result =
      transaction(conn, "BEGIN", fn ->
        with {:ok, ^expected, stored} <- read_header(conn) do
          cond do
            format_version(stored) > 0 and valid_header?(stored) ->
              with {:ok, {rows, count}} <- select_work_range(conn, project, from, until_ms, limit),
                   ids = MapSet.new(stored["work_order"]),
                   true <-
                     count <= MapSet.size(ids) and Enum.all?(rows, &MapSet.member?(ids, &1["id"])),
                   {:ok, {cold, cold_count}} <-
                     archive_range(conn, project, from, until_ms, limit),
                   true <-
                     cold_count <=
                       (get_in(Ledger.normalize(stored["ledger"]), [
                          "archive_counts",
                          project,
                          "work"
                        ]) || 0) do
                selected =
                  (rows ++ cold)
                  |> Enum.sort_by(&{&1["observed_at_ms"], &1["id"]}, :desc)
                  |> Enum.take(limit)

                {:ok, {selected, count + cold_count}}
              else
                {:error, reason} -> {:error, reason}
                _ -> {:error, :history_manifest_mismatch}
              end

            stored["schema"] == 1 ->
              {:ok, :inline}

            true ->
              {:error, :history_header_invalid}
          end
        else
          {:ok, _, _} -> {:error, :revision_conflict}
          {:error, reason} -> {:error, reason}
          _ -> {:error, :history_selection_failed}
        end
      end)

    case result do
      {:ok, {rows, count}} ->
        Trace.emit(:store_history, %{
          component: :sqlite,
          stage: :select,
          status: :ok,
          project: project,
          revision: expected,
          selected_count: length(rows),
          matched_count: count,
          duration_ms: System.monotonic_time(:millisecond) - started
        })

        {:ok, {rows, count}}

      {:ok, :inline} ->
        {:ok, :inline}

      failure ->
        reason =
          case failure do
            {:error, code}
            when code in [
                   :revision_conflict,
                   :invalid_store,
                   :history_header_invalid,
                   :history_manifest_mismatch,
                   :history_selection_failed,
                   :history_row_invalid,
                   :sqlite_commit_failed
                 ] ->
              code

            _ ->
              :history_selection_failed
          end

        Trace.emit(:store_failure, %{
          component: :sqlite,
          stage: :select,
          project: project,
          revision: expected,
          reason: reason,
          duration_ms: System.monotonic_time(:millisecond) - started
        })

        {:error, :store_unavailable}
    end
  end

  def work_range(_, _, _, _, _, _), do: {:error, :invalid_history_range}

  defp select_work_range(conn, project, from, until_ms, limit) do
    where = "kind='work' AND project_id=? AND #{@history_time}>=? AND #{@history_time}<?"
    args = [project, from, until_ms]

    with {:ok, {:row, [count]}} <-
           query(conn, "SELECT COUNT(*) FROM jarvis_history_rows WHERE " <> where, args),
         true <- is_integer(count) and count >= 0,
         {:ok, stmt} <-
           SQL.prepare(
             conn,
             "SELECT id,payload FROM jarvis_history_rows WHERE " <>
               where <>
               " ORDER BY #{@history_time} DESC,id DESC LIMIT ?"
           ) do
      try do
        with :ok <- SQL.bind(stmt, args ++ [limit]),
             {:ok, rows} <- read_work_range(conn, stmt, project, from, until_ms, limit, []),
             true <- length(rows) == min(count, limit) do
          {:ok, {rows, count}}
        else
          {:error, :history_row_invalid} = error -> error
          _ -> {:error, :history_selection_failed}
        end
      after
        SQL.release(conn, stmt)
      end
    else
      _ -> {:error, :history_selection_failed}
    end
  end

  defp read_work_range(conn, stmt, project, from, until_ms, remaining, acc) do
    case SQL.step(conn, stmt) do
      :done ->
        {:ok, Enum.reverse(acc)}

      {:row, [id, payload]} when remaining > 0 ->
        with true <- is_binary(payload) and byte_size(payload) <= @max_row_bytes,
             {:ok,
              %{
                "kind" => "work_sample",
                "id" => ^id,
                "project_id" => ^project,
                "observed_at_ms" => observed
              } = row} <- JSON.decode(payload),
             true <- is_integer(observed) and observed >= from and observed < until_ms,
             true <- id == Jarvis.Contract.digest(Map.delete(row, "id")) do
          read_work_range(conn, stmt, project, from, until_ms, remaining - 1, [row | acc])
        else
          _ -> {:error, :history_row_invalid}
        end

      _ ->
        {:error, :history_row_invalid}
    end
  end

  defp archive_total(data, kind),
    do:
      data |> Map.get("archive_counts", %{}) |> Map.values() |> Enum.map(& &1[kind]) |> Enum.sum()

  defp archive_counts(conn) do
    with {:ok, stmt} <-
           SQL.prepare(
             conn,
             "SELECT project_id,kind,COUNT(*) FROM jarvis_archive GROUP BY project_id,kind"
           ) do
      try do
        archive_count_rows(conn, stmt, %{})
      after
        SQL.release(conn, stmt)
      end
    end
  end

  defp archive_count_rows(conn, stmt, acc) do
    case SQL.step(conn, stmt) do
      :done ->
        {:ok, acc}

      {:row, [project, kind, count]}
      when kind in ["work", "interpretation"] and is_integer(count) and count > 0 ->
        row = Map.get(acc, project, %{"work" => 0, "interpretation" => 0}) |> Map.put(kind, count)
        archive_count_rows(conn, stmt, Map.put(acc, project, row))

      _ ->
        {:error, :archive_invalid}
    end
  end

  defp validate_archive(conn, data) do
    with {:ok, counts} <- archive_counts(conn),
         true <- counts == data["archive_counts"],
         :ok <- validate_archive_refs(conn, data) do
      :ok
    else
      _ -> {:error, :archive_invalid}
    end
  end

  defp validate_archive_refs(conn, data) do
    frozen =
      data["world_knowledge"]
      |> Map.values()
      |> Enum.flat_map(& &1["context"]["evidence"])
      |> Map.new(&{&1["id"], &1})

    Enum.reduce_while(data["archive_refs"], :ok, fn {id, project}, :ok ->
      case archive_lookup(conn, project, "work", id) do
        {:ok, row} ->
          if row == frozen[id], do: {:cont, :ok}, else: {:halt, {:error, :archive_invalid}}

        _ ->
          {:halt, {:error, :archive_invalid}}
      end
    end)
  end

  defp write_archive(conn, previous, data, {moved, promoted}) do
    removed_projects =
      Map.keys(Map.get(previous, "archive_counts", %{})) -- Map.keys(data["archive_counts"])

    # A zero count caused by promotion is not a forgetting request. Exact
    # promotions are removed first and the count check fences all mutations.
    with true <-
           Enum.all?(promoted, fn {kind, row} ->
             archive_lookup(conn, row["project_id"], kind, row["id"]) == {:ok, row}
           end) || {:error, :archive_invalid},
         :ok <-
           Enum.reduce_while(promoted, :ok, fn {kind, row}, :ok ->
             with {:ok, :done} <-
                    query(conn, "DELETE FROM jarvis_archive WHERE kind=? AND id=?", [
                      kind,
                      row["id"]
                    ]),
                  {:ok, 1} <- SQL.changes(conn) do
               {:cont, :ok}
             else
               _ -> {:halt, {:error, :archive_invalid}}
             end
           end),
         :ok <-
           Enum.reduce_while(removed_projects, :ok, fn project, :ok ->
             if Enum.any?(promoted, fn {_, row} -> row["project_id"] == project end) do
               {:cont, :ok}
             else
               expected_count = previous["archive_counts"][project] |> Map.values() |> Enum.sum()

               with {:ok, :done} <-
                      query(conn, "DELETE FROM jarvis_archive WHERE project_id=?", [project]),
                    {:ok, ^expected_count} <- SQL.changes(conn) do
                 {:cont, :ok}
               else
                 _ -> {:halt, {:error, :archive_invalid}}
               end
             end
           end),
         :ok <-
           Enum.reduce_while(moved, :ok, fn {kind, row, pending}, :ok ->
             at = if kind == "work", do: row["observed_at_ms"], else: row["created_at_ms"]
             anchor = if kind == "interpretation", do: row["context"]["anchor_id"], else: nil
             commit = if kind == "work", do: row["data"]["commit"], else: nil
             packed = if kind == "interpretation", do: compact_cold_context(conn, row), else: row
             payload = JSON.encode!(packed)

             if byte_size(payload) <= @max_row_bytes do
               case query(
                      conn,
                      "INSERT INTO jarvis_archive(kind,id,project_id,at_ms,anchor,commit_id,pending,payload) VALUES (?,?,?,?,?,?,?,?)",
                      [
                        kind,
                        row["id"],
                        row["project_id"],
                        at,
                        anchor,
                        commit,
                        if(pending, do: 1, else: 0),
                        payload
                      ]
                    ) do
                 {:ok, :done} -> {:cont, :ok}
                 _ -> {:halt, {:error, :archive_invalid}}
               end
             else
               {:halt, {:error, :history_row_size_limit}}
             end
           end),
         :ok <- validate_archive_delta(conn, previous, data, moved, promoted, removed_projects) do
      :ok
    end
  end

  defp validate_archive_delta(conn, previous, data, moved, promoted, removed_projects) do
    counts = Map.get(previous, "archive_counts", %{})
    expected = Map.put(previous, "archive_counts", counts)

    expected =
      Enum.reduce(promoted, expected, fn {kind, row}, acc ->
        Jarvis.Core.WorldModel.Archive.add_count(acc, row["project_id"], kind, -1)
      end)

    forgotten =
      Enum.reject(removed_projects, fn project ->
        Enum.any?(promoted, fn {_, row} -> row["project_id"] == project end)
      end)

    expected = update_in(expected, ["archive_counts"], &Map.drop(&1, forgotten))

    expected =
      Enum.reduce(moved, expected, fn {kind, row, _}, acc ->
        Jarvis.Core.WorldModel.Archive.add_count(acc, row["project_id"], kind, 1)
      end)

    if expected["archive_counts"] == data["archive_counts"] do
      if moved != [] or promoted != [] or previous["archive_refs"] != data["archive_refs"],
        do: validate_archive_refs(conn, data),
        else: :ok
    else
      {:error, :archive_invalid}
    end
  end

  defp archive_lookup(conn, project, kind, id) do
    case query(
           conn,
           "SELECT payload FROM jarvis_archive WHERE project_id=? AND kind=? AND id=?",
           [project, kind, id]
         ) do
      {:ok, {:row, [payload]}} -> decode_archive(conn, kind, project, id, payload)
      {:ok, :done} -> {:error, :not_retained}
      _ -> {:error, :archive_invalid}
    end
  end

  defp original_work(conn, project, id) do
    case query(
           conn,
           "SELECT payload FROM jarvis_history_rows WHERE project_id=? AND kind='work' AND id=?",
           [project, id]
         ) do
      {:ok, {:row, [payload]}} -> decode_archive(conn, "work", project, id, payload)
      {:ok, :done} -> archive_lookup(conn, project, "work", id)
      _ -> {:error, :archive_invalid}
    end
  end

  defp compact_cold_context(conn, row) do
    update_in(row, ["context", "evidence"], fn evidence ->
      Enum.map(evidence, fn original ->
        if original["kind"] == "work_sample" and original["data"]["source_id"] == "checkout" and
             original_work(conn, row["project_id"], original["id"]) == {:ok, original},
           do: %{"work_ref" => original["id"]},
           else: original
      end)
    end)
  end

  defp expand_cold_context(conn, row) do
    case Enum.reduce_while(row["context"]["evidence"], {:ok, %{}}, fn
           %{"work_ref" => id} = ref, {:ok, acc} when map_size(ref) == 1 ->
             case original_work(conn, row["project_id"], id) do
               {:ok, original} -> {:cont, {:ok, Map.put(acc, {"work", id}, original)}}
               _ -> {:halt, {:error, :history_reference_invalid}}
             end

           _, {:ok, acc} ->
             {:cont, {:ok, acc}}
         end) do
      {:ok, originals} -> expand_context(row, originals)
      error -> error
    end
  end

  defp decode_archive(conn, kind, project, id, payload) do
    with true <- is_binary(payload) and byte_size(payload) <= @max_row_bytes,
         {:ok, %{"id" => ^id, "project_id" => ^project} = raw} <- JSON.decode(payload),
         {:ok, row} <- if(kind == "work", do: {:ok, raw}, else: expand_cold_context(conn, raw)),
         true <-
           if(kind == "work",
             do: Knowledge.valid_evidence?(row, "work_sample"),
             else: Knowledge.valid_record?(id, row)
           ) do
      {:ok, row}
    else
      _ -> {:error, :archive_invalid}
    end
  end

  defp archive_select(conn, project, kind, sql, args, limit) do
    with {:ok, stmt} <- SQL.prepare(conn, sql) do
      try do
        with :ok <- SQL.bind(stmt, args), do: archive_read(conn, stmt, project, kind, limit, [])
      after
        SQL.release(conn, stmt)
      end
    end
  end

  defp archive_read(conn, stmt, project, kind, remaining, acc) do
    case SQL.step(conn, stmt) do
      :done ->
        {:ok, Enum.reverse(acc)}

      {:row, [id, payload]} when remaining > 0 ->
        with {:ok, row} <- decode_archive(conn, kind, project, id, payload),
             do: archive_read(conn, stmt, project, kind, remaining - 1, [row | acc])

      _ ->
        {:error, :archive_invalid}
    end
  end

  defp archive_range(conn, project, from, until_ms, limit) do
    where = "project_id=? AND kind='work' AND at_ms>=? AND at_ms<?"
    args = [project, from, until_ms]

    with {:ok, {:row, [count]}} <-
           query(conn, "SELECT COUNT(*) FROM jarvis_archive WHERE " <> where, args),
         {:ok, rows} <-
           archive_select(
             conn,
             project,
             "work",
             "SELECT id,payload FROM jarvis_archive WHERE " <>
               where <> " ORDER BY at_ms DESC,id DESC LIMIT ?",
             args ++ [limit],
             limit
           ),
         true <- length(rows) == min(count, limit) do
      {:ok, {rows, count}}
    else
      _ -> {:error, :archive_invalid}
    end
  end

  # Never expose a mismatched revision's private header as a read result.
  defp read_revision(conn, expected) do
    case read_header(conn) do
      {:ok, ^expected, _} -> :ok
      {:ok, _, _} -> {:error, :revision_conflict}
      {:error, _} = error -> error
    end
  end

  @doc false
  def cold_record(conn, expected, project, kind, id) when kind in ["work", "interpretation"] do
    transaction(conn, "BEGIN", fn ->
      with :ok <- read_revision(conn, expected), do: archive_lookup(conn, project, kind, id)
    end)
  end

  @doc false
  def cold_commit(conn, expected, project, commit) do
    transaction(conn, "BEGIN", fn ->
      with :ok <- read_revision(conn, expected),
           {:ok, works} <-
             archive_select(
               conn,
               project,
               "work",
               "SELECT id,payload FROM jarvis_archive WHERE project_id=? AND kind='work' AND commit_id=? AND json_extract(payload,'$.data.representation')='git_commit' ORDER BY at_ms DESC,id DESC LIMIT ?",
               [project, commit, Knowledge.work_capacity() + 1],
               Knowledge.work_capacity()
             ),
           true <- works == [] or Knowledge.complete_commit?(works) do
        Enum.reduce_while(works, {:ok, []}, fn row, {:ok, acc} ->
          case archive_select(
                 conn,
                 project,
                 "interpretation",
                 "SELECT id,payload FROM jarvis_archive WHERE project_id=? AND kind='interpretation' AND anchor=? ORDER BY at_ms,id LIMIT ?",
                 [project, row["id"], Knowledge.interpretation_capacity() + 1],
                 Knowledge.interpretation_capacity()
               ) do
            {:ok, attempts} ->
              {:cont, {:ok, acc ++ [{"work", row} | Enum.map(attempts, &{"interpretation", &1})]}}

            error ->
              {:halt, error}
          end
        end)
      else
        {:error, :revision_conflict} = error -> error
        _ -> {:error, :archive_invalid}
      end
    end)
  end

  @doc false
  def cold_bases(conn, expected, project) do
    transaction(conn, "BEGIN", fn ->
      with :ok <- read_revision(conn, expected),
           {:ok, stmt} <-
             SQL.prepare(
               conn,
               "SELECT commit_id FROM jarvis_archive WHERE project_id=? AND kind='work' AND json_extract(payload,'$.data.representation')='git_commit' GROUP BY commit_id ORDER BY MAX(at_ms) DESC LIMIT 256"
             ) do
        try do
          with :ok <- SQL.bind(stmt, [project]), do: read_bases(conn, stmt, [])
        after
          SQL.release(conn, stmt)
        end
      end
    end)
  end

  defp read_bases(conn, stmt, acc) do
    case SQL.step(conn, stmt) do
      :done -> {:ok, Enum.reverse(acc)}
      {:row, [id]} when is_binary(id) -> read_bases(conn, stmt, [id | acc])
      _ -> {:error, :archive_invalid}
    end
  end

  # Bounded indexed keyset pagination, with optional literal keyword match.
  # User text is always a bound parameter, never SQL or a locator.
  @doc false
  def cold_search(conn, expected, project, kind, term, before, limit)
      when kind in ["work", "interpretation"] and limit in 1..32 do
    {at, id} = before || {253_402_300_799_999, "~"}

    transaction(conn, "BEGIN", fn ->
      with :ok <- read_revision(conn, expected) do
        archive_select(
          conn,
          project,
          kind,
          "SELECT id,payload FROM jarvis_archive WHERE project_id=? AND kind=? AND (at_ms<? OR (at_ms=? AND id<?)) AND instr(lower(CASE WHEN kind='work' THEN coalesce(json_extract(payload,'$.data.label'),'') || char(10) || coalesce(json_extract(payload,'$.data.commit'),'') || char(10) || coalesce(json_extract(payload,'$.data.text'),'') ELSE coalesce(json_extract(payload,'$.result.summary.text'),'') || char(10) || coalesce(json_extract(payload,'$.context.evidence[0].data.label'),(SELECT json_extract(w.payload,'$.data.label') FROM jarvis_history_rows w WHERE w.kind='work' AND w.id=jarvis_archive.anchor),(SELECT json_extract(w.payload,'$.data.label') FROM jarvis_archive w WHERE w.kind='work' AND w.id=jarvis_archive.anchor),'') || char(10) || coalesce(json_extract(payload,'$.context.evidence[0].data.text'),(SELECT json_extract(w.payload,'$.data.text') FROM jarvis_history_rows w WHERE w.kind='work' AND w.id=jarvis_archive.anchor),(SELECT json_extract(w.payload,'$.data.text') FROM jarvis_archive w WHERE w.kind='work' AND w.id=jarvis_archive.anchor),'') || char(10) || coalesce(json_extract(payload,'$.reason'),'') END),lower(?))>0 ORDER BY at_ms DESC,id DESC LIMIT ?",
          [project, kind, at, at, id, term, limit],
          limit
        )
      end
    end)
  end

  defp index_resources(conn, old, next, {moved, _promoted}, version, previous, data) do
    moved_ids = MapSet.new(for {"work", row, _} <- moved, do: row["id"])

    removed =
      for {{"work", id}, _} <- old,
          not Map.has_key?(next, {"work", id}) and not MapSet.member?(moved_ids, id),
          do: id

    forgotten =
      Map.keys(Map.get(previous, "archive_counts", %{})) -- Map.keys(data["archive_counts"])

    # Only explicit deletion, not promotion of the last cold row, removes
    # the entire project index. Hot deletion and cold movement remain distinct.
    forgotten =
      Enum.filter(forgotten, fn project ->
        not Map.has_key?(data["projects"], project) or
          not Enum.any?(data["work_samples"], &(&1["project_id"] == project))
      end)

    inserted =
      for {{"work", id}, row} <- next, version < 3 or not Map.has_key?(old, {"work", id}), do: row

    inserted = inserted ++ for {"work", row, _} <- moved, do: row

    with :ok <-
           resource_delete(
             conn,
             "DELETE FROM jarvis_resource_observations WHERE work_id=?",
             removed
           ),
         :ok <-
           resource_delete(
             conn,
             "DELETE FROM jarvis_resource_observations WHERE project_id=?",
             forgotten
           ),
         :ok <-
           Enum.reduce_while(inserted, :ok, fn row, :ok ->
             case index_work(conn, row) do
               :ok -> {:cont, :ok}
               error -> {:halt, error}
             end
           end),
         do: :ok
  end

  defp resource_delete(conn, sql, values) do
    Enum.reduce_while(values, :ok, fn value, :ok ->
      case query(conn, sql, [value]) do
        {:ok, :done} -> {:cont, :ok}
        _ -> {:halt, {:error, :archive_invalid}}
      end
    end)
  end

  defp index_work(conn, row) do
    if row["data"]["source_id"] == "checkout" do
      Enum.reduce_while(Jarvis.Core.WorldModel.WorkMemory.resource_paths(row), :ok, fn label,
                                                                                       :ok ->
        id =
          Base.encode16(:crypto.hash(:sha256, row["project_id"] <> ":" <> String.downcase(label)),
            case: :lower
          )

        case query(
               conn,
               "INSERT OR IGNORE INTO jarvis_resource_observations VALUES (?,?,?,?,?,?)",
               [
                 row["project_id"],
                 id,
                 label,
                 row["id"],
                 row["observed_at_ms"],
                 row["data"]["commit"]
               ]
             ) do
          {:ok, :done} -> {:cont, :ok}
          _ -> {:halt, {:error, :archive_invalid}}
        end
      end)
    else
      :ok
    end
  end

  @doc false
  def resource_threads(conn, expected, project, workspace) do
    transaction(conn, "BEGIN", fn ->
      with :ok <- read_revision(conn, expected),
           {:ok, stmt} <-
             SQL.prepare(
               conn,
               "SELECT resource_id,MAX(at_ms),COUNT(*) FROM jarvis_resource_observations WHERE project_id=? GROUP BY resource_id ORDER BY MAX(at_ms) DESC,resource_id LIMIT 24"
             ) do
        try do
          with :ok <- SQL.bind(stmt, [project]),
               do: read_threads(conn, stmt, project, workspace, [])
        after
          SQL.release(conn, stmt)
        end
      end
    end)
  end

  defp read_threads(conn, stmt, project, workspace, acc) do
    case SQL.step(conn, stmt) do
      :done ->
        {:ok, Enum.reverse(acc)}

      {:row, [resource, at, count]} ->
        with {:ok, {:row, [label, id, commit]}} <-
               query(
                 conn,
                 "SELECT label,work_id,commit_id FROM jarvis_resource_observations WHERE project_id=? AND resource_id=? ORDER BY at_ms DESC,work_id DESC LIMIT 1",
                 [project, resource]
               ) do
          active =
            case workspace do
              %{"complete" => true, "resources" => ids} ->
                if resource in ids, do: "changed", else: "not_observed_changed"

              _ ->
                "unknown"
            end

          row = %{
            "id" => Jarvis.Contract.digest({project, resource}),
            "project_id" => project,
            "label" => label,
            "state" => active,
            "observations" => count,
            "last_observed_at_ms" => at,
            "evidence_ids" => [id],
            "latest_commit" => commit
          }

          read_threads(conn, stmt, project, workspace, [row | acc])
        end

      _ ->
        {:error, :archive_invalid}
    end
  end

  defp transaction(conn, begin_sql, fun) do
    with :ok <- SQL.execute(conn, begin_sql) do
      try do
        case fun.() do
          {:ok, _} = result ->
            case SQL.execute(conn, "COMMIT") do
              :ok -> result
              _ -> rollback(conn, {:error, :sqlite_commit_failed})
            end

          error ->
            rollback(conn, error)
        end
      catch
        kind, reason ->
          SQL.execute(conn, "ROLLBACK")
          :erlang.raise(kind, reason, __STACKTRACE__)
      end
    end
  end

  defp rollback(conn, result) do
    SQL.execute(conn, "ROLLBACK")
    result
  end

  @impl true
  def close(conn), do: SQL.close(conn)

  defp query(conn, sql, args) do
    with {:ok, stmt} <- SQL.prepare(conn, sql) do
      try do
        with :ok <- SQL.bind(stmt, args), do: {:ok, SQL.step(conn, stmt)}
      after
        SQL.release(conn, stmt)
      end
    end
  end
end
