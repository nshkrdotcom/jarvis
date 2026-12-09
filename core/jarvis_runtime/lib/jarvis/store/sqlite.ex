defmodule Jarvis.Store.SQLite do
  @moduledoc """
  Atomic private SQLite ledger. Work and interpretation records are stored as
  individually keyed rows; the metadata payload retains their exact membership
  and work order. Legacy inline snapshots are migrated on the first successful
  revision commit, never on open. The logical ledger contract is unchanged.
  """
  @behaviour Jarvis.Store
  alias Exqlite.Sqlite3, as: SQL
  alias Jarvis.Core.Ledger
  alias Jarvis.Core.WorldModel.Knowledge
  alias Jarvis.Diagnostics, as: Trace
  @compile {:no_warn_undefined, Exqlite.Sqlite3}
  @max_bytes 16_000_000
  @max_row_bytes 262_144
  @format "jarvis_history_rows_v1"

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
               (Ledger.valid?(data) and data["revision"] == revision) || {:error, :ledger_invalid} do
          {:ok, {data, normalized?(stored)}}
        end
      end)

    case result do
      {:ok, {data, normalized}} ->
        Trace.emit(:store_history, %{
          component: :sqlite,
          stage: :load,
          status: :ok,
          normalized: normalized,
          work_count: length(Map.get(data, "work_samples", [])),
          interpretation_count: map_size(Map.get(data, "world_knowledge", %{})),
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
  def save(conn, expected, data), do: persist(conn, expected, nil, data)

  @doc false
  # The runtime owns this connection and supplies its last committed ledger.
  # Revision and manifest checks fence the incremental path. Other callers use
  # save/3, which reconstructs the prior value inside the write transaction.
  def save(conn, expected, previous, data), do: persist(conn, expected, previous, data)

  defp persist(conn, expected, previous, data) do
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
               {:ok, inserted, removed} <- write_delta(conn, old, next),
               {:ok, :done} <-
                 query(
                   conn,
                   "UPDATE jarvis_ledger SET revision=?, payload=? WHERE id=1 AND revision=?",
                   [data["revision"], payload, expected]
                 ),
               {:ok, 1} <- SQL.changes(conn) do
            {:ok, {not normalized?(stored), inserted, removed}}
          else
            {:ok, n} when is_integer(n) -> {:error, :revision_conflict}
            {:error, reason} when is_atom(reason) -> {:error, reason}
            _ -> {:error, :sqlite_write_failed}
          end
        end)
      end

    case result do
      {:ok, {migrated, inserted, removed}} ->
        if migrated or inserted > 0 or removed > 0 do
          Trace.emit(:store_history, %{
            component: :sqlite,
            stage: if(migrated, do: :migration, else: :delta),
            status: :ok,
            normalized: true,
            revision: data["revision"],
            previous_revision: expected,
            work_count: length(Map.get(data, "work_samples", [])),
            interpretation_count: map_size(Map.get(data, "world_knowledge", %{})),
            rows_written: inserted,
            rows_deleted: removed,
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
                   :sqlite_commit_failed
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

  defp normalized?(%{"format" => @format}), do: true
  defp normalized?(_), do: false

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

  defp restore(conn, %{"format" => @format} = stored) do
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
      {:ok,
       stored["ledger"]
       |> Map.put("work_samples", Enum.map(work_ids, &Map.fetch!(rows, {"work", &1})))
       |> Map.put(
         "world_knowledge",
         Map.new(interpretation_ids, &{&1, Map.fetch!(rows, {"interpretation", &1})})
       )}
    else
      {:error, :history_manifest_mismatch}
    end
  end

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

  defp history_rows(data) do
    work = Map.new(Map.get(data, "work_samples", []), &{{"work", &1["id"]}, &1})

    interpretations =
      Map.new(Map.get(data, "world_knowledge", %{}), fn {id, row} ->
        {{"interpretation", id}, row}
      end)

    Map.merge(work, interpretations)
  end

  defp previous_rows(conn, %{"format" => @format} = stored, nil, expected) do
    with {:ok, data} <- restore(conn, stored),
         true <- Ledger.valid?(data) and data["revision"] == expected do
      {:ok, history_rows(data)}
    else
      _ -> {:error, :invalid_store}
    end
  end

  defp previous_rows(_conn, %{"format" => @format} = stored, previous, expected) do
    # Only the runtime uses this path, with its own last successful commit.
    # Do not accept a stale revision or a mismatched membership/order vector.
    if valid_header?(stored) and previous["revision"] == expected and
         Map.take(header(previous), ~w(work_order interpretation_ids)) ==
           Map.take(stored, ~w(work_order interpretation_ids)) do
      {:ok, history_rows(previous)}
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
