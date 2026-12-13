"""Exercise the packaged SQLite statements without the BEAM or a private profile."""
from contextlib import closing, contextmanager
from pathlib import Path
import sqlite3
import hashlib
import re
import tempfile

ROOT = Path(__file__).resolve().parents[1] / "core/jarvis_runtime/lib/jarvis/journal"
SCHEMA = ROOT.parents[4] / "apps/jarvis/priv/repo/migrations/journal.sql"
SQL = dict(section.split("\n", 1) for section in
           (ROOT / "queries.sql").read_text().split("-- ") if section)
STREAM = ("A", "S", "editor")
FENCE = STREAM + ("editor", "file", "[]", 1, 1, "store", 2)
KEY = b"k" * 32
REV = b"r" * 32
DIGEST = bytes(range(32))
SEEN = set()


def run(db, name, *args):
    result = db.execute(SQL[name], args).fetchall()
    SEEN.add(name)
    return result


@contextmanager
def writer(db):
    db.execute("BEGIN IMMEDIATE")
    try:
        yield
        db.commit()
    except BaseException:
        db.rollback()
        raise


def connect(path):
    db = sqlite3.connect(path, isolation_level=None, timeout=0.05)
    db.executescript("PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;")
    return db


def check(path):
    a = connect(path)
    a.executescript(SCHEMA.read_text())
    with writer(a):
        run(a, "profile", "p", "store", "g", DIGEST)
        run(a, "scope", "A")
        run(a, "binding", "A", "S", "editor", "file", "[]")
        run(a, "stream", *STREAM)
        assert not run(a, "boot", "p", "store", "wrong", 1, DIGEST)
        assert run(a, "boot", "p", "store", "g", 1, DIGEST) == [(2,)]
        assert not run(a, "fence", *FENCE)
        run(a, "mode", "ready", 2)
        run(a, "handoff", *STREAM, 0, 2, "store")
    b = connect(path)
    with writer(a):
        try:
            b.execute("BEGIN IMMEDIATE")
        except sqlite3.OperationalError as exc:
            assert "locked" in str(exc)
        else:
            raise AssertionError("concurrent writer")
        assert run(a, "fence", *FENCE) == [(1, 1, None, 0)]
        assert not run(a, "blocked", "A", "S", KEY, REV, "A", "S", "d", 41, 41, None, 11, 10)
        run(a, "artifact", "A", "x", "editor.change", 1, "editor.text", 10, 11, "S", KEY, REV, DIGEST)
        run(a, "origin", "A", "x", "S", "d", 41, 41, None, 10, 11)
        run(a, "part", "A", "x", "text", "text/plain", "source_text", hashlib.sha256(b"abc").digest(), b"abc", None)
        run(a, "resource", "A", "file", "x")
        run(a, "index_text", "A", "x", "abc")
        run(a, "want_extract", "A", "x")
        assert a.execute("SELECT wanted,scanned FROM stage_cursor").fetchone() == (1, 0)
        assert run(a, "search", '"abc"', "A", "file", "S")[0][0] == "x"
        assert not run(a, "search", '"abc"', "B", "file", "S")
        assert not run(a, "search", '"abc"', "A", "other", "S")
        run(a, "receipt", *STREAM, 1, 1, DIGEST, "x", "accepted")
        run(a, "ack", *STREAM, 1, 1, DIGEST)
        run(a, "advance", 2, b"one", *STREAM, 1, 1, None)
        assert a.execute("SELECT changes()").fetchone() == (1,)
    a.close()
    with writer(b):
        run(b, "handoff", *STREAM, 1, 2, "store")
        assert run(b, "fence", *FENCE) == [(2, 2, b"one", 0)]
        assert run(b, "replay", *STREAM, 1) == [(1, DIGEST)]
        assert run(b, "replay_positions", *STREAM, 1, 1) == [(1, 1, "accepted", "x", None, None)]
        assert run(b, "existing", "A", "S", KEY, REV) == [("x", DIGEST)]
        assert run(b, "history", "A", "file", "S") == [("x", 10, 11, b"abc", hashlib.sha256(b"abc").digest())]
    a = connect(path)
    for gen, bookmark in [(1, b"one"), (2, b"wrong")]:
        try:
            with writer(a):
                run(a, "receipt", *STREAM, 2, 2, DIGEST, "x", "accepted")
                run(a, "duplicate", *STREAM, 2)
                run(a, "ack", *STREAM, 2, 2, DIGEST)
                run(a, "advance", 3, b"two", *STREAM, gen, 2, bookmark)
                assert a.execute("SELECT changes()").fetchone() == (0,)
                raise ValueError("abort")
        except ValueError:
            pass
        assert not run(b, "replay", *STREAM, 2)
    with writer(b):
        run(b, "receipt", *STREAM, 2, 2, DIGEST, "x", "accepted")
        run(b, "duplicate", *STREAM, 2)
        run(b, "ack", *STREAM, 2, 2, DIGEST)
        run(b, "advance", 3, b"two", *STREAM, 2, 2, b"one")
        assert run(b, "replay_positions", *STREAM, 2, 2)[0][-2] == 2
        run(b, "restriction_block", "A", "S", "deny", "d", 41, 41, None)
        assert run(b, "restriction_victims", "A", "S", None, "d", 41, 41, None) == [("x",)]
        for name in "mark clear_ack clear_duplicate retire unindex purge".split():
            run(b, name, "A", "x")
        assert run(b, "blocked", "A", "S", KEY, REV, "A", "S", "d", 41, 41, None, 11, 10)
        assert run(b, "blocked", "A", "S", KEY, DIGEST, "A", "S", "d", 41, 41, None, 11, 10)
    for seq in [1, 2]:
        assert run(a, "replay", *STREAM, seq) == [(seq, None)]
        assert run(a, "replay_positions", *STREAM, seq, seq) == [(seq, seq, "retired", None, None, None)]
    assert not run(a, "history", "A", "file", "S")
    assert not a.execute("SELECT 1 FROM search_fts").fetchall()
    # Exact ACK bounds and ordered dispositions for a two-item transaction.
    with writer(b):
        run(b, "artifact", "A", "y", "editor.change", 1, "editor.text", 20, 21, "S", REV, KEY, DIGEST)
        run(b, "origin", "A", "y", "S", "d", 42, 42, None, 20, 21)
        run(b, "resource", "A", "file", "y")
        run(b, "want_extract", "A", "y")
        run(b, "receipt", *STREAM, 3, 3, DIGEST, "y", "accepted")
        run(b, "receipt", *STREAM, 4, 4, DIGEST, "y", "accepted")
        run(b, "duplicate", *STREAM, 4)
        run(b, "ack", *STREAM, 3, 4, DIGEST)
        run(b, "advance", 5, b"four", *STREAM, 2, 3, b"two")
        assert b.execute("SELECT changes()").fetchone() == (1,)
    assert run(a, "fence", *FENCE) == [(2, 5, b"four", 0)]
    assert run(a, "replay", *STREAM, 3) == [(4, DIGEST)]
    assert not run(a, "replay", *STREAM, 4)
    assert run(a, "replay_positions", *STREAM, 3, 4) == [
        (3, 3, "accepted", "y", None, None), (4, 4, "accepted", "y", 4, None)]
    with writer(a):
        for name in "mark clear_ack clear_duplicate retire unindex purge".split():
            run(a, name, "A", "y")
    assert run(b, "replay", *STREAM, 3) == [(4, None)]
    assert run(b, "replay_positions", *STREAM, 3, 4) == [
        (3, 3, "retired", None, None, None), (4, 4, "retired", None, None, None)]
    with writer(a):
        run(a, "receipt", *STREAM, 5, 10, DIGEST, None, "gap")
        run(a, "gap", *STREAM, 5, None, 30, "overflow", '{"count":6}')
        run(a, "ack", *STREAM, 5, 10, DIGEST)
        run(a, "advance", 11, b"gap", *STREAM, 2, 5, b"four")
    assert run(b, "replay_positions", *STREAM, 5, 10) == [
        (5, 10, "gap", None, None, "overflow")]
    assert run(b, "fence", *FENCE) == [(2, 11, b"gap", 0)]
    assert b.execute("SELECT wanted,scanned FROM stage_cursor").fetchone() == (2, 0)
    assert not a.execute("PRAGMA foreign_key_check").fetchall()
    assert a.execute("PRAGMA integrity_check").fetchone() == ("ok",)
    # Disarm and generation advance are a single transaction. A stale
    # generation must roll back the preceding mode write.
    try:
        with writer(a):
            run(a, "mode", "disarmed", 2)
            run(a, "handoff", *STREAM, 1, 2, "store")
            assert a.execute("SELECT changes()").fetchone() == (0,)
            raise ValueError("stale generation")
    except ValueError:
        pass
    assert run(b, "fence", *FENCE) == [(2, 11, b"gap", 0)]
    with writer(a):
        run(a, "mode", "disarmed", 2)
        run(a, "handoff", *STREAM, 2, 2, "store")
        assert a.execute("SELECT changes()").fetchone() == (1,)
    assert not run(b, "fence", *FENCE)
    with writer(a):
        run(a, "mode", "ready", 2)
    assert run(b, "fence", *FENCE) == [(3, 11, b"gap", 0)]
    with writer(a):
        assert run(a, "selection", "p", "store", "g") == [(1, DIGEST)]
        run(a, "activate", KEY, "p", "store", "g", 1, DIGEST)
        assert a.execute("SELECT changes()").fetchone() == (0,)
        run(a, "mode", "disarmed", 2)
        run(a, "activate", KEY, "p", "store", "g", 1, DIGEST)
        assert a.execute("SELECT changes()").fetchone() == (1,)
        run(a, "command", "op", KEY, REV, "2", 12)
    run(b, "handoff", *STREAM, 2, 2, "store")
    assert b.execute("SELECT changes()").fetchone() == (0,)
    assert run(b, "selection", "p", "store", "g") == [(2, KEY)]
    assert run(b, "result", "op", KEY, REV) == [("2",)]
    assert run(b, "result", "op", DIGEST, REV) == [(None,)]
    a.close()
    b.close()



