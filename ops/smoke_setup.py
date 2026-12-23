"""Exercise first-owner registration against a disposable native Core in Edge."""
import secrets
import subprocess
import sys
import tempfile
from pathlib import Path

from playwright.sync_api import sync_playwright

from manage import ROOT
from smoke import LOGIN, available_ports, request


def smoke(web):
    port = available_ports(None)
    base = f"http://127.0.0.1:{port}"
    with tempfile.TemporaryDirectory(prefix="aisec-first-run-") as temp:
        root = Path(temp)
        config = root / ".env"
        command = [sys.executable, str(ROOT / "ops/manage.py"), "--instance", str(root / "instance"),
                   "--config", str(config), "--web-dir", str(web.resolve())]

        def run(action, *args):
            subprocess.run([*command, action, *args], check=True, cwd=ROOT)

        run("init", LOGIN)
        with config.open("a", encoding="utf8") as stream:
            stream.write(f"\nWEB_PORT={port}\nNATIVE_AGENT_PORT={port+1}\nNATIVE_CALENDAR_PORT={port+2}\n")
        try:
            run("start")
            assert request(base, "/api/setup/status")[1]["initialized"] is False
            assert request(base, "/readyz")[0] == 503
            previous_code = (root / "instance/setup.code").read_text().strip()
            run("stop")
            run("start")
            assert request(base, "/api/setup/status")[1]["initialized"] is False
            assert (root / "instance/setup.code").read_text().strip() != previous_code
            assert request(base, "/api/setup/owner", data={"login": LOGIN, "password": secrets.token_hex(16), "setup_code": previous_code})[0] == 403
            with sync_playwright() as pw:
                browser = pw.chromium.launch(channel="msedge" if sys.platform == "win32" else None)
                try:
                    page = browser.new_page(viewport={"width": 1280, "height": 800})
                    errors = []
                    page.on("pageerror", lambda error: errors.append(type(error).__name__))
                    assert page.goto(base).status == 200
                    page.locator("flt-semantics-placeholder").evaluate("(node) => node.click()", timeout=60000)
                    button = page.get_by_role("button", name="Первый запуск? Создать владельца", exact=True)
                    button.click()
                    submit = page.get_by_role("button", name="Создать владельца", exact=True)
                    submit.wait_for()
                    password = secrets.token_hex(16)
                    for label, value in (("Логин", LOGIN), ("Пароль", password), ("Повторите пароль", password), ("Код настройки / Setup code", (root / "instance/setup.code").read_text().strip())):
                        page.get_by_role("textbox", name=label, exact=True).click()
                        page.keyboard.type(value)
                    with page.expect_response(lambda r: r.url.endswith("/api/setup/owner")) as created:
                        submit.click()
                    assert created.value.status == 201
                    page.get_by_text("1. Профиль", exact=False).first.wait_for()
                    assert not page.evaluate("Object.keys(localStorage).some(k => k.endsWith('session_token'))")
                    assert request(base, "/readyz")[0] == 200
                    assert not errors
                finally:
                    browser.close()
            run("stop")
            run("start")
            assert request(base, "/api/setup/status")[1]["initialized"] is True
            assert request(base, "/api/login", data={"login": LOGIN, "password": password})[0] == 200
            print("Fresh native setup, onboarding, web storage, restart and login PASS")
        finally:
            run("stop")


if __name__ == "__main__":
    smoke(Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / ".local/web")
