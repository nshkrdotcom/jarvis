defmodule Jarvis.HistoryRowStoreTest do
  use ExUnit.Case, async: true
  alias Exqlite.Sqlite3, as: SQL
  alias Jarvis.Store.SQLite
  alias Jarvis.Core.Ledger
  alias Jarvis.Core.WorldModel.{Interpretation, Knowledge}

  @now 1_700_000_000_000
  @facts %{
    "branch" => "main",
    "modified" => 0,
    "staged" => 0,
    "untracked" => 0,
    "conflicted" => 0
  }

  setup do
    dir = Path.join(System.tmp_dir!(), "jarvis-row-store-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{path: Path.join(dir, "profile.sqlite3")}
  end

  defp fixture(count) do
    route = %{id: "mock", client: %{model: "fixture"}}

    Enum.reduce(1..count, Ledger.new() |> Ledger.enroll("work") |> Ledger.enroll("other"), fn n,
                                                                                              ledger ->
      project = if rem(n, 2) == 0, do: "work", else: "other"
      text = "Resource: path_#{n}.ex\n+def value, do: #{n}\n"
      digest = Base.encode16(:crypto.hash(:sha256, text), case: :lower)
      commit = Integer.to_string(n, 16) |> String.downcase() |> String.pad_leading(40, "0")

      sample = %{
        "application" => nil,
        "resource_id" => "checkout-history",
        "label" => "Committed checkout changes",
        "revision" => digest,
        "text" => text,
        "scan" => @facts,
        "representation" => "git_commit",
        "complete" => true,
        "content_sha256" => digest,
        "commit" => commit,
        "parent" => nil,
        "coverage" => %{"paths" => 1, "included" => 1, "withheld" => 0, "partial" => false}
      }

      assert {:ok, ledger} =
               Knowledge.record_checkout_work(ledger, project, sample, "checkout", @now + n)

      context = Knowledge.work_context(hd(ledger["work_samples"]), ledger)
      assert {:ok, running} = Knowledge.start(ledger, context, route, @now + n)

      assert {:ok, result} =
               Interpretation.reconcile(context, %{
                 "summary" => %{
                   "text" => "An isolated committed value was added.",
                   "evidence_refs" => "e1"
                 },
                 "hypotheses" => [],
                 "questions" => []
               })

      running
      |> Knowledge.settle(context["id"], "accepted", result, @now + n + 1)
      |> put_in(["checkout_frontiers", project], commit)
    end)
  end

  defp one(conn, sql, args \\ []) do
    assert {:ok, stmt} = SQL.prepare(conn, sql)

    try do
      assert :ok = SQL.bind(stmt, args)
      SQL.step(conn, stmt)
    after
      SQL.release(conn, stmt)
    end
  end

  defp legacy(path, data) do
    assert {:ok, db} = SQL.open(path)

    assert :ok =
             SQL.execute(
               db,
               "CREATE TABLE jarvis_ledger (id INTEGER PRIMARY KEY CHECK(id=1), revision INTEGER NOT NULL, payload TEXT NOT NULL)"
             )

    assert :done =
             one(db, "INSERT INTO jarvis_ledger VALUES (1,?,?)", [
               data["revision"],
               JSON.encode!(data)
             ])

    assert :ok = SQL.close(db)
  end

  test "legacy migration is atomic, exact and downgrade fails closed", %{path: path} do
    initial = fixture(4) |> Ledger.bump()
    assert Ledger.valid?(initial)
    legacy(path, initial)
    assert {:ok, db} = SQLite.open(path)

    try do
      assert {:ok, ^initial} = SQLite.load(db)
      assert {:row, [0]} = one(db, "SELECT COUNT(*) FROM jarvis_history_rows")
      # Fail after inserting the history rows, before switching the header.
      assert :ok =
               SQL.execute(
                 db,
                 "CREATE TRIGGER fail_header BEFORE UPDATE ON jarvis_ledger BEGIN SELECT RAISE(ABORT,'fixture'); END"
               )

      next = Ledger.bump(initial)
      assert {:error, :store_write_failed} = SQLite.save(db, initial["revision"], initial, next)
      assert {:ok, ^initial} = SQLite.load(db)
      assert {:row, [0]} = one(db, "SELECT COUNT(*) FROM jarvis_history_rows")
      assert :ok = SQL.execute(db, "DROP TRIGGER fail_header")
      assert {:ok, ^db} = SQLite.save(db, initial["revision"], initial, next)
      assert {:row, [8]} = one(db, "SELECT COUNT(*) FROM jarvis_history_rows")
      assert {:row, [payload]} = one(db, "SELECT payload FROM jarvis_ledger")

      assert {:ok, %{"format" => "jarvis_history_rows_v1", "ledger" => meta} = envelope} =
               JSON.decode(payload)

      refute Ledger.valid?(envelope)
      refute Map.has_key?(meta, "work_samples")
      refute Map.has_key?(meta, "world_knowledge")
      refute String.contains?(payload, "An isolated committed value")
      assert {:ok, ^next} = SQLite.load(db)
    after
      SQLite.close(db)
    end

    assert {:ok, db} = SQLite.open(path)

    try do
      assert {:ok, restored} = SQLite.load(db)
      assert restored == Ledger.bump(initial)
    after
      SQLite.close(db)
    end
  end

  test "row delta preserves unrelated records and rolls back failed forgetting", %{path: path} do
    assert {:ok, db} = SQLite.open(path)

    try do
      data = fixture(6) |> Ledger.bump()
      assert {:ok, ^db} = SQLite.save(db, 0, data)

      assert :ok =
               SQL.execute(
                 db,
                 "CREATE TRIGGER fail_insert BEFORE INSERT ON jarvis_history_rows BEGIN SELECT RAISE(ABORT,'fixture'); END; CREATE TRIGGER fail_update BEFORE UPDATE ON jarvis_history_rows BEGIN SELECT RAISE(ABORT,'fixture'); END;"
               )

      # Metadata-only revisions must not touch history payloads.
      next = Ledger.bump(data)
      assert {:ok, ^db} = SQLite.save(db, data["revision"], data, next)
      assert {:error, :store_write_failed} = SQLite.save(db, data["revision"], data, next)
      assert {:ok, ^next} = SQLite.load(db)
      # Changing a settled interpretation must touch its row, and roll back
      # the entire ledger transaction when that write fails.
      {id, _} = Enum.at(next["world_knowledge"], 0)

      changed =
        next |> put_in(["world_knowledge", id, "settled_at_ms"], @now + 100) |> Ledger.bump()

      assert {:error, :store_write_failed} = SQLite.save(db, next["revision"], next, changed)
      assert {:ok, ^next} = SQLite.load(db)
      assert :ok = SQL.execute(db, "DROP TRIGGER fail_insert; DROP TRIGGER fail_update;")
      assert {:ok, ^db} = SQLite.save(db, next["revision"], next, changed)
      forgotten = changed |> Knowledge.forget("work") |> Ledger.bump()

      assert :ok =
               SQL.execute(
                 db,
                 "CREATE TRIGGER fail_delete BEFORE DELETE ON jarvis_history_rows WHEN OLD.kind='work' BEGIN SELECT RAISE(ABORT,'fixture'); END"
               )

      assert {:error, :store_write_failed} =
               SQLite.save(db, changed["revision"], changed, forgotten)

      assert {:ok, ^changed} = SQLite.load(db)
      assert :ok = SQL.execute(db, "DROP TRIGGER fail_delete")
      assert {:ok, ^db} = SQLite.save(db, changed["revision"], changed, forgotten)

      assert {:row, [0]} =
               one(db, "SELECT COUNT(*) FROM jarvis_history_rows WHERE project_id='work'")

      assert {:row, [6]} =
               one(db, "SELECT COUNT(*) FROM jarvis_history_rows WHERE project_id='other'")

      assert {:ok, ^forgotten} = SQLite.load(db)
    after
      SQLite.close(db)
    end
  end

  test "retains original work and accepted interpretations beyond the previous limits", %{
    path: path
  } do
    data = fixture(300) |> Ledger.bump()
    assert Ledger.valid?(data)
    assert length(data["work_samples"]) == 300
    assert map_size(data["world_knowledge"]) == 300
    oldest = List.last(data["work_samples"])
    assert {:ok, db} = SQLite.open(path)
    assert {:ok, ^db} = SQLite.save(db, 0, data)
    assert :ok = SQLite.close(db)
    assert {:ok, db} = SQLite.open(path)

    try do
      assert {:ok, ^data} = SQLite.load(db)

      assert Enum.any?(Knowledge.records(data, oldest["project_id"], 300), fn row ->
               row["status"] == "accepted" and row["context"]["anchor_id"] == oldest["id"]
             end)

      assert {:row, [600]} = one(db, "SELECT COUNT(*) FROM jarvis_history_rows")
      assert {:row, ["ok"]} = one(db, "PRAGMA quick_check")
    after
      SQLite.close(db)
    end
  end

  test "a missing persisted row is corruption, not an empty history", %{path: path} do
    data = fixture(3) |> Ledger.bump()
    assert {:ok, db} = SQLite.open(path)

    try do
      assert {:ok, ^db} = SQLite.save(db, 0, data)
      id = hd(data["work_samples"])["id"]
      assert :done = one(db, "DELETE FROM jarvis_history_rows WHERE kind='work' AND id=?", [id])
      assert {:error, :invalid_store} = SQLite.load(db)
    after
      SQLite.close(db)
    end
  end
end
