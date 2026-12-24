"""Independent durable queue acceptance, with a forced Core-process crash on fixture data."""
import argparse
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import secrets
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
from types import SimpleNamespace

from manage import ROOT, binaries, build_web, instance_env, run, venv_python
from smoke import available_ports, request, seed, UID, LOGIN
from verify_isolation import verify_migrations_and_backup_restore, verify_docker_network_isolation


def verify_core_crash():
    """Kill the actual Core binary after it claims a draft; same DB must resume it."""
    with tempfile.TemporaryDirectory(prefix="aisec-durable-crash-", ignore_cleanup_errors=True) as tmp:
        root = Path(tmp)
        instance = root / "instance"
        data = instance / "core"
        data.mkdir(parents=True)
        config = root / "fixture.env"
        port = available_ports(None)
        login = LOGIN
        password = secrets.token_hex(16)
        config.write_text(
            f"OWNER_LOGIN={login}\nAGENT_API_KEY={secrets.token_hex(32)}\n"
            f"CALENDAR_API_KEY={secrets.token_hex(32)}\n"
            f"WEB_PORT={port}\nNATIVE_AGENT_PORT={port+1}\nNATIVE_CALENDAR_PORT={port+2}\n"
            "MAIL_SYNC_ENABLED=0\nMAIL_SEND_ENABLED=0\nMULTI_USER_ENABLED=1\nCALENDAR_BACKEND=sqlite\n",
            encoding="utf8",
        )
        args = SimpleNamespace(config=config, instance=instance, web_dir=ROOT / ".local/web")
        stopped = root / "stop"
        env = instance_env(args, stopped)
        core = binaries(instance)["core"]
        run(["go", "build", "-trimpath", "-o", str(core), "."], ROOT / "go-gateway")
        run([str(core), "create-user", login], data, env=env, input=f"{password}\n{password}\n", text=True)
        dbpath = data / "secretary.db"
        seed(dbpath)
        isolated_users = [(name, secrets.token_hex(16)) for name in ("other-owner-a", "other-owner-b")]
        for name, passwd in isolated_users:
            run([str(core), "create-user", name], data, env=dict(env, OWNER_LOGIN=name),
                input=f"{passwd}\n{passwd}\n", text=True)
        first_started = threading.Event()
        release_first = threading.Event()
        lock = threading.Lock()
        calls = 0

        class Agent(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                nonlocal calls
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                with lock:
                    calls += 1
                    attempt = calls
                if attempt == 1:
                    first_started.set()
                    release_first.wait(60)
                response = json.dumps({"uid": body["uid"], "draft": "Синтетический черновик восстановлен.", "attempts": 1, "problems": "", "calendar_note": ""}).encode()
                try:
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(response)))
                    self.end_headers()
                    self.wfile.write(response)
                except (BrokenPipeError, ConnectionResetError):
                    pass

        agent = ThreadingHTTPServer(("127.0.0.1", 0), Agent)
        env["AGENT_URL"] = f"http://127.0.0.1:{agent.server_address[1]}"
        worker = threading.Thread(target=agent.serve_forever, daemon=True)
        worker.start()
        base = f"http://127.0.0.1:{port}"
        process = None

        def start_core(log):
            child = subprocess.Popen([str(core)], cwd=data, env=env, stdout=log, stderr=log,
                                     creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0)
            for _ in range(100):
                if child.poll() is not None:
                    raise RuntimeError("fixture Core exited during startup")
                try:
                    if request(base, "/livez")[0] == 200:
                        return child
                except OSError:
                    pass
                time.sleep(0.1)
            child.kill()
            child.wait()
            raise RuntimeError("fixture Core startup timed out")

        try:
            with (root / "core.log").open("wb") as log:
                process = start_core(log)
                code, auth = request(base, "/api/login", data={"login": login, "password": password})
                assert code == 200
                token = auth["token"]
                isolated_tokens = []
                for name, passwd in isolated_users:
                    code, auth = request(base, "/api/login", data={"login": name, "password": passwd})
                    assert code == 200
                    isolated_tokens.append(auth["token"])
                primary = request(base, "/api/sessions", token)[1]["sessions"]
                assert len(primary) == 1 and primary[0]["current"]
                assert request(base, "/api/backup/status", token)[1]["messages_count"] == 1
                assert len(request(base, "/api/backup/export", token)[1]["accounts"]) == 1
                for (name, _), other in zip(isolated_users, isolated_tokens, strict=True):
                    code, export = request(base, "/api/backup/export", other)
                    assert code == 200 and export["owner"] == name and not export["accounts"]
                    assert export["secrets_included"] is False and token not in json.dumps(export)
                    code, counts = request(base, "/api/backup/status", other)
                    assert code == 200 and counts["schema_version"] == 10
                    assert counts["messages_count"] == counts["accounts_active"] == 0
                    assert request(base, f"/api/sessions/{primary[0]['id']}", other, method="DELETE")[0] == 404
                    assert request(base, "/api/accounts/1/purge", other, {"confirm": True})[0] == 404
                    assert request(base, f"/api/emails/{UID}/reconcile", other,
                                   {"resolution": "sent", "expected_revision": 1})[0] == 404
                for path in ("/api/backup/export", "/api/backup/status", "/api/sessions"):
                    assert request(base, path)[0] == 401
                print("Three-owner sessions, backup metadata, purge and reconciliation isolation PASS")
                before = request(base, "/api/events", token)[1]["last_id"]
                assert request(base, f"/api/emails/{UID}/confirm", token, {})[0] == 202
                assert first_started.wait(10), "draft job did not enter Agent"
                with closing(sqlite3.connect(dbpath)) as db:
                    job_id, status, attempts = db.execute("SELECT id,status,attempts FROM durable_jobs WHERE kind='draft'").fetchone()
                    assert (status, attempts) == ("running", 1)
                # Forced termination, not graceful shutdown. No database or working process is targeted.
                process.kill()
                process.wait(timeout=10)
                release_first.set()
                process = start_core(log)
                for _ in range(200):
                    code, job = request(base, f"/api/jobs/{job_id}", token)
                    if code == 200 and job["job"]["status"] == "completed":
                        assert job["job"]["attempts"] == 2 and len(job["attempts"]) == 2
                        break
                    time.sleep(0.25)
                else:
                    raise AssertionError("expired lease did not resume after forced Core termination")
                assert request(base, f"/api/emails/{UID}", token)[1]["status"] == "draft_ready"
                code, events = request(base, f"/api/events?after={before}", token)
                assert code == 200 and events["durable"] and any(e["type"] == "message.draft_ready" for e in events["events"])
                assert request(base, "/api/events/ack", token, {"after": events["last_id"]})[0] == 204
                for other_token in isolated_tokens:
                    assert request(base, f"/api/emails/{UID}", other_token)[0] == 404
                    assert request(base, f"/api/jobs/{job_id}", other_token)[0] == 404
                    code, foreign_events = request(base, "/api/events", other_token)
                    assert code == 200, f"foreign event stream status={code}"
                    assert foreign_events["last_id"] == 0 and foreign_events["events"] == [], "unexpected events for an empty fixture owner"
                with closing(sqlite3.connect(dbpath)) as db:
                    assert db.execute("SELECT count(*) FROM users").fetchone() == (3,)
                    assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
                    assert db.execute("PRAGMA foreign_key_check").fetchall() == []
                    assert db.execute("PRAGMA journal_mode").fetchone() == ("wal",)
                    assert db.execute("SELECT count(*) FROM durable_jobs WHERE kind='draft'").fetchone() == (1,)
                stopped.write_text("stop", encoding="utf8")
                assert process.wait(timeout=30) == 0
                process = None
                print("Forced Core kill/restart: lease reclaimed, one durable job, two attempts, outbox replay/ACK, three native owners isolated, WAL/integrity OK.")
        finally:
            if process is not None and process.poll() is None:
                process.kill()
                process.wait()
            release_first.set()
            agent.shutdown()
            agent.server_close()
            worker.join(timeout=3)


