"""Build and restart a disposable Compose project using synthetic SQLite contents."""
import argparse
import os
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile
import time
import urllib.request

from manage import ROOT, settings
from smoke import FIXTURE_SQL, LOGIN, UID, request


def smoke(project_prefix, with_ollama, web_dir=None):
    project = project_prefix + "-" + secrets.token_hex(4)
    process_env = {key: value for key, value in os.environ.items()
                   if key.upper() not in settings(ROOT / ".env.example")
                   and key.upper() not in ("SNAPSHOT_DIR", "WEB_BUILD_DIR", "COMPOSE_FILE", "COMPOSE_PROFILES")}
    with tempfile.TemporaryDirectory(prefix="secretary-compose-") as temp:
        directory = Path(temp)
        config = directory / "compose.env"
        web = web_dir or ROOT / ".local/web"
        if not (web / "index.html").is_file():
            raise FileNotFoundError("Build .local/web with the management CLI")
        config.write_text(
            f"OWNER_LOGIN={LOGIN}\nAGENT_API_KEY={secrets.token_hex(32)}\n"
            f"CALENDAR_API_KEY={secrets.token_hex(32)}\nMAIL_CREDENTIALS_KEY={secrets.token_hex(32)}\nWEB_PORT=0\n"
            f"WEB_BUILD_DIR='{web.as_posix()}'\nSNAPSHOT_DIR='{directory.as_posix()}'\n"
            "MAIL_SYNC_ENABLED=0\nMAIL_SEND_ENABLED=0\nIMAP_ENABLED=0\nMAIL_SENDER=disabled\n"
            "NO_PROXY=localhost,127.0.0.1,host.docker.internal,core,agent,calendar\n",
            encoding="utf8",
        )
        cmd = ["docker", "compose", "--file", str(ROOT / "compose.yaml"), "--env-file", str(config), "-p", project]
        def run(*args, **kwargs):
            return subprocess.run([*cmd, *args], check=True, cwd=ROOT, env=process_env, **kwargs)

        def core_url():
            address = run("port", "core", "8080", capture_output=True, text=True).stdout.strip()
            if not address.startswith("127.0.0.1:"):
                raise RuntimeError("Expected a Docker-assigned loopback port")
            return "http://" + address

        password = secrets.token_hex(16)
        run("config", "--quiet")
        run("build")
        try:
            run("run", "--rm", "--no-deps", "-T", "core", "create-user", LOGIN,
                input=f"{password}\n{password}\n", text=True)
            run("up", "-d", "--wait", "--wait-timeout", "120")
            run("ps")
            base = core_url()
            with urllib.request.urlopen(base, timeout=8) as response:
                assert b"flutter_bootstrap.js" in response.read()
            code, auth = request(base, "/api/login", data={"login": LOGIN, "password": password})
            assert code == 200
            token = auth["token"]
            states = request(base, "/api/status")[1]
            assert states["agent"] == "ok" and states["calendar"] == "ok", states
            assert states["events"] == "durable", states
            assert all(states[name] == "blocked" for name in ("imap", "smtp", "gmail", "telegram"))
            # Test-only input into both volumes from one helper in the same Linux engine.
            fixture = (
                "import sqlite3; "
                "c=sqlite3.connect('/source/core/secretary.db');"
                f"c.executescript({FIXTURE_SQL!r});"
                "c=sqlite3.connect('/source/calendar/calendar.db');"
                "c.execute(\"INSERT INTO events(id,title,start_unix,end_unix,description) VALUES('compose-fixture','Compose event',"
                "unixepoch()+3600,unixepoch()+7200,'')\");c.commit()"
            )
            run("--profile", "tools", "run", "--rm", "-T", "--entrypoint", "python", "snapshot", "-c", fixture)
            # Unassigned historical event must NOT leak to the owner's calendar!
            code, initial_cal = request(base, "/api/calendar", token)
            assert code == 200 and initial_cal["events"] == [], initial_cal
            code, scoped_ev = request(base, "/api/calendar/events", token, {
                "title": "Compose Owned Event",
                "start": "2026-10-28 14:00",
                "end": "2026-10-28 15:00",
            })
            assert code == 201 and scoped_ev["event"]["id"]
            before = request(base, f"/api/emails/{UID}", token)[1]
            code, acc = request(base, "/api/accounts", token, {
                "provider": "imap",
                "display_name": "Compose Secondary",
                "sender": "compose2@example.invalid",
                "imap_host": "imap.example.com",
                "imap_port": 993,
                "imap_password": "compose-secret-password",
            })
            assert code == 201 and acc["has_imap_password"] is True
            code, cfg = request(base, "/api/settings", token, {
                "expected_version": request(base, "/api/settings", token)[1]["version"],
                "timezone": "UTC",
                "sync": {"default_interval_seconds": 240},
            }, method="PATCH")
            assert code == 200 and cfg["timezone"] == "UTC"
            if with_ollama:
                assert states["ollama"] == "ok", states
                assert request(base, f"/api/emails/{UID}/confirm", token, {})[0] == 202
                deadline = time.monotonic() + 150
                while time.monotonic() < deadline:
                    before = request(base, f"/api/emails/{UID}", token)[1]
                    if before["status"] != "drafting":
                        break
                    time.sleep(1)
                assert before["status"] == "draft_ready" and before["draft"]
                print("Compose: scoped draft generated via the host Ollama")
            run("down", "--timeout", "45")
            run("up", "-d", "--wait", "--wait-timeout", "120")
            base = core_url()
            assert request(base, f"/api/emails/{UID}", token)[1] == before
            assert request(base, f"/api/accounts/{acc['id']}", token)[1]["has_imap_password"] is True
            assert request(base, "/api/settings", token)[1]["timezone"] == "UTC"
            code, cal_after = request(base, "/api/calendar?from=2026-10-28&to=2026-10-29", token)
            assert code == 200 and len(cal_after["events"]) == 1 and cal_after["events"][0]["title"] == "Compose Owned Event"
            code, ev_after = request(base, "/api/events", token)
            assert code == 200 and ev_after["durable"] is True and ev_after["schema_version"] == 1
            calendar_check = ("import sqlite3; c=sqlite3.connect('/source/calendar/calendar.db'); "
                              "assert c.execute(\"SELECT title, owner_id FROM events WHERE id='compose-fixture'\").fetchone() == ('Compose event', None)")
            run("--profile", "tools", "run", "--rm", "-T", "--entrypoint", "python", "snapshot", "-c", calendar_check)
            run("--profile", "tools", "run", "--rm", "-T", "snapshot", "backup",
                "--core", "/source/core/secretary.db", "--calendar", "/source/calendar/calendar.db",
                "--destination", "/tmp/fixture-snapshot")
            print("Compose: both named volumes, login session, service readiness and online snapshots verified")
        finally:
            run("down", "--timeout", "45")
            print(f"Fixture-only volumes retained under {project}")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--prefix", default="aisec-smoke")
    cli.add_argument("--with-ollama", action="store_true")
    cli.add_argument("--web-dir", type=Path)
    args = cli.parse_args()
    smoke(args.prefix, args.with_ollama, args.web_dir.resolve() if args.web_dir else None)
