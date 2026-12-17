import contextlib
from pathlib import Path
import sqlite3
import tempfile
import unittest

from snapshot import transfer


class SnapshotTests(unittest.TestCase):
    def test_online_copy_keeps_committed_wal_rows_and_restores_to_new_path(self):
        with tempfile.TemporaryDirectory() as temp, contextlib.ExitStack() as stack:
            root = Path(temp)
            sources = [root / "source-core.db", root / "source-calendar.db"]
            for number, source in enumerate(sources):
                writer = stack.enter_context(contextlib.closing(sqlite3.connect(source)))
                self.assertEqual(writer.execute("PRAGMA journal_mode=WAL").fetchone()[0], "wal")
                writer.execute("PRAGMA wal_autocheckpoint=0")
                writer.execute("CREATE TABLE fixture(id INTEGER)")
                writer.execute("INSERT INTO fixture VALUES(?)", (number,))
                writer.commit()
                self.assertGreater(Path(str(source) + "-wal").stat().st_size, 0)
            backup = root / "backup"
            restore = root / "restored"
            transfer("backup", *sources, backup)
            copy = (backup / "core/secretary.db", backup / "calendar/calendar.db")
            transfer("restore", *copy, restore)
            with self.assertRaises(FileExistsError):
                transfer("restore", *copy, restore)
            for number, name in enumerate(("core/secretary.db", "calendar/calendar.db")):
                with contextlib.closing(sqlite3.connect(restore / name)) as db:
                    self.assertEqual(db.execute("SELECT id FROM fixture").fetchall(), [(number,)])
                    self.assertEqual(db.execute("PRAGMA integrity_check").fetchall(), [("ok",)])

    def test_restore_refuses_changed_snapshot(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            dbfile = root / "source.db"
            with contextlib.closing(sqlite3.connect(dbfile)) as db:
                db.execute("CREATE TABLE data(value TEXT)")
            backup = root / "backup"
            transfer("backup", dbfile, dbfile, backup)
            core = backup / "core/secretary.db"
            with core.open("ab") as corrupt:
                corrupt.write(b"changed")
            with self.assertRaisesRegex(ValueError, "checksum"):
                transfer("restore", core, backup / "calendar/calendar.db", root / "restored")


if __name__ == "__main__":
    unittest.main()