def verify_race():
    if os.name != "nt":
        for module in ("go-gateway", "calendar-mcp"):
            run(["go", "test", "-race", "-timeout=30m", "-count=1", "./..."], ROOT / module)
        return
    # Prefer the already cached Linux toolchain and module archives.
    cache = Path(subprocess.check_output(["go", "env", "GOMODCACHE"], text=True).strip())
    version = subprocess.check_output(["go", "env", "GOVERSION"], cwd=ROOT / "go-gateway", text=True).strip()
    tc = cache / f"golang.org/toolchain@v0.0.1-{version}.linux-amd64"
    common = ["docker", "run", "--rm", "--mount", f"type=bind,source={ROOT},target=/repo,readonly",
              "--mount", "type=volume,source=aisec-go-race-cache,target=/root/.cache/go-build"]
    image = "golang:1.27.4-bookworm"
    command = "for component in go-gateway calendar-mcp; do cd /repo/$component; go test -race -timeout=30m -count=1 ./...; done"
    if tc.is_dir() and (cache / "cache/download").is_dir():
        common += ["--mount", f"type=bind,source={cache / 'cache/download'},target=/proxy,readonly",
                   "--mount", f"type=bind,source={tc},target=/toolchain,readonly", "-e", "GOPROXY=file:///proxy",
                   "-e", "GOSUMDB=off", "-e", "GOTOOLCHAIN=local", "-e", "GOROOT=/toolchain"]
        command = "export PATH=/toolchain/bin:$PATH; go version; " + command
    run([*common, image, "bash", "-ec", command])


