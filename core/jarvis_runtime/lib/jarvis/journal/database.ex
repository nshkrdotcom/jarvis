defmodule Jarvis.Journal.Database do
  @moduledoc "Exclusive creation, non-creating inspection, and pooled journal ownership."
  alias Exqlite.Sqlite3, as: Native
  alias Jarvis.Journal
  alias Jarvis.Journal.Repo
  alias Jarvis.Journal.Migrations

  @migrations [
    {20_261_211_000_100, Migrations.CreateJournal},
    {20_261_211_000_200, Migrations.CreateWorkQueue}
  ]
  @versions Enum.map(@migrations, &elem(&1, 0))

  # Hosts hold their profile lock before calling these functions. Only explicit
  # creation creates files; an ordinary open can never initialize a missing DB.
  def create(path, parameters) do
    # Exqlite can retain prepared statements on the calling process heap.
    # End the migration process before taking the exclusive publication lock.
    task = Task.async(fn -> initialize(path, parameters) end)
    with :ok <- Task.await(task, :infinity), do: seal(path)
  end

  defp initialize(path, parameters) do
    Process.flag(:sensitive, true)

    with {:ok, file} <- File.open(path, [:write, :exclusive, :binary]),
         :ok <- File.close(file),
         {:ok, db} <- Native.open(path, mode: :readwrite),
         :ok <- bootstrap_wal(db),
         {:ok, repo} <- start_repo(path, 2) do
      result =
        try do
          versions =
            Ecto.Migrator.run(Repo, @migrations, :up,
              all: true,
              dynamic_repo: repo,
              log: false,
              log_migrations_sql: false,
              log_migrator_sql: false
            )

          with true <- Enum.sort(versions) == @versions,
               {:ok, :created} <- Journal.initialize(Map.put(parameters, :db, repo)) do
            verify_repo(repo)
          end
        rescue
          _ -> {:error, :storage}
        after
          close(repo)
        end

      if result == :ok, do: :ok, else: {:error, :recovery_required}
    else
      _ -> {:error, :recovery_required}
    end
  end

  def open(path) do
    with {:ok, %{type: :regular, links: 1}} <- File.lstat(path),
         {:ok, db} <- Native.open(path, mode: :readwrite),
         :ok <- bootstrap_wal(db),
         # SQLite has one writer. Queue the short runtime transactions (Oban
         # included) at checkout instead of competing for the WAL writer lock.
         # Only the migrator needs a second connection.
         {:ok, repo} <- start_repo(path, 1) do
      case verify_repo(repo) do
        :ok ->
          {:ok, repo}

        _ ->
          close(repo)
          {:error, :recovery_required}
      end
    else
      _ -> {:error, :recovery_required}
    end
  end

  # This is deliberately native, read-only and non-creating. It must run before
  # starting a writable pool, including recovery of a pending restriction.
  def inspect_existing(path, profile, store, guards, digest, revision) do
    case inspect_selection(path, profile, store, guards) do
      {:ok, %{revision: ^revision, digest: ^digest}} -> :ok
      _ -> {:error, :recovery_required}
    end
  end

  def inspect_selection(path, profile, store, guards) when is_list(guards) do
    with {:ok, %{type: :regular, links: 1}} <- File.lstat(path),
         {:ok, db} <- Native.open(path, mode: :readonly) do
      try do
        with {:ok, [[^profile, ^store, token, revision, <<_::256>> = digest, mode]]} <-
               rows(
                 db,
                 "SELECT profile_id,store_id,guard_token,config_rev,config_digest,mode FROM profile WHERE singleton=1",
                 []
               ),
             true <-
               token in guards and mode in ["ready", "disarmed"] and is_integer(revision) and
                 revision > 0,
             {:ok, versions} <-
               rows(db, "SELECT version FROM schema_migrations ORDER BY version", []),
             true <- List.flatten(versions) == @versions,
             {:ok, [["ok"]]} <- rows(db, "PRAGMA integrity_check", []),
             {:ok, []} <- rows(db, "PRAGMA foreign_key_check", []) do
          {:ok, %{revision: revision, digest: digest}}
        else
          _ -> {:error, :recovery_required}
        end
      after
        Native.close(db)
      end
    else
      _ -> {:error, :recovery_required}
    end
  end

  def inspect_summary(path) do
    with {:ok, %{type: :regular, links: 1}} <- File.lstat(path),
         {:ok, db} <- Native.open(path, mode: :readonly) do
      try do
        with {:ok, [["disarmed"]]} <- rows(db, "SELECT mode FROM profile WHERE singleton=1", []),
             {:ok, [[cut]]} <- rows(db, Journal.SQL.statement!("backup_cut"), []),
             {:ok, counts} <- rows(db, Journal.SQL.statement!("backup_counts"), []),
             {:ok, streams} <- rows(db, Journal.SQL.statement!("backup_streams"), []) do
          {:ok, %{cut: cut, counts: counts, streams: streams}}
        else
          _ -> {:error, :snapshot_failed}
        end
      after
        Native.close(db)
      end
    else
      _ -> {:error, :snapshot_failed}
    end
  end

  # SQLite supplies a consistent compact snapshot, including committed WAL
  # contents. Caller owns the stopped profile and an empty private stage.
  def backup(repo, path) do
    with {:error, :enoent} <- File.lstat(path),
         {:ok, _} <-
           Repo.on(repo, fn ->
             Repo.query("VACUUM INTO ?", [path], log: false, timeout: 180_000)
           end),
         :ok <- protect(path),
         {:ok, file} <- File.open(path, [:read, :write, :binary]) do
      try do
        :file.sync(file)
      after
        File.close(file)
      end
    else
      _ -> {:error, :snapshot_failed}
    end
  rescue
    _ -> {:error, :snapshot_failed}
  end

  # Only on an unpublished staged restore. Jobs are disposable execution
  # opportunities; domain work and accepted results remain in the journal.
  def reset_jobs(repo) do
    case Repo.on(repo, fn ->
           Repo.query("DELETE FROM oban_jobs", [], log: false)
         end) do
      {:ok, _} -> :ok
      _ -> {:error, :restore_failed}
    end
  end

  def protect(path) do
    case :os.type() do
      {:win32, _} -> :ok
      _ -> File.chmod(path, 0o600)
    end
  end

  def close(repo) when is_pid(repo) do
    if Process.alive?(repo), do: Supervisor.stop(repo, :normal), else: :ok
  end

  defp start_repo(path, size) do
    with {:ok, _} <- Application.ensure_all_started(:ecto_sqlite3),
         {:ok, _} <- Application.ensure_all_started(:oban) do
      Repo.start_link(
        name: nil,
        database: path,
        mode: :readwrite,
        pool_size: size,
        journal_mode: :wal,
        synchronous: :full,
        foreign_keys: :on,
        secure_delete: :on,
        # Reserve writes at transaction entry, including Oban transactions.
        # Deferred snapshots leave the WAL writer free.
        default_transaction_mode: :immediate,
        busy_timeout: 2_000,
        log: false,
        stacktrace: false,
        show_sensitive_data_on_connection_error: false
      )
    end
  end

  defp bootstrap_wal(db) do
    try do
      Native.execute(db, "PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;")
    after
      Native.close(db)
    end
  end

  def seal(path), do: seal(path, System.monotonic_time(:millisecond) + 2_000)

  defp seal(path, deadline) do
    case checkpoint(path) do
      :ok ->
        :ok

      {:error, reason} when reason in ["Database busy", "database is locked"] ->
        if System.monotonic_time(:millisecond) < deadline do
          Process.sleep(10)
          seal(path, deadline)
        else
          {:error, :busy}
        end

      _ ->
        {:error, :recovery_required}
    end
  end

  defp checkpoint(path) do
    with {:ok, db} <- Native.open(path, mode: :readwrite) do
      try do
        # Staging publication moves a single complete database, not a live WAL.
        with :ok <- Native.set_busy_timeout(db, 2_000),
             {:ok, [[0, _, _]]} <- rows(db, "PRAGMA wal_checkpoint(TRUNCATE)", []),
             {:ok, [["delete"]]} <- rows(db, "PRAGMA journal_mode=DELETE", []),
             do: :ok
      after
        Native.close(db)
      end
    end
  end

  defp verify_repo(repo) do
    Repo.on(repo, fn ->
      for {sql, expected} <- [
            {"PRAGMA foreign_keys", [[1]]},
            {"PRAGMA synchronous", [[2]]},
            {"PRAGMA journal_mode", [["wal"]]},
            {"PRAGMA secure_delete", [[1]]},
            # Exqlite installs a cancellable busy handler. SQLite reports zero
            # for PRAGMA busy_timeout with this handler. Test actual contention.
            {"PRAGMA integrity_check", [["ok"]]},
            {"PRAGMA foreign_key_check", []},
            {"SELECT count(*) FROM retention_policy WHERE ttl_us IS NOT NULL AND
              NOT ((class='editor-snapshots' AND ttl_us=2592000000000)
              OR (class='native-events' AND ttl_us=604800000000))", [[0]]},
            {"SELECT count(*) FROM retention_entry e JOIN retention_policy p USING(scope,class)
              JOIN artifact a ON a.scope=e.scope AND a.id=e.artifact
              WHERE e.expires_us IS NOT (a.recorded_us + p.ttl_us)", [[0]]},
            {"SELECT version FROM schema_migrations ORDER BY version", Enum.map(@versions, &[&1])}
          ] do
        {:ok, %{rows: ^expected}} = Repo.query(sql, [], log: false)
      end

      :ok
    end)
  rescue
    _ -> {:error, :recovery_required}
  end

  defp rows(db, sql, args) do
    with {:ok, stmt} <- Native.prepare(db, sql) do
      try do
        :ok = Native.bind(stmt, args)
        Native.fetch_all(db, stmt)
      after
        Native.release(db, stmt)
      end
    end
  end
end
