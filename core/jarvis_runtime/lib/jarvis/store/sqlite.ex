defmodule Jarvis.Store.SQLite do
  @moduledoc "SQLite-backed atomic profile ledger. Host supplies a private database path and installs the optional Exqlite driver."
  @behaviour Jarvis.Store
  alias Exqlite.Sqlite3, as: SQL
  @compile {:no_warn_undefined, Exqlite.Sqlite3}
  @max_bytes 16_000_000

  @doc false
  def backfill_fits?(data) do
    # The single ledger contains original rows and copied evidence contexts.
    # Keep headroom for a subsequently settled interpretation and live writes.
    byte_size(JSON.encode!(data)) <= @max_bytes - 1_000_000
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
         {:ok, :done} <-
           query(conn, "INSERT OR IGNORE INTO jarvis_ledger VALUES (1,0,?)", [
             JSON.encode!(Jarvis.Core.Ledger.new())
           ]) do
      :ok
    end
  end

  @impl true
  def load(conn) do
    with {:ok, {:row, [revision, payload]}} <-
           query(conn, "SELECT revision,payload FROM jarvis_ledger WHERE id=1", []),
         true <- is_binary(payload) and byte_size(payload) <= @max_bytes,
         {:ok, data} <- JSON.decode(payload),
         true <- Jarvis.Core.Ledger.valid?(data) and data["revision"] == revision do
      {:ok, data}
    else
      _ -> {:error, :invalid_store}
    end
  end

  @impl true
  def save(conn, expected, data) do
    payload = JSON.encode!(data)

    with true <- byte_size(payload) <= @max_bytes || {:error, :ledger_size_limit},
         {:ok, :done} <-
           query(
             conn,
             "UPDATE jarvis_ledger SET revision=?, payload=? WHERE id=1 AND revision=?",
             [data["revision"], payload, expected]
           ),
         {:ok, 1} <- SQL.changes(conn) do
      {:ok, conn}
    else
      failure ->
        {stage, reason} =
          case failure do
            {:error, :ledger_size_limit} -> {:encode, :ledger_size_limit}
            {:ok, n} when is_integer(n) -> {:compare_and_swap, :revision_conflict}
            {:ok, {:error, _}} -> {:update, :sqlite_step_failed}
            {:error, _} -> {:update_or_changes, :sqlite_error}
            _ -> {:update_or_changes, :unexpected_sqlite_result}
          end

        Jarvis.Diagnostics.emit(:store_failure, %{
          component: :sqlite,
          stage: stage,
          reason: reason,
          previous_revision: expected,
          revision: data["revision"],
          bytes: byte_size(payload)
        })

        {:error, :store_write_failed}
    end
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