def verify_vulnerabilities():
    suffix = ".exe" if os.name == "nt" else ""
    scanner = shutil.which("govulncheck") or ROOT / ".local/scanbin" / ("govulncheck" + suffix)
    for module in ("go-gateway", "calendar-mcp"):
        run([str(scanner), "./..."], ROOT / module)
    audit = shutil.which("pip-audit")
    if audit:
        command = [audit]
    else:
        audit_python = ROOT / ".local/scanenv" / ("Scripts/python.exe" if os.name == "nt" else "bin/python")
        command = [str(audit_python), "-m", "pip_audit"]
    site = subprocess.check_output([str(venv_python()), "-c", "import sysconfig; print(sysconfig.get_paths()['purelib'])"], text=True).strip()
    run([*command, "--path", site, "--desc", "on"])
    run([str(venv_python()), "-c", "import importlib.util; assert importlib.util.find_spec('orjson') is None"])


def verify(full=False):
    failures = []
    def check(name, action):
        print(f"[v0.4.0] {name}", flush=True)
        try:
            action()
        except Exception as exc:
            failures.append(name)
            print(f"[v0.4.0] FAILED {name}: {type(exc).__name__}", flush=True)

    check("doctor", lambda: run([sys.executable, str(ROOT / "ops/manage.py"), "doctor"]))
    check("automated suites", lambda: run([sys.executable, str(ROOT / "ops/manage.py"), "test"]))
    for module in ("go-gateway", "calendar-mcp"):
        check(f"{module} go vet", lambda module=module: run(["go", "vet", "./..."], ROOT / module))
    check("migration + backup restore", verify_migrations_and_backup_restore)
    check("forced Core crash + recovery", verify_core_crash)
    check("dependency audits", verify_vulnerabilities)
    check("protected backup",lambda:run([str(venv_python()),"-m","unittest","discover","-s","ops","-p","test_protected_backup.py","-v"]))
    if full:
        from file_security import require_space
        require_space(ROOT,5*1024**3)
        check("Flutter Web build", lambda: build_web(SimpleNamespace(web_dir=ROOT / ".local/web")))
        check("first owner setup + restart", lambda: run([sys.executable, str(ROOT / "ops/smoke_setup.py")]))
        check("native + Edge + local Ollama", lambda: run([sys.executable, str(ROOT / "ops/smoke.py"), "--browser", "--evidence", str(ROOT / ".local/evidence-v040")]))
        check("Compose + local Ollama", lambda: run([sys.executable, str(ROOT / "ops/compose_smoke.py"), "--prefix", "aisec-v040", "--with-ollama"]))
        check("Compose security boundaries + Linux Agent", verify_docker_network_isolation)
        check("native TLS + Edge HTTPS",lambda:run([str(venv_python()),str(ROOT/"ops/smoke_tls.py"),"--browser"]))
        check("Compose TLS",lambda:run([str(venv_python()),str(ROOT/"ops/smoke_tls.py"),"--compose"]))
        check("Go race detector", verify_race)
    if failures:
        raise SystemExit("Failed checks: " + ", ".join(failures))
    print("[v0.4.0] ALL REQUESTED DURABLE VERIFICATION CHECKS PASSED")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--full", action="store_true")
    verify(parser.parse_args().full)
