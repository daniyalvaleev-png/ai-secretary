"""Real Microsoft Edge / Chromium HTTPS browser acceptance check.

Uses Chromium --ignore-certificate-errors-spki-list=<CA-SPKI-SHA256> with
Playwright ignore_https_errors=False so TLS verification remains strictly
enabled (any other untrusted certificate is rejected) while trusting only
the isolated per-run test CA without touching the OS trust store.
"""
import argparse
import os
import sys
from playwright.sync_api import sync_playwright


def run_browser_https(
    origin: str,
    untrusted_origin: str,
    ca_spki_sha256: str,
    login1: str,
    pass1: str,
    login2: str,
    pass2: str,
    uid: int,
) -> None:
    with sync_playwright() as p:
        channel = "msedge" if sys.platform == "win32" else None
        browser = p.chromium.launch(
            channel=channel,
            args=[f"--ignore-certificate-errors-spki-list={ca_spki_sha256}"],
        )
        try:
            # 1. Prove TLS verification is NOT disabled: untrusted cert MUST fail.
            ctx_check = browser.new_context(ignore_https_errors=False)
            try:
                p_check = ctx_check.new_page()
                try:
                    p_check.goto(untrusted_origin + "/livez", timeout=8000)
                except Exception as exc:
                    msg = str(exc)
                    assert "ERR_CERT" in msg or "SSL" in msg or "CERT" in msg, f"unexpected error: {msg}"
                else:
                    raise AssertionError("Edge accepted untrusted TLS certificate!")
            finally:
                ctx_check.close()
            print("Edge HTTPS: untrusted certificate rejected (TLS verification active)")

            # 2. Same-origin HTTPS Flutter Web with HttpOnly cookie & encrypted draft persistence.
            context = browser.new_context(
                ignore_https_errors=False,
                viewport={"width": 390, "height": 760},
            )
            page = context.new_page()
            page.goto(origin)
            assert page.evaluate("() => location.protocol === 'https:' && window.isSecureContext === true")
            page.locator("flt-semantics-placeholder").evaluate("(n) => n.click()", timeout=30000)
            page.get_by_role("textbox").nth(0).click()
            page.keyboard.type(login1)
            page.keyboard.press("Tab")
            page.keyboard.type(pass1)
            with page.expect_response(lambda r: "/api/emails?" in r.url) as listing:
                with page.expect_response(lambda r: r.url.endswith("/api/login")) as login_resp:
                    page.keyboard.press("Enter")
            assert login_resp.value.status == 200 and listing.value.status == 200
            login_json = login_resp.value.json()
            assert "token" not in login_json and login_json.get("session_context")

            # Verify HttpOnly, Secure, SameSite=Strict __Host- cookie and zero secret in JS/localStorage.
            cookies = [c for c in context.cookies() if c["name"].startswith("__Host-aisec-")]
            assert len(cookies) == 1, f"expected 1 __Host- cookie, got {cookies}"
            c = cookies[0]
            assert c["httpOnly"] is True and c["secure"] is True and c["sameSite"] == "Strict", c
            assert page.evaluate("() => document.cookie") == ""
            assert not page.evaluate("() => Object.keys(localStorage).some(k => k.includes('session_token'))")
            print("Edge HTTPS: HttpOnly Secure SameSite=Strict __Host- cookie verified, no Bearer in JS/localStorage")

            # Open email, write draft marker, verify encrypted localStorage ciphertext.
            page.wait_for_timeout(600)
            with page.expect_response(lambda r: r.url.endswith(f"/api/emails/{uid}")) as detail:
                page.mouse.click(140, 205)
            assert detail.value.status == 200
            marker = "https-edge-encrypted-draft-marker"
            editor = page.get_by_role("textbox").last
            editor.click()
            page.keyboard.press("End")
            page.keyboard.type(marker)
            page.wait_for_function(
                "() => Object.keys(localStorage).some(k => k.includes('protected_draft|'))",
                timeout=10000,
            )
            assert page.evaluate(
                "(m) => Object.keys(localStorage).filter(k => k.includes('protected_draft|')).every(k => !localStorage.getItem(k).includes(m))",
                marker,
            )
            page.wait_for_timeout(800)

            # 3. Real page reload: cookie bootstrap (GET /api/me?draft_key=1) restores session WITHOUT re-login!
            with page.expect_response(lambda r: "/api/emails?" in r.url) as reload_listing:
                with page.expect_response(lambda r: "/api/me?draft_key=1" in r.url) as me_resp:
                    page.reload()
            assert me_resp.value.status == 200 and reload_listing.value.status == 200
            page.locator("flt-semantics-placeholder").evaluate("(n) => n.click()", timeout=30000)
            page.wait_for_timeout(600)
            with page.expect_response(lambda r: r.url.endswith(f"/api/emails/{uid}")) as detail2:
                page.mouse.click(140, 205)
            assert detail2.value.status == 200
            editor2 = page.get_by_role("textbox").last
            editor2.scroll_into_view_if_needed()
            editor2.click()
            page.wait_for_function(
                """(marker) => {
                    let el = document.activeElement;
                    while (el?.shadowRoot?.activeElement) el = el.shadowRoot.activeElement;
                    return (el?.value || el?.textContent || "").includes(marker);
                }""",
                arg=marker,
                timeout=10000,
            )
            print("Edge HTTPS: reload bootstrapped HttpOnly cookie session & restored encrypted local draft")

            # 4. Multi-tab owner switch isolation:
            # Tab 2 logs in as owner 2 via HTTPS Web -> Tab 1's old X-Session-Context must get 401!
            tab2 = context.new_page()
            tab2.goto(origin)
            resp2 = tab2.evaluate(
                """async ({login, password}) => {
                    const r = await fetch('/api/login', {
                        method: 'POST',
                        headers: {'Content-Type': 'application/json', 'X-Secretary-Web': '1'},
                        body: JSON.stringify({login, password})
                    });
                    return {status: r.status, body: await r.json()};
                }""",
                {"login": login2, "password": pass2},
            )
            assert resp2["status"] == 200 and resp2["body"].get("login") == login2
            ctx2 = resp2["body"]["session_context"]

            # Tab 1's active Outbox stream is revoked immediately on Tab 2 login ->
            # Tab 1 receives 401 and automatically returns to LoginScreen, and any
            # stale X-Session-Context fetch is rejected with 401.
            old_ctx = login_json["session_context"]
            stale_status = tab2.evaluate(
                """async (ctx) => {
                    const r = await fetch('/api/settings', {
                        headers: {'X-Secretary-Web': '1', 'X-Session-Context': ctx}
                    });
                    return r.status;
                }""",
                old_ctx,
            )
            assert stale_status == 401, f"expected 401 for stale tab context, got {stale_status}"
            page.get_by_role("button", name="Войти").wait_for(timeout=15000)
            print("Edge HTTPS: multi-tab owner switch rejected stale tab context with 401 & evicted Tab 1 to LoginScreen")

            # 5. Logout clears HttpOnly cookie; subsequent GET /api/me returns 401.
            out_status = tab2.evaluate(
                """async (ctx) => {
                    const r = await fetch('/api/logout', {
                        method: 'POST',
                        headers: {'Content-Type': 'application/json', 'X-Secretary-Web': '1', 'X-Session-Context': ctx},
                        body: '{}'
                    });
                    return r.status;
                }""",
                ctx2,
            )
            assert out_status == 204
            me_after = tab2.evaluate(
                """async () => {
                    const r = await fetch('/api/me', {headers: {'X-Secretary-Web': '1'}});
                    return r.status;
                }"""
            )
            assert me_after == 401
            rem_cookies = [c for c in context.cookies() if c["name"].startswith("__Host-aisec-") and c["value"]]
            assert not rem_cookies, f"cookie survived logout: {rem_cookies}"
            print("Edge HTTPS: logout cleared HttpOnly cookie and revoked server session")
            context.close()
        finally:
            browser.close()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--origin", required=True)
    parser.add_argument("--untrusted-origin", required=True)
    parser.add_argument("--ca-spki", required=True)
    parser.add_argument("--login1", required=True)
    parser.add_argument("--login2", required=True)
    parser.add_argument("--uid", type=int, required=True)
    args = parser.parse_args()
    run_browser_https(
        args.origin,
        args.untrusted_origin,
        args.ca_spki,
        args.login1,
        os.environ["AISEC_TLS_PASS1"],
        args.login2,
        os.environ["AISEC_TLS_PASS2"],
        args.uid,
    )


if __name__ == "__main__":
    main()
