defmodule Jarvis.HistoryRowStoreTest do
  use ExUnit.Case, async: true
  alias Exqlite.Sqlite3, as: SQL
  alias Jarvis.Store.SQLite
  alias Jarvis.Core.Ledger
  alias Jarvis.Core.WorldModel.{Evidence, History, Interpretation, Knowledge}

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

  test "settled complete groups move to cold rows, recall and forget atomically", %{path: path} do
    initial = fixture(100) |> Ledger.bump()
    assert {:ok, db} = SQLite.open(path)

    try do
      assert {:ok, ^db} = SQLite.save(db, 0, initial)
      {hot, moved} = Jarvis.Core.WorldModel.Archive.plan(initial, [], 80, 50)
      assert length(moved) > 0
      next = Ledger.bump(hot)
      assert Ledger.valid?(next)
      assert {:ok, ^db} = SQLite.save(db, initial["revision"], initial, next, {moved, []})
      assert {:ok, ^next} = SQLite.load(db)
      {"work", original, false} = Enum.find(moved, &(elem(&1, 0) == "work"))
      project = original["project_id"]
      commit = original["data"]["commit"]

      assert {:ok, ^original} =
               SQLite.cold_record(db, next["revision"], project, "work", original["id"])

      # Archive movement must not change the public range projection or its
      # matched count. Exercise both tiers in the same read transaction.
      from = @now
      until_ms = @now + 101

      for limit <- [1, 10, 32] do
        assert {:ok, selection} =
                 SQLite.work_range(db, next["revision"], project, from, until_ms, limit)

        assert {:ok, expected} = History.project(initial, project, from, until_ms, limit)
        assert {:ok, ^expected} = History.project(next, project, from, until_ms, limit, selection)
      end

      # A cold-only interval still returns the original, without promoting it.
      observed = original["observed_at_ms"]

      assert {:ok, {[^original], 1}} =
               SQLite.work_range(db, next["revision"], project, observed, observed + 1, 32)

      stale = initial["revision"]

      assert {:error, :store_unavailable} =
               SQLite.work_range(db, stale, project, from, until_ms, 32)

      assert {:error, :revision_conflict} =
               SQLite.cold_record(db, stale, project, "work", original["id"])

      assert {:error, :revision_conflict} = SQLite.cold_commit(db, stale, project, commit)
      assert {:error, :revision_conflict} = SQLite.cold_bases(db, stale, project)

      assert {:error, :revision_conflict} =
               SQLite.cold_search(db, stale, project, "work", "", nil, 10)

      assert {:error, :revision_conflict} = SQLite.resource_threads(db, stale, project, nil)
      assert {:ok, group} = SQLite.cold_commit(db, next["revision"], project, commit)
      assert {"work", original} in group
      assert Enum.any?(group, &(elem(&1, 0) == "interpretation"))
      restored = Jarvis.Core.WorldModel.Archive.restore(next, group) |> Ledger.bump()
      assert Ledger.valid?(restored)
      assert {:ok, ^db} = SQLite.save(db, next["revision"], next, restored, {[], group})
      assert {:ok, ^restored} = SQLite.load(db)

      assert {:error, :not_retained} =
               SQLite.cold_record(db, restored["revision"], project, "work", original["id"])

      forgotten = Knowledge.forget(restored, project) |> Ledger.bump()
      assert {:ok, ^db} = SQLite.save(db, restored["revision"], restored, forgotten)

      assert {:row, [0]} =
               one(db, "SELECT COUNT(*) FROM jarvis_archive WHERE project_id=?", [project])

      assert {:ok, {[], 0}} =
               SQLite.work_range(db, forgotten["revision"], project, from, until_ms, 32)

      assert {:ok, ^forgotten} = SQLite.load(db)
    after
      SQLite.close(db)
    end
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

  defp mixed_fixture do
    data = fixture(6)
    scan = Map.put(@facts, "scanned_at_ms", @now + 6)
    data = Knowledge.record_scan(data, "work", scan, nil)
    {:ok, context} = History.summary_context(data, "work", @now, @now + 100)
    assert Enum.any?(context["evidence"], &(&1["kind"] == "project_scan"))
    assert Enum.any?(context["evidence"], &(&1["kind"] == "work_sample"))
    route = %{id: "mock", client: %{model: "fixture"}}
    assert {:ok, running} = Knowledge.start(data, context, route, @now + 100)

    assert {:ok, result} =
             Interpretation.reconcile(context, %{
               "summary" => %{
                 "text" => "Observed work and scan history.",
                 "evidence_refs" => "e1,e2"
               },
               "hypotheses" => [],
               "questions" => []
             })

    {Knowledge.settle(running, context["id"], "accepted", result, @now + 101), context}
  end

  # Populate the exact previous D025 physical envelope and inline row payloads.
  defp row_v1(db, data) do
    header = %{
      "format" => "jarvis_history_rows_v1",
      "ledger" => Map.drop(data, ~w(work_samples world_knowledge)),
      "work_order" => Enum.map(data["work_samples"], & &1["id"]),
      "interpretation_ids" => Enum.sort(Map.keys(data["world_knowledge"]))
    }

    for {kind, rows} <- [
          {"work", data["work_samples"]},
          {"interpretation", Map.values(data["world_knowledge"])}
        ],
        row <- rows do
      assert :done =
               one(
                 db,
                 "INSERT INTO jarvis_history_rows(kind,id,project_id,payload) VALUES (?,?,?,?)",
                 [kind, row["id"], row["project_id"], JSON.encode!(row)]
               )
    end

    assert :done =
             one(db, "UPDATE jarvis_ledger SET revision=?,payload=?", [
               data["revision"],
               JSON.encode!(header)
             ])
  end

  defp physical_interpretation(db, id) do
    assert {:row, [payload]} =
             one(
               db,
               "SELECT payload FROM jarvis_history_rows WHERE kind='interpretation' AND id=?",
               [id]
             )

    JSON.decode!(payload)
  end

  test "D025 rows migrate losslessly to exact references with mixed contexts and rollback", %{
    path: path
  } do
    {data, context} = mixed_fixture()
    initial = Ledger.bump(data)
    assert Ledger.valid?(initial)
    assert {:ok, db} = SQLite.open(path)

    try do
      row_v1(db, initial)
      assert {:ok, ^initial} = SQLite.load(db)
      inline = initial["world_knowledge"][context["id"]]
      assert physical_interpretation(db, context["id"]) == inline

      assert :ok =
               SQL.execute(
                 db,
                 "CREATE TRIGGER fail_header BEFORE UPDATE ON jarvis_ledger BEGIN SELECT RAISE(ABORT,'fixture'); END"
               )

      next = Ledger.bump(initial)
      assert {:error, :store_write_failed} = SQLite.save(db, initial["revision"], initial, next)
      assert physical_interpretation(db, context["id"]) == inline
      assert {:ok, ^initial} = SQLite.load(db)

      assert :ok =
               SQL.execute(
                 db,
                 "DROP TRIGGER fail_header; CREATE TRIGGER protect_work BEFORE UPDATE ON jarvis_history_rows WHEN OLD.kind='work' BEGIN SELECT RAISE(ABORT,'fixture'); END; CREATE TRIGGER protect_work_insert BEFORE INSERT ON jarvis_history_rows WHEN NEW.kind='work' BEGIN SELECT RAISE(ABORT,'fixture'); END"
               )

      assert {:ok, ^db} = SQLite.save(db, initial["revision"], initial, next)
      assert {:row, [payload]} = one(db, "SELECT payload FROM jarvis_ledger")
      assert %{"format" => "jarvis_history_archive_v3"} = JSON.decode!(payload)

      expected =
        Enum.map(context["evidence"], fn row ->
          if row["kind"] == "work_sample", do: %{"work_ref" => row["id"]}, else: row
        end)

      assert physical_interpretation(db, context["id"])["context"]["evidence"] == expected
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

  test "surviving frozen evidence is inlined before its separate work row disappears", %{
    path: path
  } do
    initial = fixture(4) |> Ledger.bump()
    work = hd(initial["work_samples"])

    row =
      Enum.find(
        Map.values(initial["world_knowledge"]),
        &(&1["context"]["anchor_id"] == work["id"])
      )

    assert {:ok, db} = SQLite.open(path)

    try do
      assert {:ok, ^db} = SQLite.save(db, 0, initial)

      assert physical_interpretation(db, row["id"])["context"]["evidence"] == [
               %{"work_ref" => work["id"]}
             ]

      # The storage layer must not lose a frozen copy if a valid logical
      # ledger retains the interpretation but no longer contains its work row.
      next = initial |> update_in(["work_samples"], &List.delete(&1, work)) |> Ledger.bump()
      assert Ledger.valid?(next)
      assert {:ok, ^db} = SQLite.save(db, initial["revision"], initial, next)
      assert physical_interpretation(db, row["id"]) == row
      assert {:ok, ^next} = SQLite.load(db)
    after
      SQLite.close(db)
    end
  end

  test "missing, cross-project and substituted references fail closed", %{path: path} do
    initial = fixture(6) |> Ledger.bump()
    work = hd(initial["work_samples"])

    row =
      Enum.find(
        Map.values(initial["world_knowledge"]),
        &(&1["context"]["anchor_id"] == work["id"])
      )

    cross = Enum.find(initial["work_samples"], &(&1["project_id"] != work["project_id"]))

    other =
      Enum.find(
        initial["work_samples"],
        &(&1["project_id"] == work["project_id"] and &1["id"] != work["id"])
      )

    assert {:ok, db} = SQLite.open(path)

    try do
      assert {:ok, ^db} = SQLite.save(db, 0, initial)
      physical = physical_interpretation(db, row["id"])

      for bad <- ["absent", cross["id"], other["id"]] do
        corrupt = put_in(physical, ["context", "evidence"], [%{"work_ref" => bad}])

        assert :done =
                 one(
                   db,
                   "UPDATE jarvis_history_rows SET payload=? WHERE kind='interpretation' AND id=?",
                   [JSON.encode!(corrupt), row["id"]]
                 )

        assert {:error, :invalid_store} = SQLite.load(db)
      end

      assert :done =
               one(
                 db,
                 "UPDATE jarvis_history_rows SET payload=? WHERE kind='interpretation' AND id=?",
                 [JSON.encode!(physical), row["id"]]
               )

      assert {:ok, ^initial} = SQLite.load(db)
    after
      SQLite.close(db)
    end
  end

  test "indexed recall matches pure history across mixed records, ties and restart", %{path: path} do
    {data, _} = mixed_fixture()

    work =
      Enum.find(
        data["work_samples"],
        &(&1["project_id"] == "work" and &1["observed_at_ms"] < @now + 6)
      )

    tied = Evidence.new("work_sample", "work", work["record_id"], @now + 6, work["data"])
    initial = data |> update_in(["work_samples"], &[tied | &1]) |> Ledger.bump()
    assert Ledger.valid?(initial)
    assert {:ok, db} = SQLite.open(path)

    try do
      assert {:ok, ^db} = SQLite.save(db, 0, initial)

      for limit <- [1, 2, 32] do
        assert {:ok, {selected, 4} = selection} =
                 SQLite.work_range(db, initial["revision"], "work", @now, @now + 7, limit)

        assert length(selected) == min(limit, 4)
        assert {:ok, expected} = History.project(initial, "work", @now, @now + 7, limit)

        assert {:ok, ^expected} =
                 History.project(initial, "work", @now, @now + 7, limit, selection)
      end

      assert {:ok, {[], 0}} =
               SQLite.work_range(db, initial["revision"], "work", @now + 7, @now + 8, 32)

      assert {:error, :store_unavailable} = SQLite.work_range(db, 0, "work", @now, @now + 7, 32)
    after
      SQLite.close(db)
    end

    assert {:ok, server} = Jarvis.start_link(projects: ["work", "other"], store: {SQLite, path})

    try do
      assert {:ok, expected} = History.project(initial, "work", @now, @now + 7, 2)
      assert {:ok, ^expected} = Jarvis.history(server, "work", @now, @now + 7, limit: 2)
      assert {:error, :unknown_project} = Jarvis.history(server, "unknown", @now, @now + 7)
    after
      GenServer.stop(server)
    end
  end

  test "history summary selection count respects the enlarged work capacity" do
    data = fixture(2)
    work = Enum.find(data["work_samples"], &(&1["project_id"] == "work"))

    rows =
      Enum.map(1..800, fn n ->
        text = "Resource: path_#{n}.ex\n+def value, do: #{n}\n"
        digest = Base.encode16(:crypto.hash(:sha256, text), case: :lower)

        sample =
          work["data"]
          |> Map.put("text", text)
          |> Map.put("revision", digest)
          |> Map.put("content_sha256", digest)

        Evidence.new("work_sample", "work", work["record_id"], @now + n, sample)
      end)

    # Keep the fixture's existing valid records, using a separate large set
    # for selection. The six-record input budget is not a history count cap.
    ledger = Map.put(data, "work_samples", rows)
    assert {:ok, context} = History.summary_context(ledger, "work", @now, @now + 801)
    assert context["window"]["eligible_at_selection"] == 800
    assert length(context["evidence"]) == 6
    assert History.valid_summary_context?(context)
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

      assert {:ok, %{"format" => "jarvis_history_archive_v3", "ledger" => meta} = envelope} =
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
      assert :done = one(db, "DELETE FROM jarvis_ledger WHERE id=1")

      assert {:error, :store_unavailable} =
               SQLite.work_range(db, data["revision"], "work", @now, @now + 4, 32)
    after
      SQLite.close(db)
    end
  end
end
