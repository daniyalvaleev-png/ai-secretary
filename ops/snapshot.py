"""Copy two SQLite databases with the SQLite backup API, including committed WAL pages."""
import argparse
from contextlib import closing
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import sqlite3
import time
from file_security import protect

DATABASES = {"core": "secretary.db", "calendar": "calendar.db"}


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def integrity(db):
    if db.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
        raise ValueError("SQLite integrity_check failed")


def copy_db(source, target):
    deadline = time.monotonic() + 90

    def check_deadline(status, remaining, total):
        if time.monotonic() > deadline:
            raise TimeoutError("SQLite backup did not finish within 90 seconds")

    with closing(sqlite3.connect(source.resolve().as_uri() + "?mode=ro", uri=True)) as reader:
        with closing(sqlite3.connect(target)) as writer:
            reader.backup(writer, pages=128, progress=check_deadline)
            writer.execute("PRAGMA journal_mode=DELETE")
            integrity(writer)


def transfer(mode, core, calendar, destination):
    sources = {"core": core, "calendar": calendar}
    destination = destination.resolve()
    if mode == "restore":
        manifest = json.loads((core.parent.parent / "manifest.json").read_text(encoding="utf8"))
    for label, source in sources.items():
        if not source.is_file():
            raise FileNotFoundError(f"Missing {label} SQLite database")
        if mode == "restore" and digest(source) != manifest["sha256"][label]:
            raise ValueError(f"{label} checksum mismatch")
    # mkdir without exist_ok prevents replacement of an existing dataset.
    destination.mkdir(mode=0o700)
    protect(destination,directory=True)
    hashes = {}
    for label, filename in DATABASES.items():
        child = destination / label
        child.mkdir(mode=0o700)
        protect(child,directory=True)
        target = child / filename
        copy_db(sources[label], target)
        protect(target)
        hashes[label] = digest(target)
        print(f"{label}: integrity_check ok", flush=True)
    (destination / "manifest.json").write_text(
        json.dumps({"created_utc": datetime.now(timezone.utc).isoformat(), "sha256": hashes}, indent=2),
        encoding="utf8",
    )
    protect(destination/"manifest.json")
    print(f"{mode}: complete")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("mode", choices=["backup", "restore"])
    cli.add_argument("--core", type=Path, required=True)
    cli.add_argument("--calendar", type=Path, required=True)
    cli.add_argument("--destination", type=Path, required=True)
    args = cli.parse_args()
    transfer(args.mode, args.core, args.calendar, args.destination)


if __name__ == "__main__":
    main()
