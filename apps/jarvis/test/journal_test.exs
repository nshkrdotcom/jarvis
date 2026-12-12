defmodule Jarvis.JournalTest do
  use ExUnit.Case, async: true
  alias Exqlite.Sqlite3, as: SQL
  alias Jarvis.{Contracts.EvidenceIdentity, Journal}
  alias Jarvis.Contracts.EvidenceIdentity.Gap
  alias Jarvis.Contracts.RetainedReceipt

  defp edit(rev, pos, text) do
    %EvidenceIdentity{
      kind: "editor.change",
      schema: 1,
      upstream_key: "buf",
      upstream_rev: rev,
      resource: "file",
      representation: "editor.text",
      origins: [["doc", pos, pos, nil, pos, pos + 1]],
      occurred_us: pos,
      time_basis: "source_utc",
      uncertainty_us: nil,
      fields: %{},
      parts: [
        %{key: "text", media: "text/plain", fidelity: "source_text", bytes: text, extent: nil}
      ]
    }
  end

  defp admit(p, gen, seq, previous, following, items, recorded) do
    Journal.admit(
      p,
      gen,
      seq,
      previous,
      following,
      items,
      recorded,
      System.monotonic_time(:millisecond) + 5_000
    )
  end

  # Exercise the supported guarded restriction boundary, with a deterministic
  # fixture standing in for the already-published independent host guard.
  defp restrict_and_rearm(p, generation, original) do
    assert {:ok, :ok} = Journal.disarm(p, %{p.stream => generation})
    assert {:ok, plan} = Journal.Restriction.preview(p, elem(p.stream, 0), original)
    token = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

    pending = %{
      "scope" => plan.scope,
      "original" => original,
      "digest" => plan.digest,
      "operation" => Base.encode16(:crypto.strong_rand_bytes(16), case: :lower),
      "next_token" => token
    }

    assert {:ok, %{originals: 1}} = Journal.Restriction.commit(p, pending, 100)
    assert Journal.Restriction.committed?(%{p | guard: token}, pending)
    assert {:ok, next} = Journal.boot(%{p | guard: token})
    assert {:ok, :ok} = Journal.mode(next, "ready")
    assert {:ok, %{generation: writer}} = Journal.handoff(next)
    {next, writer}
  end

  defp parameters do
    %{
      profile: "p",
      store: "s",
      digest: :crypto.strong_rand_bytes(32),
      revision: 1,
      guard: "g",
      db: nil,
      stream: {"A", "editor", "main"},
      locator: "file",
      secret: :crypto.strong_rand_bytes(32),
      adapter: "editor",
      representation: "editor.text",
      rules:
        JSON.encode!(
          for purpose <- ~w(capture retain owner_display index extract) do
            %{"purpose" => purpose, "locator" => "file", "representation" => "editor.text"}
          end
        ),
      scope_epoch: 1,
      expiry_clock: fn _ -> {:ok, 0} end,
      policy_rev: 1
    }
  end

  @tag :tmp_dir
  test "concurrent migrations and nested Repo selections isolate profiles", %{tmp_dir: dir} do
    alias Jarvis.Journal.{Database, Repo}

    on_exit(fn -> File.rm_rf!(dir) end)
    profiles = for id <- ~w(first second), do: {Path.join(dir, id), %{parameters() | profile: id}}

    profiles
    |> Task.async_stream(fn {path, p} -> Database.create(path, p) end, timeout: 10_000)
    |> Enum.each(&assert({:ok, :ok} == &1))

    [{left, a}, {right, b}] = profiles
    assert {:ok, db1} = Database.open(left)
    assert {:ok, db2} = Database.open(right)

    try do
      Repo.on(db1, fn ->
        assert {:ok, %{rows: [["first"]]}} = Repo.query("SELECT profile_id FROM profile")
        assert {:ok, %{digest: digest}} = Journal.selection(%{b | db: db2})
        assert digest == b.digest
        assert {:error, :recovery_required} = Journal.selection(%{a | db: db2})
        assert Repo.get_dynamic_repo() == db1
      end)

      assert Repo.get_dynamic_repo() == Repo
    after
      Database.close(db1)
      Database.close(db2)
      :ok = Database.seal(left)
      :ok = Database.seal(right)
    end
  end

  @tag :tmp_dir
  test "lost ACK, handoff, identity conflict, restart, purge and reappearance", %{tmp_dir: dir} do
    on_exit(fn -> File.rm_rf!(dir) end)
    file = Path.join(dir, "journal.db")

    p = parameters()
    assert :ok = Jarvis.Journal.Database.create(file, p)
    assert {:ok, db} = Jarvis.Journal.Database.open(file)
    p = %{p | db: db}
    assert {:error, :recovery_required} = Journal.boot(%{p | guard: "stale"})
    assert {:ok, a} = Journal.boot(p)
    assert {:error, :stale_authority} = Journal.handoff(a)
    assert {:ok, :ok} = Journal.mode(a, "ready")
    assert {:ok, %{generation: gen}} = Journal.handoff(a)
    # No Oban instance exists for this fixture. Evidence must commit and the
    # durable wanted frontier must advance before the best-effort wake.
    a = Map.put(a, :oban, {Jarvis.WorkQueue, self(), "fixture"})
    one = edit("r1", 1, "timeout=3")

    assert {:ok, %{dispositions: [%{artifact: id, status: :accepted}]}} =
             admit(a, gen, 1, nil, "a", [one], 10)

    assert_receive {:journal_wake, "fixture", _}

    assert {:ok, [[1, 0]]} =
             Jarvis.Journal.SQL.snapshot(a.db, fn ->
               Jarvis.Journal.SQL.query(a.db, "extract_cursor", ["A"])
             end)

    assert {:ok, %{generation: next, next_seq: 2, checkpoint: "a"}} = Journal.handoff(a)
    assert {:error, :stale_writer} = admit(a, gen, 1, nil, "a", [one], 11)
    assert {:ok, %{dispositions: [%{artifact: ^id}]}} = admit(a, next, 1, nil, "a", [one], 11)

    assert {:error, :identity_conflict} =
             admit(a, next, 2, "a", "b", [edit("r1", 1, "timeout=5")], 12)

    assert {:ok, %{dispositions: [%{artifact: ^id, status: :duplicate}]}} =
             admit(a, next, 2, "a", "b", [one], 13)

    two = edit("r2", 2, "timeout=5")
    three = edit("r3", 3, "timeout=3")

    assert {:error, :identity_conflict} =
             admit(a, next, 3, "b", "d", [two, edit("r1", 1, "conflicting")], 14)

    assert {:ok, [%{id: ^id}]} = Journal.history(a)

    assert {:error, :expired} =
             Journal.admit(
               a,
               next,
               3,
               "b",
               "d",
               [two, three],
               15,
               System.monotonic_time(:millisecond) - 1
             )

    assert {:ok,
            %{
              first_seq: 3,
              end_seq: 4,
              next_seq: 5,
              dispositions: [
                %{seq: 3, artifact: second},
                %{seq: 4, artifact: third}
              ]
            }} =
             admit(a, next, 3, "b", "d", [two, three], 15)

    assert second != third
    assert {:error, :replay_conflict} = admit(a, next, 3, "b", "c", [two], 16)
    assert {:error, :replay_conflict} = admit(a, next, 4, "c", "d", [three], 16)
    assert {:error, :replay_conflict} = admit(a, next, 3, "b", "d", [three, two], 16)
    :ok = Jarvis.Journal.Database.close(db)
    {:ok, reopened} = Jarvis.Journal.Database.open(file)
    assert {:ok, b} = Journal.boot(%{p | db: reopened})
    assert {:error, :stale_authority} = Journal.history(b)
    assert {:ok, :ok} = Journal.mode(b, "ready")
    assert {:ok, %{generation: latest}} = Journal.handoff(b)
    assert {:ok, rows} = Journal.history(b)
    assert Enum.map(rows, & &1.text) == ~w(timeout=3 timeout=5 timeout=3)
    assert length(Enum.uniq_by(rows, & &1.id)) == 3
    {b, latest} = restrict_and_rearm(b, latest, id)

    assert {:ok, %{status: :retired, dispositions: [], next_seq: 5} = retired} =
             admit(b, latest, 1, nil, "a", [one], 19)

    page = %{first: 1, last: 1, following: "a", items: [one]}
    cursor = %{next_seq: 1, checkpoint: nil}
    assert {:ok, %{next_seq: 5, checkpoint: "d"}} = RetainedReceipt.advance(retired, page, cursor)

    assert {:error, :receipt_conflict} =
             RetainedReceipt.advance(%{retired | retirement: nil}, page, cursor)

    assert {:ok, %{dispositions: [%{status: :retired, artifact: nil}]}} =
             admit(b, latest, 5, "d", "e", [edit("r4", 1, "other")], 20)

    assert {:ok, [_, _]} = Journal.history(b)

    assert {:ok, %{next_seq: 6, dispositions: [%{artifact: ^second}, %{artifact: ^third}]}} =
             admit(b, latest, 3, "b", "d", [two, three], 21)

    {b, latest} = restrict_and_rearm(b, latest, second)
    assert {:error, :replay_conflict} = admit(b, latest, 3, "b", "c", [two], 22)

    assert {:ok, %{status: :retired, dispositions: [], next_seq: 6, end_seq: 4}} =
             admit(b, latest, 3, "b", "d", [two, three], 22)

    assert {:ok, [%{id: ^third}]} = Journal.history(b)
    gap = %Gap{reason: "overflow", count: 6, start_us: nil, end_us: 50}
    unknown = %Gap{reason: "source_restart", count: nil, start_us: 50, end_us: nil}

    assert {:ok,
            %{
              first_seq: 6,
              end_seq: 12,
              next_seq: 13,
              dispositions: [
                %{seq: 6, end_seq: 11, status: :gap},
                %{seq: 12, end_seq: 12, status: :gap}
              ]
            } = gap_receipt} = admit(b, latest, 6, "e", "f", [gap, unknown], 51)

    page = %{first: 6, last: 12, following: "f", items: [gap, unknown]}
    cursor = %{next_seq: 6, checkpoint: "e", generation: latest}

    assert {:ok, %{next_seq: 13, checkpoint: "f", generation: ^latest}} =
             RetainedReceipt.advance(gap_receipt, page, cursor)

    assert {:error, :receipt_conflict} =
             RetainedReceipt.advance(%{gap_receipt | frontier_checkpoint: "e"}, page, cursor)

    assert {:error, :receipt_conflict} =
             RetainedReceipt.advance(gap_receipt, %{page | items: [unknown, gap]}, cursor)

    assert {:error, :receipt_conflict} =
             RetainedReceipt.advance(gap_receipt, page, %{cursor | next_seq: 14})

    assert {:ok, ^gap_receipt} = admit(b, latest, 6, "e", "f", [gap, unknown], 52)
    assert {:error, :replay_conflict} = admit(b, latest, 6, "e", "f", [%{gap | count: 7}], 53)

    assert {:error, :invalid_gap} =
             admit(b, latest, 13, "f", "g", [%{gap | reason: "arbitrary"}], 54)

    # Mode and generation must both commit, or neither does.
    assert {:error, :write_conflict} = Journal.disarm(b, %{b.stream => latest - 1})
    assert {:ok, _} = Journal.history(b)
    {:ok, blocker} = SQL.open(file)
    :ok = SQL.execute(blocker, "BEGIN IMMEDIATE")
    assert {:error, :busy} = Journal.disarm(b, %{b.stream => latest})
    :ok = SQL.execute(blocker, "ROLLBACK")
    :ok = SQL.close(blocker)
    assert {:ok, :ok} = Journal.disarm(b, %{b.stream => latest})
    assert {:error, :stale_authority} = Journal.history(b)
    assert {:ok, :ok} = Journal.mode(b, "ready")
    assert {:ok, %{generation: gen_after_stop, next_seq: 13}} = Journal.handoff(b)
    assert gen_after_stop == latest + 2
    :ok = Jarvis.Journal.Database.close(reopened)
    assert :ok = Jarvis.Journal.Database.seal(file)
  end
end
