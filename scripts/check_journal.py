"""Exercise the packaged SQLite statements without the BEAM or a private profile."""
from contextlib import contextmanager
from pathlib import Path
import sqlite3
import tempfile

ROOT = Path(__file__).resolve().parents[1] / "core/jarvis_runtime/lib/jarvis/journal"
SQL = dict(section.split("\n", 1) for section in
           (ROOT / "queries.sql").read_text().split("-- ") if section)
STREAM = ("A", "S", "editor")
FENCE = STREAM + ("file", "[]", 1, 1, "store", 2)
KEY = b"k" * 32
REV = b"r" * 32
DIGEST = bytes(range(32))


def run(db, name, *args):
    return db.execute(SQL[name], args).fetchall()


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
    a.executescript((ROOT / "schema.sql").read_text())
    with writer(a):
        run(a, "profile", "p", "store", "g", DIGEST)
        run(a, "scope", "A")
        run(a, "binding", "A", "S", "file", "[]")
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
        assert not run(a, "blocked", "A", "S", KEY, REV, "A", "S", "d", 41, 41, 10, 10)
        run(a, "artifact", "A", "x", 10, 11, "S", KEY, REV, DIGEST)
        run(a, "origin", "A", "x", "S", "d", 41, 41, 10, 11)
        run(a, "part", "A", "x", "text", "text/plain", "source_text", DIGEST, b"abc")
        run(a, "resource", "A", "file", "x")
        run(a, "index_text", "A", "x", "abc")
        assert run(a, "search", '"abc"', "A", "file", "S")[0][0] == "x"
        assert not run(a, "search", '"abc"', "B", "file", "S")
        assert not run(a, "search", '"abc"', "A", "other", "S")
        run(a, "receipt", *STREAM, 1, 1, DIGEST, "x", "accepted")
        run(a, "ack", *STREAM, 1, 1, DIGEST)
        run(a, "advance", b"one", *STREAM, 1, 1, None)
        assert a.execute("SELECT changes()").fetchone() == (1,)
    a.close()
    with writer(b):
        run(b, "handoff", *STREAM, 1, 2, "store")
        assert run(b, "fence", *FENCE) == [(2, 2, b"one", 0)]
        assert run(b, "replay", *STREAM, 1) == [(DIGEST, "accepted", "x", None)]
        assert run(b, "existing", "A", "S", KEY, REV) == [("x", DIGEST)]
        assert run(b, "history", "A", "file", "S") == [("x", 10, 11, b"abc", DIGEST)]
    a = connect(path)
    for gen, bookmark in [(1, b"one"), (2, b"wrong")]:
        try:
            with writer(a):
                run(a, "receipt", *STREAM, 2, 2, DIGEST, "x", "accepted")
                run(a, "duplicate", *STREAM, 2)
                run(a, "ack", *STREAM, 2, 2, DIGEST)
                run(a, "advance", b"two", *STREAM, gen, 2, bookmark)
                assert a.execute("SELECT changes()").fetchone() == (0,)
                raise ValueError("abort")
        except ValueError:
            pass
        assert not run(b, "replay", *STREAM, 2)
    with writer(b):
        run(b, "receipt", *STREAM, 2, 2, DIGEST, "x", "accepted")
        run(b, "duplicate", *STREAM, 2)
        run(b, "ack", *STREAM, 2, 2, DIGEST)
        run(b, "advance", b"two", *STREAM, 2, 2, b"one")
        assert run(b, "replay", *STREAM, 2)[0][-1] == 2
        run(b, "block", "A", "S", "deny", "d", 41, 41)
        assert run(b, "victims", "A", "S", "d", 41, 41) == [("x",)]
        for name in "mark clear_ack clear_duplicate retire unindex purge".split():
            run(b, name, "A", "x")
        assert run(b, "blocked", "A", "S", KEY, REV, "A", "S", "d", 41, 41, 10, 10)
        assert run(b, "blocked", "A", "S", KEY, DIGEST, "A", "S", "d", 41, 41, 10, 10)
    for seq in [1, 2]:
        assert run(a, "replay", *STREAM, seq) == [(None, "retired", None, None)]
    assert not run(a, "history", "A", "file", "S")
    assert not a.execute("SELECT 1 FROM search_fts").fetchall()
    assert not a.execute("PRAGMA foreign_key_check").fetchall()
    assert a.execute("PRAGMA integrity_check").fetchone() == ("ok",)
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
    assert not run(b, "result", "op", DIGEST, REV)
    a.close()
    b.close()
    print(f"SQLite {sqlite3.sqlite_version}: {len(SQL)} journal statements passed")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        check(Path(temp) / "test.db")