def prepare_all(db):
    for name, sql in SQL.items():
        try:
            db.execute("EXPLAIN " + sql)
        except sqlite3.ProgrammingError as exc:
            count = re.search(r"uses (\d+),", str(exc))
            if not count:
                raise AssertionError(name) from exc
            db.execute("EXPLAIN " + sql, [None] * int(count[1]))


def pipeline(path):
    db = connect(path)
    db.executescript(SCHEMA.read_text())
    prepare_all(db)
    with writer(db):
        run(db, "profile", "p", "store", "g", DIGEST)
        run(db, "scope", "A")
        run(db, "binding", *STREAM, "file", "[]")
        run(db, "stream", *STREAM)
        run(db, "binding", "A", "S2", "desktop", "screen", "[]")
        run(db, "stream", "A", "S2", "desktop")
        assert run(db, "boot", "p", "store", "g", 1, DIGEST) == [(2,)]
        run(db, "mode", "ready", 2)
        run(db, "handoff", *STREAM, 0, 2, "store")
        run(db, "handoff", "A", "S2", "desktop", 0, 2, "store")
        assert run(db, "scope_fence", "A", 1, "store", 2, 1) == [(1, 1)]
        assert not run(db, "scope_fence", "A", 2, "store", 2, 1)
        run(db, "artifact", "A", "x", "editor.change", 1, "editor.text", 10, 11, "S", KEY, REV, DIGEST)
        run(db, "origin", "A", "x", "S", "d", 41, 41, None, 10, 11)
        run(db, "part", "A", "x", "text", "text/plain", "source_text", hashlib.sha256(b"abc").digest(), b"abc", None)
        run(db, "resource", "A", "file", "x")
        run(db, "index_text", "A", "x", "abc")
        run(db, "retention_policy", "A", "text", 100, 10)
        run(db, "retention_record", "A", "x", "text", 1, 111, 3)
        assert run(db, "retention_baseline") == [("A", "text", 3)]
        assert run(db, "retention_capacity", "A", "text") == [(1, 100, 10, 3)]
        allocated, free, payload = run(db, "storage_usage")[0]
        assert allocated > free >= 0 and payload == 3
        assert run(db, "retention_due", "A", 110) == []
        assert run(db, "retention_due", "A", 111) == [("x",)]
        run(db, "want_extract", "A", "x")
        assert run(db, "extract_cursor", "A") == [(1, 0)]
        assert run(db, "extract_scan", "A", 0, 1)[0][1] == "x"
        assert run(db, "episode_candidates", "A", "file", 0, 11, 1)[0][1] == "x"
        run(db, "derived_artifact", "A", "m", "episode.manifest", "derived", 10, 12, DIGEST)
        run(db, "input_edge", "A", "m", "x")
        run(db, "episode_resource", "A", "file", "m")
        run(db, "unit_create", "A", 2, 1, 1, 1, "m", "pending", "ready")
        run(db, "measured_head", "A", "m", 1)
        run(db, "extract_advance", 1, "A", 0, 1)
        assert run(db, "pending_unit", "A", 2) == [(2, 1, "m")]
        assert run(db, "prepare_work", "A", "w", "unit-1", "store", 2, 1, 1, "m") == [("w",)]
        assert run(db, "unit_counts", "A") == [("pending", 1, 1, 0)]
        run(db, "start_attempt", "A", "offline", "w", 12)
        run(db, "active_attempt", "A", "w", "offline")
        run(db, "settle_attempt", "unavailable", 13, "A", "w", "offline")
        run(db, "settle_unit", "pending", "attempt_failed", None, "A", 2)
        run(db, "clear_attempt", "A", "w", "offline")
        assert run(db, "unit_counts", "A") == [("pending", 1, 1, 1)]
        assert run(db, "pending_unit", "A", 2) == [(2, 1, "m")]
        assert run(db, "working_head", "A")[0][:4] == ("m", None, 1, 0)
        run(db, "start_attempt", "A", "a", "w", 13)
        run(db, "active_attempt", "A", "w", "a")
        assert run(db, "settle_fence", "A", "w", "a", "store", 2, 1, 1) == [("m", 2, 1)]
        assert not run(db, "settle_fence", "A", "w", "a", "store", 3, 1, 1)
        run(db, "derived_artifact", "A", "r", "context.interpretation", "inferred", 10, 14, DIGEST)
        run(db, "input_edge", "A", "r", "m")
        run(db, "input_edge", "A", "r", "x")
        run(db, "support_edge", "A", "r", "claim", "x", "text", 0, 3)
        run(db, "settle_attempt", "accepted", 14, "A", "w", "a")
        assert db.execute("SELECT changes()").fetchone() == (0,)
        run(db, "issue_attempt", "A", "w", "a")
        run(db, "model_issue", "a", "fp", 13)
        run(db, "model_return", "a", "fp")
        run(db, "provider_returned", "A", "w", "a")
        assert run(db, "attempt_returned", "A", "w", "a") == [(1,)]
        run(db, "settle_attempt", "accepted", 14, "A", "w", "a")
        assert db.execute("SELECT changes()").fetchone() == (1,)
        run(db, "accept_work", "r", "A", "w")
        run(db, "settle_unit", "processed", "accepted", "r", "A", 2)
        assert run(db, "unit_counts", "A") == [("processed", 1, 1, 0)]
        run(db, "accept_head", "r", 1, "A", 1, 1)
        run(db, "clear_attempt", "A", "w", "a")
        assert run(db, "working_head", "A")[0][:4] == ("m", "r", 1, 1)
        run(db, "derived_artifact", "A", "t", "task.revision", "inferred", 10, 14, DIGEST)
        run(db, "input_edge", "A", "t", "r")
        assert run(db, "task_next_revision", "A", "task") == [(1,)]
        run(db, "task_revision_next", "A", "task", 1, "t")
        run(db, "task_current_create", "A", "task")
        run(db, "task_claim_event", "A", "task", "claim", "t")
        run(db, "task_claim_refresh", "A", "task", "claim")
        run(db, "task_question_create", "A", "task", "question", "t")
        assert run(db, "task_selected_revision", "A", "task") == [(1, "t")]
        run(db, "memory_select", "A", "task", 1, "t", "t", 4)
        assert run(db, "memory_unfed", "A", "fp")[0][:2] == ("task", "t")
        run(db, "memory_generation", "A", "bank", "fp", "task", 4, "A", "A")
        run(db, "memory_feed", "A", "bank", 1, "task", "t", "doc", "op")
        run(db, "memory_issue", "A", "bank", 1)
        assert run(db, "memory_feed_state", "A", "bank", 1, "t", "op", "doc") == [("building", "issued", "current")]
        assert not run(db, "memory_candidate", "A", "bank", "doc", 4)
        run(db, "memory_applied", "A", "bank", 1, "op")
        run(db, "memory_ready", "A", "bank")
        assert run(db, "memory_candidate", "A", "bank", "doc", 4) == [("t",)]
        lanes = '[["S","editor.text"]]'
        assert not run(db, "answer_candidates", '"abc"', "A", 4, lanes, 111)
        assert not run(db, "answer_candidates", '"abc"', "A", 4, lanes, None)
        assert not run(db, "answer_candidates", '"abc"', "A", 4, '[]', 110)
        assert run(db, "answer_candidates", '"abc"', "A", 4, lanes, 110)[0][1] == "x"
        run(db, "mode", "disarmed", 2)
        assert run(db, "restriction_fence", "A", "p", "store", "g") == [(2, 1)]
        assert run(db, "restriction_origins", "A", "x") == [("S", "d", 41, 41, None)]
        assert run(db, "restriction_victims", "A", "S", None, "d", 41, 41, None) == [("x",)]
        run(db, "restriction_block", "A", "S", "deny", "d", 41, 41, None)
        run(db, "restriction_begin", "forget", "A", KEY, DIGEST, "next", "{}", 15)
        assert run(db, "stopped_basis", "p", "store", 1, "g", DIGEST) == [(2, 4)]
        assert not run(db, "stopped_basis", "p", "store", 2, "g", DIGEST)
        assert run(db, "expiry_preview", 111) == [("A", "text", 1, 3)]
        assert run(db, "expiry_affected", 110) == [(0,)]
        assert run(db, "expiry_affected", 111) == [(4,)]
        closure = run(db, "closure", "A", '["x","m","x"]')
        assert [row[0] for row in closure] == ["t", "r", "m", "x"]
        for artifact, source, _ in closure:
            for name in "withdraw_generation withdraw_feed remove_selection remove_owner_target remove_work reset_head reset_interpreted remove_unit_manifest reset_unit_result remove_task_focus remove_task_edges clear_task_parent remove_task remove_task_claim".split():
                run(db, name, "A", artifact)
            if source:
                for name in "mark clear_ack clear_duplicate retire".split():
                    run(db, name, "A", artifact)
            run(db, "unindex", "A", artifact)
            run(db, "purge", "A", artifact)
        for name in "rediscover restore_measured restore_interpreted".split():
            run(db, name, "A")
        run(db, "restriction_scope", "A", 1)
        run(db, "restriction_token", "next", "p", "store", "g")
        run(db, "restriction_finish", "{}", 15, "forget")
        assert run(db, "restriction_committed", "forget", "A", "next", DIGEST) == [("{}",)]
        assert not run(db, "restriction_fence", "A", "p", "store", "g")
        assert run(db, "restriction_fence", "A", "p", "store", "next") == [(3, 2)]
        assert not run(db, "memory_candidate", "A", "bank", "doc", 4)
        assert not run(db, "answer_candidates", '"abc"', "A", 4, lanes, 110)
        assert not run(db, "task_current_rows", "A")
        assert run(db, "memory_counts", "A") == [("retiring", 1)]
        assert run(db, "working_head", "A")[0][:4] == (None, None, 0, 0)
        assert not db.execute("PRAGMA foreign_key_check").fetchall()
        assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
    db.close()



