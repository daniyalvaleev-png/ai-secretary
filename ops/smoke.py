"""End-to-end smoke with existing local Ollama, synthetic mail and no external transports."""
import argparse
from contextlib import ExitStack, closing
import json
from pathlib import Path
import secrets
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

from manage import ROOT

LOGIN = "smoke-owner"
UID = 8801


def request(base, path, token=None, data=None):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    req = urllib.request.Request(base + path, headers=headers, data=None if data is None else json.dumps(data).encode())
    try:
        with urllib.request.urlopen(req, timeout=8) as response:
            return response.status, json.load(response)
    except urllib.error.HTTPError as exc:
        return exc.code, None


FIXTURE_SQL = f"""
INSERT INTO mail_accounts(id,owner_id,provider,account_key,sender_address)
 SELECT 1,id,'fixture','known-mailbox','sender@example.invalid' FROM users WHERE login='{LOGIN}';
INSERT INTO mailbox_epochs(owner_id,account_id,folder,uidvalidity)
 SELECT owner_id,id,'INBOX',12 FROM mail_accounts WHERE id=1;
INSERT INTO messages(id,owner_id,account_id,folder,uidvalidity,uid,from_addr,subject,body,received_at,urgency)
 SELECT {UID},owner_id,id,'INBOX',12,41,'fixture@example.invalid','Тестовая встреча',
 'Привет! Созвонимся завтра в 15:00?',unixepoch(),'высокая' FROM mail_accounts WHERE id=1;
"""


def seed(path):
    with closing(sqlite3.connect(path)) as db:
        db.executescript(FIXTURE_SQL)


def available_ports(explicit):
    # Docker Desktop can reserve ranges on Windows without a visible listener.
    for _ in range(1 if explicit else 30):
        with ExitStack() as stack:
            core = stack.enter_context(closing(socket.socket()))
            try:
                core.bind(("127.0.0.1", explicit or 0))
                base = core.getsockname()[1]
                if base > 65533:
                    continue
                for port in (base + 1, base + 2):
                    stack.enter_context(closing(socket.socket())).bind(("127.0.0.1", port))
            except OSError:
                continue
            return base
    raise RuntimeError("No available consecutive local test ports")


def browser(base, password, evidence):
    from playwright.sync_api import sync_playwright
    with sync_playwright() as playwright:
        channel = "msedge" if sys.platform == "win32" else None
        engine = playwright.chromium.launch(channel=channel)
        try:
            page = engine.new_page(viewport={"width": 390, "height": 760})
            page.goto(base)
            page.locator("flt-semantics-placeholder").evaluate("(node) => node.click()", timeout=30000)
            page.get_by_role("textbox").nth(0).click()
            page.keyboard.type(LOGIN)
            page.keyboard.press("Tab")
            page.keyboard.type(password)
            with page.expect_response(lambda res: "/api/emails?" in res.url) as listing:
                with page.expect_response(lambda res: res.url.endswith("/api/login")) as login:
                    page.keyboard.press("Enter")
            assert login.value.status == 200 and listing.value.status == 200
            assert any(email["uid"] == UID for email in listing.value.json())
            page.wait_for_timeout(600)
            if evidence:
                page.screenshot(path=evidence / "mailbox.png")
            # The CanvasKit card draws its contents on the canvas at this fixed viewport.
            with page.expect_response(lambda res: res.url.endswith(f"/api/emails/{UID}")) as detail:
                page.mouse.click(140, 205)
            assert detail.value.status == 200
            page.get_by_role("button", name="Отправить", exact=True).first.click()
            cancel = page.get_by_role("button", name="Отмена", exact=True)
            cancel.wait_for()
            if evidence:
                page.screenshot(path=evidence / "preview.png")
            cancel.click()
            cancel.wait_for(state="hidden")
            assert request(base, f"/api/emails/{UID}")[0] == 401
            print("Browser: login, mailbox, card, client preview and cancel")
        finally:
            engine.close()


def smoke(with_browser, web_dir, port, evidence=None):
    port = available_ports(port)
    base = f"http://127.0.0.1:{port}"
    with tempfile.TemporaryDirectory(prefix="secretary-smoke-", ignore_cleanup_errors=True) as temp:
        root = Path(temp)
        config = root / ".env"
        instance = root / "instance"
        command = [sys.executable, str(ROOT / "ops/manage.py"), "--config", str(config),
                   "--instance", str(instance), "--web-dir", str(web_dir)]
        def run(*args, **kw):
            subprocess.run([*command, *args], check=True, cwd=ROOT, **kw)
        run("init", LOGIN)
        with config.open("a", encoding="utf8") as output:
            output.write(f"\nWEB_PORT={port}\nNATIVE_AGENT_PORT={port+1}\nNATIVE_CALENDAR_PORT={port+2}\n")
        password = secrets.token_hex(16)
        run("owner", input=f"{password}\n{password}\n", text=True)
        seed(instance / "core/secretary.db")
        try:
            run("start")
            for _ in range(40):
                code, status = request(base, "/api/status")
                if code == 200 and all(status[k] == "ok" for k in ("agent", "ollama")):
                    break
                time.sleep(1)
            else:
                raise RuntimeError("Fixture dependencies unavailable")
            assert all(status[k] == "blocked" for k in ("imap", "smtp", "gmail", "telegram", "calendar"))
            assert request(base, "/api/emails")[0] == 401
            code, auth = request(base, "/api/login", data={"login": LOGIN, "password": password})
            assert code == 200
            token = auth["token"]
            assert request(base, "/api/emails", token)[1][0]["uid"] == UID
            path = f"/api/emails/{UID}"
            assert request(base, path, token)[1]["subject"] == "Тестовая встреча"
            assert request(base, path + "/confirm", token, {})[0] == 202
            for _ in range(290):
                _, mail = request(base, path, token)
                if mail["status"] != "drafting":
                    break
                time.sleep(1)
            assert mail["status"] == "draft_ready" and mail["draft"]
            _, preview = request(base, path + "/preview", token)
            assert preview["message_id"] == UID and preview["draft"] == mail["draft"]
            assert preview["from"] == "sender@example.invalid"
            assert request(base, path + "/calendar", token, {})[0] == 503
            assert request(base, "/api/calendar", token)[0] == 503
            assert request(base, "/api/events", token)[0] == 503
            assert request(base, path + "/send", token, {"preview_token": preview["preview_token"]})[0] == 503
            if with_browser:
                browser(base, password, evidence)
                assert request(base,path,token)[1]["status"]=="draft_ready"
            run("stop")
            run("start")
            assert request(base, path, token)[1]["draft"] == mail["draft"]
            assert request(base, "/api/calendar", token)[0] == 503
            print("API: scoped draft and session persisted across restart. External delivery and shared calendar blocked.")
        except Exception:
            for name in ("supervisor", "core", "agent", "calendar"):
                log = instance / (name + ".log")
                if log.exists():
                    print(name, "\n".join(log.read_text(encoding="utf8", errors="replace").splitlines()[-8:]))
            raise
        finally:
            run("stop")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--browser", action="store_true")
    cli.add_argument("--web-dir", type=Path, default=ROOT / ".local/web")
    cli.add_argument("--port", type=int)
    cli.add_argument("--evidence", type=Path)
    args = cli.parse_args()
    if args.evidence:
        args.evidence.mkdir(parents=True,exist_ok=True)
    smoke(args.browser, args.web_dir, args.port, args.evidence)
