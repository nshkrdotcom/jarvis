defmodule Jarvis.JournalTest do
  use ExUnit.Case, async: true
  alias Exqlite.Sqlite3, as: SQL
  alias Jarvis.{Contracts.EvidenceIdentity, Journal}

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

  @tag :tmp_dir
  test "lost ACK, handoff, identity conflict, restart, purge and reappearance", %{tmp_dir: dir} do
    file = Path.join(dir, "journal.db")
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, db} = SQL.open(file)

    p = %{
      profile: "p",
      store: "s",
      digest: :crypto.strong_rand_bytes(32),
      revision: 1,
      guard: "g",
      db: db,
      stream: {"A", "editor", "main"},
      locator: "file",
      secret: :crypto.strong_rand_bytes(32),
      rules: "[]",
      scope_epoch: 1,
      policy_rev: 1
    }

    assert :ok = Journal.configure(db)
    assert {:ok, :created} = Journal.create(db, p)
    assert {:error, :recovery_required} = Journal.boot(%{p | guard: "stale"})
    assert {:ok, a} = Journal.boot(p)
    assert {:error, :stale_authority} = Journal.handoff(a)
    assert {:ok, :ok} = Journal.mode(a, "ready")
    assert {:ok, %{generation: gen}} = Journal.handoff(a)
    one = edit("r1", 1, "timeout=3")
    assert {:ok, %{artifact: id, status: :accepted}} = Journal.admit(a, gen, 1, nil, "a", one, 10)
    assert {:ok, %{generation: next, next_seq: 2, checkpoint: "a"}} = Journal.handoff(a)
    assert {:error, :stale_writer} = Journal.admit(a, gen, 1, nil, "a", one, 11)
    assert {:ok, %{artifact: ^id}} = Journal.admit(a, next, 1, nil, "a", one, 11)

    assert {:error, :identity_conflict} =
             Journal.admit(a, next, 2, "a", "b", edit("r1", 1, "timeout=5"), 12)

    assert {:ok, %{artifact: ^id, status: :duplicate}} =
             Journal.admit(a, next, 2, "a", "b", one, 13)

    assert {:ok, _} = Journal.admit(a, next, 3, "b", "c", edit("r2", 2, "timeout=5"), 14)
    assert {:ok, _} = Journal.admit(a, next, 4, "c", "d", edit("r3", 3, "timeout=3"), 15)
    :ok = SQL.close(db)
    {:ok, reopened} = SQL.open(file)
    :ok = Journal.configure(reopened)
    assert {:ok, b} = Journal.boot(%{p | db: reopened})
    assert {:error, :stale_authority} = Journal.history(b)
    assert {:ok, :ok} = Journal.mode(b, "ready")
    assert {:ok, %{generation: latest}} = Journal.handoff(b)
    assert {:ok, rows} = Journal.history(b)
    assert Enum.map(rows, & &1.text) == ~w(timeout=3 timeout=5 timeout=3)
    assert length(Enum.uniq_by(rows, & &1.id)) == 3
    assert {:ok, 1} = Journal.forget_position(b, "doc", 1)

    assert {:ok, %{status: :retired, artifact: nil, next_seq: 5}} =
             Journal.admit(b, latest, 1, nil, "a", one, 19)

    assert {:ok, %{status: :retired}} =
             Journal.admit(b, latest, 5, "d", "e", edit("r4", 1, "other"), 20)

    assert {:ok, [_, _]} = Journal.history(b)
    :ok = SQL.close(reopened)
  end
end