def refactoring_regressions(path):
    db = connect(path)
    db.executescript(SCHEMA.read_text())
    with writer(db):
        run(db, "profile", "p", "store", "g", DIGEST)
        run(db, "scope", "A")
        for source, stream in [("S", "editor"), ("S2", "desktop")]:
            run(db, "binding", "A", source, stream, "file", "[]")
            run(db, "stream", "A", source, stream)
        assert run(db, "boot", "p", "store", "g", 1, DIGEST) == [(2,)]
        run(db, "mode", "ready", 2)
        run(db, "handoff", *STREAM, 0, 2, "store")
        for seq, name, t in [(1, "x", 10), (3, "y", 30), (4, "z", 40)]:
            key = hashlib.sha256(name.encode()).digest()
            run(db, "artifact", "A", name, "editor.change", 1, "editor.text", t, t+1, "S", key, REV, DIGEST)
            run(db, "resource", "A", "file", name)
            run(db, "origin", "A", name, "S", "d", seq, seq, None, t, t+1)
            run(db, "receipt", *STREAM, seq, seq, DIGEST, name, "accepted")
            run(db, "part", "A", name, "text", "text/plain", "source_text", hashlib.sha256(b"abc").digest(), b"abc", "[17,20]")
        run(db, "receipt", *STREAM, 2, 2, DIGEST, None, "gap")
        run(db, "gap", *STREAM, 2, None, None, "unavailable", '{}')
        run(db, "receipt", "A", "S2", "desktop", 1, 1, DIGEST, None, "gap")
        run(db, "gap", "A", "S2", "desktop", 1, None, None, "unavailable", '{}')
        assert run(db, "episode_gaps", "A", "S", 31, 10, "x", "y") == [(1,)]
        assert run(db, "episode_gaps", "A", "S", 41, 30, "y", "z") == []
        assert run(db, "artifact_part", "A", "x", "text") == [(b"abc", hashlib.sha256(b"abc").digest(), "text/plain", "source_text", "[17,20]")]
        run(db, "derived_artifact", "A", "m", "context.measured", "derived", 40, 42, DIGEST)
        unit = run(db, "artifact_ord", "A", "m")[0][0]
        run(db, "unit_create", "A", unit, 2, 3, 2, "m", "pending", "eligible")
        run(db, "unit_member_create", "A", unit, 2, "y", "pending")
        run(db, "unit_member_create", "A", unit, 3, "z", "pending")
        run(db, "unit_member_state", "processed", "A", unit, "z")
        assert run(db, "unit_member_rows", "A", unit) == [(2,"y","pending"),(3,"z","processed")]
        for i, name, effective, basis in [(1,"t1",40,"inferred"),(2,"t2",20,"inferred"),(3,"t3",25,"declared"),(4,"t4",50,"inferred")]:
            run(db, "derived_artifact", "A", name, "task.revision", basis, effective, 50+i, DIGEST)
            assert run(db, "task_next_revision", "A", "task") == [(i,)]
            run(db, "task_revision_next", "A", "task", i, name)
            if i == 1:
                run(db, "task_current_create", "A", "task")
                run(db, "task_resource", "A", "file", name)
            run(db, "task_claim_event", "A", "task", "objective", name)
            run(db, "task_claim_refresh", "A", "task", "objective")
            assert run(db, "task_claim_rows", "A", "task") == [("objective", "t1" if i < 3 else "t3")]
        assert run(db, "task_at_cut", "A", "task", 6, 100)[0][0] == "t1"
        assert run(db, "task_claims_at_cut", "A", "task", 6, 100) == [("objective", "t1")]
        assert run(db, "task_claims_at_cut", "A", "task", 8, 100) == [("objective", "t3")]
        for name in ["t1", "t2", "t4"]:
            run(db, "task_question_create", "A", "task", "why", name)
        assert run(db, "task_question_rows", "A", "task", 6, 100) == [("why", "open", "t1", 40)]
        assert run(db, "task_question_rows", "A", "task", 8, 30) == [("why", "open", "t2", 20)]
        assert run(db, "task_question_rows", "A", "task", None, None) == [("why", "open", "t4", 50)]
        run(db, "derived_artifact", "A", "undated", "task.claim", "inferred", None, 60, DIGEST)
        run(db, "task_claim_event", "A", "task", "blocker", "undated")
        assert run(db, "task_undated", "A", "task") == [("blocker", "undated")]
        assert run(db, "task_claims_at_cut", "A", "task", 9, 100) == [("objective", "t3")]
        run(db, "task_claim_recover", "A", "t3")
        assert run(db, "task_claim_rows", "A", "task") == [("objective", "t4")]
        for i, name in enumerate(["t1", "t4"], 1):
            run(db, "memory_select", "A", "selection"+str(i), 1, name, name, 4+i)
        run(db, "memory_generation", "A", "bank", "fp", "bank", 8, "A", "A")
        for i, name in enumerate(["t1", "t4"], 1):
            run(db, "memory_feed", "A", "bank", i, "selection"+str(i), name, "doc"+str(i), "op"+str(i))
            run(db, "memory_issue", "A", "bank", i)
        run(db, "memory_applied", "A", "bank", 1, "op1")
        run(db, "memory_ready", "A", "bank")
        assert run(db, "memory_outstanding", "A", "bank") == [(1,)]
        assert not run(db, "memory_candidate", "A", "bank", "doc1", 8)
        run(db, "memory_applied", "A", "bank", 2, "op2")
        run(db, "memory_ready", "A", "bank")
        assert run(db, "memory_candidate", "A", "bank", "doc1", 8) == [("t1",)]
        assert not run(db, "memory_unfed", "A", "fp")
        run(db, "memory_retiring", "A", "bank")
        run(db, "memory_retired", "A", "bank")
        assert len(run(db, "memory_unfed", "A", "fp")) == 2
        run(db, "advance", 5, b"four", *STREAM, 1, 1, None)
        run(db, "mode", "disarmed", 2)
        assert run(db, "backup_cut") == [(9,)]
        assert run(db, "backup_counts") == [("A",9)]
        assert run(db, "backup_streams")[0] == ("A", "S", "editor", 1, 5, b"four", 0)
        run(db, "restore_identity", "next-store", "p", "store", "g", 1, DIGEST)
        run(db, "restore_ordinal_seed", 99)
        run(db, "restore_ordinal", 99)
        run(db, "receipt", *STREAM, 5, 10, DIGEST, None, "gap")
        run(db, "gap", *STREAM, 5, None, None, "restore_loss", '{"count":6}')
        assert run(db, "restore_loss_cover", *STREAM, 5, 10) == [(1,)]
        assert run(db, "restore_loss_cover", *STREAM, 6, 9) == [(1,)]
        assert run(db, "restore_loss_cover", *STREAM, 4, 10) == []
        assert run(db, "restore_loss_cover", *STREAM, 5, 11) == []
        run(db, "restore_frontier", 2, 11, b"new", 0, *STREAM, 5)
        assert run(db, "backup_streams")[0] == ("A", "S", "editor", 2, 11, b"new", 0)
        assert run(db, "selection", "p", "next-store", "g") == [(1,DIGEST)]
        assert not run(db, "selection", "p", "store", "g")
        run(db, "restore_marker", "A", "S", hashlib.sha256(b"x").digest(), REV, "expired")
        assert run(db, "restore_marker_victims") == [("A","x","expired")]
        assert len(run(db, "backup_tombstones")) == 1
        run(db, "restore_pending_work")
        run(db, "restore_withdraw_banks")
        run(db, "restore_bank", "A", "after-cut", "hindsight", "fp", "after-cut", 99, "A")
        assert run(db, "backup_banks") == [("A","after-cut","hindsight","fp","after-cut",99)]
        assert run(db, "restore_scopes") == [("A",)]
        assert run(db, "restore_opaque_consumers") == []
        run(db, "derived_artifact", "A", "new", "context.measured", "derived", 100, 100, DIGEST)
        assert run(db, "artifact_ord", "A", "new") == [(100,)]
        assert not db.execute("PRAGMA foreign_key_check").fetchall()
        assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
    db.close()



