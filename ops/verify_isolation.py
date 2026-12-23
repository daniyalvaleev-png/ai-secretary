"""Reproducible one-command 3-user isolation, migration, crash-recovery and Docker boundary verifier."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import secrets
import shutil
import sqlite3
import subprocess
import sys
import tempfile

from manage import ROOT, flutter_packages, run, venv_python
from snapshot import transfer


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _copy_ro_sqlite(src: Path, dst: Path) -> None:
    src_uri = f"file:{src.resolve().as_posix()}?mode=ro"
    s = sqlite3.connect(src_uri, uri=True)
    d = sqlite3.connect(dst)
    try:
        s.backup(d)
    finally:
        d.close()
        s.close()


def verify_migrations_and_backup_restore() -> None:
    """Verify repeatable migrations, legacy adoption, foreign keys, and snapshot restore on isolated copies."""
    print("[v0.3.5] Verifying migrations, legacy preservation, and online snapshot backup/restore...")
    with tempfile.TemporaryDirectory(prefix="aisec-v035-mig-") as tmp:
        t = Path(tmp)

        # 1. Synthetic Core + Calendar migration + online snapshot backup/restore + integrity check.
        core_db = t / "core.db"
        cal_db = t / "calendar.db"
        c = sqlite3.connect(core_db)
        c.executescript(
            "CREATE TABLE emails("
            "uid INTEGER PRIMARY KEY, from_addr TEXT, subject TEXT, body TEXT, received_at INTEGER, "
            "urgency TEXT, requires_confirmation INTEGER, suggested_action TEXT, status TEXT, draft TEXT, "
            "suspicious INTEGER DEFAULT 0, suspicion_reason TEXT DEFAULT '', "
            "meeting_title TEXT DEFAULT '', meeting_start TEXT DEFAULT '', meeting_end TEXT DEFAULT '', "
            "calendar_note TEXT DEFAULT '', calendar_event_id TEXT DEFAULT '');"
            "INSERT INTO emails(uid,from_addr,subject,body,received_at,urgency,requires_confirmation,suggested_action,status,draft) "
            "VALUES(77,'hist@example.invalid','Legacy Historical','body',100,'высокая',1,'reply','pending','');"
            "CREATE TABLE processed_uids(uid INTEGER PRIMARY KEY);"
            "INSERT INTO processed_uids VALUES(77);"
            "CREATE TABLE users(id INTEGER PRIMARY KEY AUTOINCREMENT, login TEXT NOT NULL UNIQUE, password_hash TEXT NOT NULL, created_at INTEGER NOT NULL);"
            "INSERT INTO users(login,password_hash,created_at) VALUES('alice','hash',100),('bob','hash',100),('charlie','hash',100);"
            "CREATE TABLE sessions(token_hash TEXT PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE, created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL);"
        )
        c.commit()
        c.close()

        cal = sqlite3.connect(cal_db)
        cal.executescript(
            "CREATE TABLE events(id TEXT PRIMARY KEY, title TEXT NOT NULL, start_unix INTEGER NOT NULL, end_unix INTEGER NOT NULL, description TEXT NOT NULL DEFAULT '');"
            "INSERT INTO events VALUES('legacy-ev-1','Historical Unassigned',1760000000,1760003600,'do not auto-assign');"
        )
        cal.commit()
        cal.close()

        # Run migrate-db TWICE on both DBs for idempotency.
        for _ in range(2):
            run(["go", "run", ".", "migrate-db", str(core_db)], ROOT / "go-gateway")
            run(["go", "run", ".", "migrate-db", str(cal_db)], ROOT / "calendar-mcp")

        c = sqlite3.connect(core_db)
        assert c.execute("PRAGMA user_version").fetchone()[0] == 10
        assert c.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
        assert c.execute("PRAGMA foreign_key_check").fetchall() == []
        assert c.execute("SELECT count(*) FROM emails").fetchone()[0] == 1
        assert c.execute("SELECT count(*) FROM messages").fetchone()[0] == 0
        c.close()

        cal = sqlite3.connect(cal_db)
        assert cal.execute("PRAGMA user_version").fetchone()[0] == 2
        assert cal.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
        assert cal.execute("PRAGMA foreign_key_check").fetchall() == []
        assert cal.execute("SELECT count(*) FROM events WHERE owner_id IS NULL").fetchone()[0] == 1
        cal.close()

        # Operator manifest adoption preserves original unassigned row and is idempotent.
        manifest = t / "manifest.json"
        manifest.write_text(
            json.dumps({
                "owner_id": 1,
                "evidence": "verify-isolation-v035",
                "confirm": True,
                "event_ids": ["legacy-ev-1"],
            }),
            encoding="utf8",
        )
        for _ in range(2):
            run(["go", "run", ".", "adopt-legacy", str(cal_db), str(manifest)], ROOT / "calendar-mcp")

        cal = sqlite3.connect(cal_db)
        assert cal.execute("SELECT count(*) FROM events WHERE owner_id IS NULL").fetchone()[0] == 1
        assert cal.execute("SELECT count(*) FROM events WHERE owner_id = 1").fetchone()[0] == 1
        assert cal.execute("SELECT count(*) FROM events WHERE owner_id IN (2, 3)").fetchone()[0] == 0
        cal.close()

        # Verify online snapshot backup & restore to a clean directory.
        snap_dir = t / "snapshot"
        restore_dir = t / "restored"
        transfer("backup", core_db, cal_db, snap_dir)
        transfer("restore", snap_dir / "core/secretary.db", snap_dir / "calendar/calendar.db", restore_dir)
        rc = sqlite3.connect(restore_dir / "core/secretary.db")
        assert rc.execute("PRAGMA user_version").fetchone()[0] == 10
        assert rc.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
        rc.close()
        rcal = sqlite3.connect(restore_dir / "calendar/calendar.db")
        assert rcal.execute("PRAGMA user_version").fetchone()[0] == 2
        assert rcal.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
        rcal.close()

        # 2. If local restored historical copies exist under .local/, verify them strictly read-only.
        for label, src, module, expected_ver in [
            ("core", ROOT / ".local/v035-backups/core-v6-copy.db", "go-gateway", 10),
            ("calendar", ROOT / ".local/v035-backups/calendar-v1-copy.db", "calendar-mcp", 2),
        ]:
            if not src.is_file():
                continue
            before = _sha256(src)
            copy_dst = t / f"ro-{label}.db"
            _copy_ro_sqlite(src, copy_dst)
            for _ in range(2):
                run(["go", "run", ".", "migrate-db", str(copy_dst)], ROOT / module)
            conn = sqlite3.connect(copy_dst)
            try:
                assert conn.execute("PRAGMA user_version").fetchone()[0] == expected_ver
                assert conn.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
                assert conn.execute("PRAGMA foreign_key_check").fetchall() == []
            finally:
                conn.close()
            assert _sha256(src) == before, f"read-only source {src} changed!"
    print("[v0.3.5] Migrations, legacy preservation, and snapshot restore: PASS")


def verify_docker_network_isolation() -> None:
    """Spin up a disposable Compose stack and assert strict network & secret boundaries."""
    print("[v0.3.5] Verifying live Docker network and secret boundaries...")
    web = ROOT / ".local/web"
    if not (web / "index.html").is_file():
        raise FileNotFoundError("Build .local/web before Docker network verification (./secretary.ps1 build-web)")
    project = "aisec-iso-" + secrets.token_hex(4)
    with tempfile.TemporaryDirectory(prefix="aisec-v035-net-") as tmp:
        t = Path(tmp)
        env_file = t / "iso.env"
        env_file.write_text(
            f"OWNER_LOGIN=iso-owner\nAGENT_API_KEY={secrets.token_hex(32)}\n"
            f"CALENDAR_API_KEY={secrets.token_hex(32)}\nMAIL_CREDENTIALS_KEY={secrets.token_hex(32)}\n"
            f"WEB_PORT=0\nWEB_BUILD_DIR='{web.as_posix()}'\nSNAPSHOT_DIR='{t.as_posix()}'\n"
            "MAIL_SYNC_ENABLED=0\nMAIL_SEND_ENABLED=0\n",
            encoding="utf8",
        )
        cmd = ["docker", "compose", "-f", str(ROOT / "compose.yaml"), "--env-file", str(env_file), "-p", project]
        try:
            subprocess.run([*cmd, "build"], check=True, cwd=ROOT)
            subprocess.run([*cmd, "run", "--rm", "--no-deps", "-T", "core", "create-user", "iso-owner"],
                           input="secretpass123\nsecretpass123\n", text=True, check=True, cwd=ROOT)
            subprocess.run([*cmd, "up", "-d", "--wait", "--wait-timeout", "120"], check=True, cwd=ROOT)

            probe_agent = (
                "import os, socket; "
                "bad = [k for k in ('CALENDAR_API_KEY','CALENDAR_URL','MAIL_CREDENTIALS_KEY','BOT_APP_PASSWORD','TELEGRAM_BOT_TOKEN') if k in os.environ]; "
                "assert not bad, bad; "
                "reached = True\n"
                "try:\n"
                "    socket.create_connection(('calendar', 8095), timeout=2)\n"
                "except OSError:\n"
                "    reached = False\n"
                "assert not reached, 'agent reached calendar:8095!'; "
                "print('AGENT_ISOLATION_OK')"
            )
            subprocess.run([*cmd, "exec", "-T", "agent", "python", "-c", probe_agent], check=True, cwd=ROOT)

            cal_cid = subprocess.run([*cmd, "ps", "-q", "calendar"], capture_output=True, text=True, check=True, cwd=ROOT).stdout.strip()
            cal_info = json.loads(subprocess.run(["docker", "inspect", cal_cid], capture_output=True, text=True, check=True).stdout)[0]
            cal_nets = list(cal_info["NetworkSettings"]["Networks"].keys())
            assert len(cal_nets) == 1 and cal_nets[0].endswith("_calendar_internal"), cal_nets
            net_info = json.loads(subprocess.run(["docker", "network", "inspect", cal_nets[0]], capture_output=True, text=True, check=True).stdout)[0]
            assert net_info["Internal"] is True, net_info
            cal_env_keys = {e.split("=", 1)[0] for e in cal_info["Config"]["Env"]}
            assert not (cal_env_keys & {"AGENT_API_KEY", "MAIL_CREDENTIALS_KEY", "BOT_APP_PASSWORD", "TELEGRAM_BOT_TOKEN"})
            assert not cal_info["HostConfig"]["PortBindings"]
            print("CALENDAR_ISOLATION_OK")

            core_cid = subprocess.run([*cmd, "ps", "-q", "core"], capture_output=True, text=True, check=True, cwd=ROOT).stdout.strip()
            core_info = json.loads(subprocess.run(["docker", "inspect", core_cid], capture_output=True, text=True, check=True).stdout)[0]
            bindings = core_info["HostConfig"]["PortBindings"]["8080/tcp"]
            assert all(b["HostIp"] == "127.0.0.1" for b in bindings), bindings
            core_env_keys = {e.split("=", 1)[0] for e in core_info["Config"]["Env"]}
            assert not (core_env_keys & {"BOT_APP_PASSWORD", "BOT_EMAIL", "TELEGRAM_BOT_TOKEN", "TELEGRAM_CHAT_ID"})
            print("CORE_BOUNDARY_OK")

            # Also verify all Agent tests (including tzdata DST gap/fold tests) inside the Linux image.
            subprocess.run([
                "docker", "run", "--rm",
                "-v", f"{(ROOT / 'agent').as_posix()}:/tests:ro",
                "-e", "AGENT_API_KEY=test-key",
                f"{project}-agent:latest",
                "python", "-m", "unittest", "discover", "-s", "/tests", "-v",
            ], check=True, cwd=ROOT)
            print("AGENT_LINUX_TZDATA_TESTS_OK")
        finally:
            subprocess.run([*cmd, "down", "-v", "--timeout", "30"], check=False, cwd=ROOT)
    print("[v0.3.5] Docker network and secret boundaries: PASS")


def verify_all(with_race: bool, with_docker: bool, with_smoke: bool, with_ollama: bool) -> None:
    print("[v0.3.5] Running Go tests & go vet...")
    for module in ("go-gateway", "calendar-mcp"):
        run(["go", "test", "-count=1", "./..."], ROOT / module)
        run(["go", "vet", "./..."], ROOT / module)

    print("[v0.3.5] Running Python pip check & unittest suites...")
    run([str(venv_python()), "-m", "pip", "check"])
    run([str(venv_python()), "-m", "unittest", "discover", "-v"], ROOT / "agent")
    run([sys.executable, "-m", "unittest", "discover", "-s", "ops", "-v"])

    print("[v0.3.5] Running Flutter analyze & widget tests...")
    flutter_packages()
    run(["flutter", "--no-version-check", "analyze", "--no-pub"], ROOT / "app")
    run(["flutter", "--no-version-check", "test", "--no-pub"], ROOT / "app")

    verify_migrations_and_backup_restore()

    if with_race:
        print("[v0.3.5] Running Go race detector (Linux container if Windows host)...")
        if os.name == "nt":
            for module in ("calendar-mcp", "go-gateway"):
                run([
                    "docker", "run", "--rm",
                    "-v", f"{ROOT.as_posix()}:/src",
                    "-w", f"/src/{module}",
                    "golang:1.27.4-bookworm",
                    "go", "test", "-race", "-count=1", "./...",
                ])
        else:
            for module in ("calendar-mcp", "go-gateway"):
                run(["go", "test", "-race", "-count=1", "./..."], ROOT / module)

    if with_docker:
        verify_docker_network_isolation()

    if with_smoke:
        print("[v0.3.5] Running native Windows + Edge browser smoke...")
        run([sys.executable, str(ROOT / "ops/smoke.py"), "--browser", "--port", "18080",
             "--evidence", str(ROOT / ".local/evidence-v035")])
        if with_docker:
            print("[v0.3.5] Running Docker Compose smoke...")
            args = [sys.executable, str(ROOT / "ops/compose_smoke.py"), "--prefix", "aisec-v035"]
            if with_ollama:
                args.append("--with-ollama")
            run(args)

    print("[v0.3.5] ALL REQUESTED ISOLATION VERIFICATION CHECKS PASSED")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--race", action="store_true", help="Run Go race detector")
    parser.add_argument("--docker", action="store_true", help="Run live Docker network/secret boundary verification")
    parser.add_argument("--smoke", action="store_true", help="Run native + Edge (and Compose if --docker) smoke")
    parser.add_argument("--with-ollama", action="store_true", help="Enable Ollama draft check in Compose smoke")
    parser.add_argument("--full", action="store_true", help="Run everything: tests, migrations, race, docker, smoke+ollama")
    args = parser.parse_args()
    if args.full:
        verify_all(with_race=True, with_docker=True, with_smoke=True, with_ollama=True)
    else:
        verify_all(with_race=args.race, with_docker=args.docker, with_smoke=args.smoke, with_ollama=args.with_ollama)


if __name__ == "__main__":
    main()
