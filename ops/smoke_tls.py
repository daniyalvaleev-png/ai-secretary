"""Isolated local TLS smoke using an explicitly trusted temporary CA."""
import argparse
import base64
import hashlib
import http.cookiejar
from http.server import BaseHTTPRequestHandler, HTTPServer
import ipaddress
import json
from datetime import datetime, timedelta, timezone
import os
from pathlib import Path
import secrets
import shutil
import sqlite3
import ssl
import subprocess
import sys
import tempfile
import threading
import urllib.error
import urllib.request

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID, ExtendedKeyUsageOID
from manage import ROOT
from smoke import available_ports, LOGIN, seed, UID
from file_security import protect


def certificates(root, prefix=""):
    now = datetime.now(timezone.utc)
    ca_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, f"AI Secretary isolated test CA {prefix}".strip())])
    ca = (
        x509.CertificateBuilder()
        .subject_name(name)
        .issuer_name(name)
        .public_key(ca_key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - timedelta(minutes=1))
        .not_valid_after(now + timedelta(days=1))
        .add_extension(x509.BasicConstraints(ca=True, path_length=0), critical=True)
        .add_extension(x509.KeyUsage(False, False, False, False, False, True, True, None, None), critical=True)
        .add_extension(x509.SubjectKeyIdentifier.from_public_key(ca_key.public_key()), critical=False)
        .sign(ca_key, hashes.SHA256())
    )
    leaf_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    leaf = (
        x509.CertificateBuilder()
        .subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "localhost")]))
        .issuer_name(name)
        .public_key(leaf_key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - timedelta(minutes=1))
        .not_valid_after(now + timedelta(days=1))
        .add_extension(
            x509.SubjectAlternativeName([x509.DNSName("localhost"), x509.IPAddress(ipaddress.ip_address("127.0.0.1"))]),
            critical=False,
        )
        .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
        .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(ca_key.public_key()), critical=False)
        .add_extension(x509.SubjectKeyIdentifier.from_public_key(leaf_key.public_key()), critical=False)
        .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
        .sign(ca_key, hashes.SHA256())
    )
    cert, key, authority = (root / f"{prefix}server.pem", root / f"{prefix}server.key", root / f"{prefix}ca.pem")
    cert.write_bytes(leaf.public_bytes(serialization.Encoding.PEM))
    key.touch(mode=0o600)
    protect(key)
    key.write_bytes(leaf_key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    authority.write_bytes(ca.public_bytes(serialization.Encoding.PEM))
    return cert, key, authority


def cert_spki_sha256(cert_path: Path) -> str:
    cert = x509.load_pem_x509_certificate(cert_path.read_bytes())
    spki = cert.public_key().public_bytes(
        serialization.Encoding.DER,
        serialization.PublicFormat.SubjectPublicKeyInfo,
    )
    return base64.b64encode(hashlib.sha256(spki).digest()).decode("ascii")


def exercise(origin, authority, password, expect_proxy=False):
    context = ssl.create_default_context(cafile=str(authority))
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    untrusted = ssl.create_default_context()
    untrusted.minimum_version = ssl.TLSVersion.TLSv1_2
    try:
        urllib.request.urlopen(origin + "/livez", timeout=3, context=untrusted)
    except urllib.error.URLError as error:
        assert isinstance(error.reason, ssl.SSLCertVerificationError)
    else:
        raise AssertionError("untrusted TLS accepted")
    jar = http.cookiejar.CookieJar()
    opener = urllib.request.build_opener(urllib.request.HTTPSHandler(context=context), urllib.request.HTTPCookieProcessor(jar))

    def request(path, data=None, session=None, origin_header=None):
        headers = {"X-Secretary-Web": "1", "Content-Type": "application/json"}
        if session:
            headers["X-Session-Context"] = session
        if origin_header:
            headers["Origin"] = origin_header
        req = urllib.request.Request(origin + path, headers=headers, data=None if data is None else json.dumps(data).encode())
        try:
            with opener.open(req, timeout=45) as response:
                raw = response.read()
                return response.status, json.loads(raw) if raw else None
        except urllib.error.HTTPError as error:
            return error.code, None

    status, body = request("/api/login", {"login": LOGIN, "password": password}, origin_header=origin)
    assert status == 200 and "token" not in body
    session = body["session_context"]
    assert any(c.secure and c.name.startswith("__Host-") and c.has_nonstandard_attr("HttpOnly") for c in jar)
    assert request("/api/me?draft_key=1")[1]["session_context"] == session
    assert request("/api/setup/status")[0] == (403 if expect_proxy else 200)
    if expect_proxy:
        assert request("//api/setup/owner", {}, session, origin)[0] == 403
    assert request("/api/settings", session=session)[0] == 200
    status, events = request("/api/events", session=session)
    assert status == 200
    from time import monotonic
    before = monotonic()
    assert request(f"/api/events?after={events['last_id']}", session=session)[0] == 200
    assert monotonic() - before >= 20
    changed = secrets.token_hex(16)
    status, body = request("/api/security/change-password", {"current_password": password, "new_password": changed}, session, origin)
    assert status == 200 and "token" not in body
    old = session
    session = body["session_context"]
    assert session != old and request("/api/settings", session=old)[0] == 401
    for _ in range(5):
        assert request("/api/logout", {}, session, "https://evil.invalid")[0] == 403
    assert request("/api/logout", {}, session, origin)[0] == 204
    assert request("/api/me")[0] == 401
    print("Verified TLS, HttpOnly cookie bootstrap, CSRF, Outbox and logout")
    return changed


def _start_untrusted_tls(root: Path):
    ucert, ukey, _ = certificates(root, prefix="untrusted-")

    class H(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"ok")

    srv = HTTPServer(("127.0.0.1", 0), H)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(certfile=str(ucert), keyfile=str(ukey))
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    thread = threading.Thread(target=srv.serve_forever, daemon=True)
    thread.start()
    return srv, f"https://127.0.0.1:{srv.server_address[1]}"


def _find_playwright_python() -> list[str]:
    candidates = [[sys.executable]]
    if sys.platform == "win32" and shutil.which("py"):
        candidates.append(["py", "-3.13"])
    for cmd in candidates:
        res = subprocess.run([*cmd, "-c", "import playwright"], capture_output=True)
        if res.returncode == 0:
            return cmd
    raise RuntimeError("Playwright Python environment not found for --browser check")


def smoke(web, compose=False, with_browser=False):
    with tempfile.TemporaryDirectory(prefix="aisec-tls-smoke-") as temporary:
        root = Path(temporary)
        protect(root, directory=True)
        cert, key, authority = certificates(root)
        port = available_ports(None)
        origin = f"https://127.0.0.1:{port}"
        password = secrets.token_hex(16)
        config = root / "fixture.env"
        instance = root / "instance"
        if compose:
            project = "aisec-tls-" + secrets.token_hex(4)
            config.write_text(
                f"OWNER_LOGIN={LOGIN}\nAGENT_API_KEY={secrets.token_hex(32)}\nCALENDAR_API_KEY={secrets.token_hex(32)}\n"
                f"MAIL_CREDENTIALS_KEY={secrets.token_hex(32)}\nPUBLIC_HTTPS_ORIGIN={origin}\nTLS_PORT={port}\n"
                f"TLS_CERT_FILE={cert.as_posix()}\nTLS_KEY_FILE={key.as_posix()}\nWEB_BUILD_DIR={web.resolve().as_posix()}\n",
                encoding="utf8",
            )
            cmd = ["docker", "compose", "--env-file", str(config), "-p", project, "-f", str(ROOT / "compose.yaml"), "-f", str(ROOT / "compose.tls.yaml")]

            def run(*args, **kwargs):
                return subprocess.run([*cmd, *args], check=True, cwd=ROOT, **kwargs)

            run("config", "--quiet")
            run("build")
            try:
                run("run", "--rm", "--no-deps", "-T", "core", "create-user", LOGIN, input=f"{password}\n{password}\n", text=True)
                run("up", "-d", "--wait", "--wait-timeout", "120")
                try:
                    exercise(origin, authority, password, expect_proxy=True)
                except Exception:
                    run("logs", "--tail", "15", "proxy", "core")
                    raise
                core_id = run("ps", "-q", "core", capture_output=True, text=True).stdout.strip()
                bindings = json.loads(subprocess.check_output(["docker", "inspect", core_id], text=True))[0]["HostConfig"]["PortBindings"]
                assert not bindings
                print("Compose TLS proxy sole host publication verified")
            finally:
                run("down", "--timeout", "45")
        else:
            cmd = [sys.executable, str(ROOT / "ops/manage.py"), "--config", str(config), "--instance", str(instance), "--web-dir", str(web.resolve())]

            def run(*args, **kwargs):
                return subprocess.run([*cmd, *args], check=True, cwd=ROOT, **kwargs)

            run("init", LOGIN)
            with config.open("a", encoding="utf8") as stream:
                stream.write(
                    f"\nWEB_PORT={port}\nNATIVE_AGENT_PORT={port+1}\nNATIVE_CALENDAR_PORT={port+2}\n"
                    f"PUBLIC_HTTPS_ORIGIN={origin}\nTLS_CERT_FILE={cert.as_posix()}\n"
                    f"TLS_KEY_FILE={key.as_posix()}\nTLS_CA_FILE={authority.as_posix()}\n"
                )
                if with_browser:
                    stream.write("MULTI_USER_ENABLED=1\n")
            run("owner", input=f"{password}\n{password}\n", text=True)
            second_login = "second-owner"
            second_password = secrets.token_hex(16)
            if with_browser:
                seed(instance / "core/secretary.db")
                conn = sqlite3.connect(instance / "core/secretary.db")
                try:
                    conn.execute(
                        "UPDATE messages SET status='draft_ready', draft='Синтетический черновик для HTTPS проверки.' WHERE id=?",
                        (UID,),
                    )
                    conn.commit()
                finally:
                    conn.close()
                run("add-user", second_login, input=f"{second_password}\n{second_password}\n", text=True)
            untrusted_srv = None
            try:
                run("start")
                current_password = exercise(origin, authority, password)
                if with_browser:
                    untrusted_srv, untrusted_origin = _start_untrusted_tls(root)
                    leaf_spki = cert_spki_sha256(cert)
                    pw_py = _find_playwright_python()
                    browser_env = dict(os.environ, AISEC_TLS_PASS1=current_password, AISEC_TLS_PASS2=second_password)
                    subprocess.run(
                        [
                            *pw_py,
                            str(ROOT / "ops/smoke_tls_browser.py"),
                            "--origin", origin,
                            "--untrusted-origin", untrusted_origin,
                            "--ca-spki", leaf_spki,
                            "--login1", LOGIN,
                            "--login2", second_login,
                            "--uid", str(UID),
                        ],
                        check=True,
                        cwd=ROOT,
                        env=browser_env,
                    )
            except Exception:
                for log in ("core.log", "supervisor.log"):
                    path = instance / log
                    if path.exists():
                        print(log, path.read_text(encoding="utf8", errors="replace")[-3000:])
                raise
            finally:
                if untrusted_srv is not None:
                    untrusted_srv.shutdown()
                    untrusted_srv.server_close()
                run("stop")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--web-dir", type=Path, default=ROOT / ".local/web")
    parser.add_argument("--compose", action="store_true")
    parser.add_argument("--browser", action="store_true")
    args = parser.parse_args()
    smoke(args.web_dir, args.compose, args.browser)