def durable_regressions(path):
    db = connect(path)
    db.executescript(SCHEMA.read_text())
    with writer(db):
        run(db, "profile", "p", "store", "g", DIGEST)
        run(db, "scope", "A")
        run(db, "binding", "A", "S", "editor", "file", "[]")
        run(db, "stream", *STREAM)
        run(db, "boot", "p", "store", "g", 1, DIGEST)
        run(db, "mode", "ready", 2)
        run(db, "handoff", *STREAM, 0, 2, "store")
        for seq, name in [(1, "x"), (2, "y")]:
            key = hashlib.sha256(name.encode()).digest()
            run(db, "artifact", "A", name, "editor.change", 1, "editor.text", seq*10, seq*10+1, "S", key, REV, DIGEST)
            run(db, "resource", "A", "file", name)
            run(db, "origin", "A", name, "S", "d", seq, seq, None, seq*10, seq*10+1)
            run(db, "receipt", *STREAM, seq, seq, DIGEST, name, "accepted")
            run(db, "part", "A", name, "fields", "application/json", "structured", hashlib.sha256(b"{}").digest(), b"{}", None)
            run(db, "demand_create", "A", seq, name)
            assert run(db, "measured_exists", "A", seq) == [(1,)]
        assert run(db, "demand_count", "A") == [(2,)]
        assert [r[1] for r in run(db, "demand_rows", "A")] == ["x", "y"]
        run(db, "receipt", *STREAM, 3, 3, DIGEST, None, "gap")
        run(db, "gap", *STREAM, 3, None, None, "unavailable", '{}')
        run(db, "receipt", *STREAM, 4, 4, DIGEST, "y", "accepted")
        run(db, "duplicate", *STREAM, 4)
        assert run(db, "episode_gaps", "A", "S", 21, 10, "x", "y") == []
        run(db, "derived_artifact", "A", "ep", "episode", "derived", 20, 25, DIGEST)
        for name in ["x", "y"]:
            run(db, "input_edge", "A", "ep", name)
        eid = "a" * 32
        run(db, "episode_version", "A", eid, "ep")
        run(db, "episode_resource", "A", "file", "ep")
        assert run(db, "episode_versions", "A", "x") == [(eid,)]
        assert run(db, "episode_latest", "A", eid) == [("ep",)]
        run(db, "derived_artifact", "A", "m", "context.measured", "derived", 20, 25, DIGEST)
        run(db, "input_edge", "A", "m", "ep")
        unit = run(db, "artifact_ord", "A", "m")[0][0]
        run(db, "unit_create", "A", unit, 1, 2, 2, "m", "pending", "eligible")
        for seq, name in [(1,"x"),(2,"y")]:
            run(db, "unit_member_create", "A", unit, seq, name, "pending")
            run(db, "demand_remove", "A", seq)
            assert run(db, "measured_exists", "A", seq) == [(1,)]
        assert run(db, "demand_count", "A") == [(0,)]
        run(db, "derived_artifact", "A", "packet", "context.packet", "derived", None, 26, DIGEST)
        run(db, "input_edge", "A", "packet", "m")
        assert run(db, "prepare_work", "A", "w", "exact-input-key", "store", 2, 1, 1, "m") == [("w",)]
        run(db, "bind_work_target", "packet", "A", "w")
        assert run(db, "work_target", "A", "w") == [("packet",)]
        run(db, "start_attempt", "A", "a", "w", 27)
        run(db, "active_attempt", "A", "w", "a")
        assert run(db, "pending_units", "A") == []
        run(db, "recover_scope_attempts", 28, "A")
        run(db, "recover_scope_active", "A")
        assert run(db, "pending_units", "A") == [(unit,)]
        run(db, "start_attempt", "A", "b", "w", 29)
        run(db, "active_attempt", "A", "w", "b")
        run(db, "issue_attempt", "A", "w", "b")
        run(db, "model_issue", "b", "fp", 29)
        run(db, "recover_scope_attempts", 30, "A")
        run(db, "recover_scope_active", "A")
        assert run(db, "pending_units", "A") == []
        run(db, "model_return", "b", "fp")
        run(db, "provider_returned", "A", "w", "b")
        run(db, "recover_scope_attempts", 31, "A")
        run(db, "recover_scope_active", "A")
        assert run(db, "pending_units", "A") == [(unit,)]
        run(db, "start_attempt", "A", "c", "w", 32)
        run(db, "active_attempt", "A", "w", "c")
        run(db, "issue_attempt", "A", "w", "c")
        run(db, "model_issue", "c", "fp", 32)
        run(db, "provider_uncertain", 33, "A", "w", "c")
        run(db, "remove_work", "A", "packet")
        assert run(db, "unknown_attempts") == [(1,)]
        run(db, "boot_attempts", 34)
        run(db, "boot_active")
        assert run(db, "unknown_attempts") == [(1,)]
        # Non-content physical fence survives withdrawal of the work itself.
        run(db, "model_return", "c", "fp")
        assert run(db, "unknown_attempts") == [(0,)]
        # More than one transaction's targets, plus overlapping origins.
        previous = "packet"
        for n in range(70):
            name = "dependent" + str(n)
            run(db, "derived_artifact", "A", name, "context.measured", "derived", None, 40+n, DIGEST)
            run(db, "input_edge", "A", name, previous)
            previous = name
        run(db, "memory_select", "A", "selection", 1, "y", "y", 2)
        for i in range(3):
            bank = "bank" + str(i)
            run(db, "memory_generation", "A", bank, "fp", bank, i+1, "A", "A")
            run(db, "memory_feed", "A", bank, 1, "selection", "y", "doc" + str(i), "operation" + str(i))
            run(db, "memory_issue", "A", bank, 1)
            run(db, "memory_applied", "A", bank, 1, "operation" + str(i))
            run(db, "memory_ready", "A", bank)
        assert len(run(db, "memory_ready_generations", "A", "fp", 100)) == 3
        run(db, "mode", "disarmed", 2)
        roots, total = run(db, "restriction_counts", "A", "x")[0]
        assert roots == 1 and total == 74
        args = ("op", "A", KEY, DIGEST, "next")
        payload = '{"originals":1,"affected":74,"scope_epoch":1}'
        run(db, "restriction_begin", *args, payload, 120)
        run(db, "restriction_targets", "A", "x", "op")
        assert run(db, "restriction_remaining", "op") == [(total,)]
        assert run(db, "restriction_pending", *args) == [(payload.encode(),)]
        run(db, "restriction_finish", "{}", 121, "op")
        assert db.execute("SELECT changes()").fetchone() == (0,)
    # Interrupt after one committed deletion chunk and reopen the DB.
    with writer(db):
        first = run(db, "restriction_batch", "op")
        assert len(first) == 64
        for artifact, source, ord_ in first:
            assert not source
            run(db, "purge", "A", artifact)
            run(db, "restriction_remove_target", "op", ord_)
    db.close()
    db = connect(path)
    with writer(db):
        assert run(db, "restriction_pending", *args) == [(payload.encode(),)]
        assert run(db, "restriction_remaining", "op") == [(10,)]
        for artifact, source, ord_ in run(db, "restriction_batch", "op"):
            for name in "withdraw_generation withdraw_feed remove_selection remove_owner_target remove_work reset_head reset_interpreted remove_unit_manifest reset_members reset_unit_result task_unclose task_head_recover task_claim_recover remove_task_focus remove_task_edges clear_task_parent remove_task remove_task_claim".split():
                run(db, name, "A", artifact)
            if source:
                for name in "mark clear_ack clear_duplicate retire".split():
                    run(db, name, "A", artifact)
            run(db, "unindex", "A", artifact)
            run(db, "purge", "A", artifact)
            run(db, "restriction_remove_target", "op", ord_)
        assert run(db, "restriction_remaining", "op") == [(0,)]
        run(db, "restriction_scope", "A", 1)
        run(db, "restriction_token", "next", "p", "store", "g")
        run(db, "restriction_finish", "{}", 122, "op")
        assert run(db, "restriction_committed", "op", "A", "next", DIGEST) == [("{}",)]
        assert run(db, "artifact_ord", "A", "x") == []
        assert run(db, "artifact_ord", "A", "y") == [(2,)]
        assert db.execute("PRAGMA foreign_key_check").fetchall() == []
        assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
    db.close()


def pending_discovery(path):
    with closing(connect(path)) as db:
        db.executescript(SCHEMA.read_text())
        with writer(db):
            run(db, "profile", "p", "store", "g", DIGEST)
            run(db, "scope", "A")
            run(db, "derived_artifact", "A", "first", "episode", "derived", 1, 1, DIGEST)
            for unit in range(2, 19):
                manifest = f"m{unit}"
                run(db, "derived_artifact", "A", manifest, "context.measured", "derived", 1, unit, DIGEST)
                run(db, "unit_create", "A", unit, 1, 1, 1, manifest, "pending", "eligible")
                if unit < 18:
                    run(db, "settle_unit", "pending", "attempt_failed", None, "A", unit)
            # Sixteen failed groups must not block an untried group on every wake.
            assert run(db, "pending_units", "A") == [(18,)] + [(u,) for u in range(2, 17)]
            assert run(db, "pending_unit", "A", 17) == [(17, 1, "m17")]


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        check(Path(temp) / "test.db")
        pipeline(Path(temp) / "pipeline.db")
        pending_discovery(Path(temp) / "pending.db")
        refactoring_regressions(Path(temp) / "refactor.db")
        durable_regressions(Path(temp) / "durable.db")
        print(f"SQLite {sqlite3.sqlite_version}: {len(SEEN)} distinct statements executed; "
              f"{len(SQL)} statements prepared; receipt, pipeline, refactoring and durable fixtures passed")
