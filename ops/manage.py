"""Manage a single local AI Secretary instance, its snapshots and checks."""
import argparse
from contextlib import ExitStack
from datetime import datetime
import os
from pathlib import Path
import secrets
import hashlib
import csv
import ssl
from file_security import protect, require_space
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

from snapshot import transfer

ROOT = Path(__file__).resolve().parents[1]
WINDOWS = os.name == "nt"
MODULES = {"core": "go-gateway", "calendar": "calendar-mcp"}
ROOT_SETTINGS = ROOT / ".env"


def run(args, directory=ROOT, **kwargs):
    binary = shutil.which(str(args[0])) or str(args[0])
    if WINDOWS and binary.lower().endswith((".bat", ".cmd")):
        args = ["cmd.exe", "/d", "/c", binary, *args[1:]]
    else:
        args = [binary, *args[1:]]
    return subprocess.run(args, cwd=directory, check=True, **kwargs)


def settings(file):
    result = {}
    if file.exists():
        for line in file.read_text(encoding="utf-8-sig").splitlines():
            if line.strip() and not line.lstrip().startswith("#"):
                key, sep, value = line.partition("=")
                if not sep or not key.strip().replace("_", "").isalnum():
                    raise ValueError("Invalid configuration line (expected KEY=value)")
                value = value.strip()
                if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
                    value = value[1:-1]
                result[key.strip()] = value
    return result


def instance_env(args, stopped):
    conf = settings(args.config)
    for key in ("OWNER_LOGIN", "AGENT_API_KEY", "CALENDAR_API_KEY"):
        if not conf.get(key):
            raise ValueError(f"{key} is required in the local configuration")
    for key in ("WEB_PORT", "NATIVE_AGENT_PORT", "NATIVE_CALENDAR_PORT"):
        port = int(conf.get(key, {"WEB_PORT": "8080", "NATIVE_AGENT_PORT": "8090", "NATIVE_CALENDAR_PORT": "8095"}[key]))
        if not 1024 <= port <= 65535:
            raise ValueError(f"{key} must be in 1024..65535")
        conf[key] = str(port)
    # Never inherit old provider credentials or listener settings from the shell.
    system = {
        "PATH", "SYSTEMROOT", "WINDIR", "COMSPEC", "PATHEXT", "TEMP", "TMP", "TMPDIR",
        "USERPROFILE", "LOCALAPPDATA", "APPDATA", "HOME", "LANG", "LC_ALL",
        "PROGRAMFILES", "PROGRAMFILES(X86)", "PROGRAMDATA",
    }
    env = {k: v for k, v in os.environ.items() if k.upper() in system}
    env.update(conf)
    env.pop("SECRETARY_CONTAINER", None)
    env.update(
        SECRETARY_MANAGED="1", SECRETARY_STOP_FILE=str(stopped), PYTHONUTF8="1",
        API_ADDR="127.0.0.1:" + conf["WEB_PORT"],
        AGENT_URL="http://127.0.0.1:" + conf["NATIVE_AGENT_PORT"],
        CALENDAR_ADDR="127.0.0.1:" + conf["NATIVE_CALENDAR_PORT"],
        CALENDAR_URL="http://127.0.0.1:" + conf["NATIVE_CALENDAR_PORT"] + "/mcp",
        CALENDAR_DB="calendar.db", WEB_ROOT=str(args.web_dir),
    )
    return env


def venv_python():
    return ROOT / ".local" / "venv-v040" / ("Scripts/python.exe" if WINDOWS else "bin/python")


def binaries(instance):
    suffix = ".exe" if WINDOWS else ""
    return {label: instance / (label + suffix) for label in MODULES}


def build(args):
    require_space(ROOT, 512 * 1024**2)
    for label, binary in binaries(args.instance).items():
        run(["go", "build", "-trimpath", "-o", str(binary), "."], ROOT / MODULES[label])


def flutter_packages():
    result = subprocess.run(
        ([shutil.which("cmd.exe"), "/d", "/c"] if WINDOWS else []) +
        [shutil.which("flutter") or "flutter", "--no-version-check", "pub", "get", "--offline", "--enforce-lockfile"],
        cwd=ROOT / "app", capture_output=True, text=True, errors="replace",
    )
    if result.returncode:
        output = result.stdout + result.stderr
        packages = ROOT / "app/.dart_tool/package_config.json"
        if not (WINDOWS and "requires symlink support" in output and packages.is_file()):
            run(["flutter", "--no-version-check", "pub", "get", "--enforce-lockfile"], ROOT / "app")
            return
        print("Windows symlinks unavailable; using resolved packages for Web and widget checks.")


def build_web(args):
    require_space(ROOT, 1024**3)
    flutter_packages()
    run(["flutter", "--no-version-check", "build", "web", "--no-pub", "--no-web-resources-cdn",
         "--dart-define=API_URL=", "--output", str(args.web_dir)], ROOT / "app")


def supervise(args):
    lock = args.instance / "supervisor.pid"
    stopped = args.instance / "stop"
    env = instance_env(args, stopped)
    # Only a new native instance may expose the local first-owner flow.
    env.pop("LOCAL_OWNER_SETUP", None)
    if (args.instance / "setup.pending").is_file():
        code = (args.instance / "setup.code").read_text(encoding="ascii").strip()
        env["LOCAL_OWNER_SETUP"] = "1"
        env["LOCAL_SETUP_HASH"] = hashlib.sha256(code.encode()).hexdigest()
        env["LOCAL_SETUP_EXPIRES"] = str(int(time.time()) + 900)
    configs = {name: (args.instance / name, [str(path)]) for name, path in binaries(args.instance).items()}
    configs["agent"] = (
        ROOT / "agent", [str(venv_python()), str(ROOT / "ops" / "agent_runner.py")]
    )
    env["PYTHONPATH"] = str(ROOT / "agent")
    legacy_credentials = {"BOT_EMAIL", "BOT_APP_PASSWORD", "TELEGRAM_BOT_TOKEN", "TELEGRAM_CHAT_ID"}
    service_envs = {}
    for name in configs:
        excluded = legacy_credentials | ({"LOCAL_SETUP_HASH", "LOCAL_SETUP_EXPIRES", "LOCAL_OWNER_SETUP", "MAIL_KEYRING_FILE", "TLS_CERT_FILE", "TLS_KEY_FILE", "TLS_CA_FILE", "PUBLIC_HTTPS_ORIGIN", "TRUSTED_PROXY_IP"} if name != "core" else set()) | ({"AGENT_API_KEY", "MAIL_CREDENTIALS_KEY"} if name == "calendar"
                                         else ({"CALENDAR_API_KEY", "CALENDAR_URL", "MAIL_CREDENTIALS_KEY"} if name == "agent"
                                               else set()))
        service_envs[name] = {key: value for key, value in env.items() if key not in excluded}
    for cwd, command in configs.values():
        if not Path(command[0]).is_file():
            raise FileNotFoundError("Run setup and build before starting the supervisor")
    with lock.open("x", encoding="ascii") as marker:
        marker.write(str(os.getpid()))
    children = {}
    try:
        stopped.unlink(missing_ok=True)
        with ExitStack() as stack:
            logs = {name: stack.enter_context(
                (args.instance / f"{name}.log").open("ab", buffering=0)
            ) for name in configs}
            try:
                while not stopped.exists():
                    for name, (cwd, command) in configs.items():
                        process = children.get(name)
                        if process is not None and process.poll() is None:
                            continue
                        if process is not None:
                            logs[name].write(f"Supervisor: restarting after exit {process.returncode}\n".encode())
                        children[name] = subprocess.Popen(
                            command, cwd=cwd, env=service_envs[name], stdin=subprocess.DEVNULL,
                            stdout=logs[name], stderr=subprocess.STDOUT,
                        )
                    if (args.instance / "setup.pending").is_file() and reachable(args, "/readyz"):
                        (args.instance / "setup.pending").unlink(missing_ok=True)
                        (args.instance / "setup.code").unlink(missing_ok=True)
                    time.sleep(2)
            finally:
                stopped.touch()
                deadline = time.monotonic() + 45
                for name, process in children.items():
                    try:
                        process.wait(timeout=max(0, deadline - time.monotonic()))
                    except subprocess.TimeoutExpired:
                        logs[name].write(b"Supervisor: force stop after shutdown deadline\n")
                        process.kill()
                        process.wait()
    finally:
        lock.unlink()


def fresh_instance(args):
    return (settings(args.config).get("MULTI_USER_ENABLED") != "1"
            and all(not any((args.instance / label).iterdir()) for label in MODULES))


def write_setup_code(path):
    # Restrict the generated file before writing the secret. Inherit no shared ACL.
    if not path.exists():
        fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        os.close(fd)
    if WINDOWS:
        identity = subprocess.check_output(["whoami", "/user", "/fo", "csv", "/nh"], text=True)
        sid = next(csv.reader(identity.splitlines()))[1]
        subprocess.run(["icacls", str(path), "/inheritance:r", "/grant:r", f"*{sid}:(F)"],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        path.chmod(0o600)
    path.write_text(secrets.token_urlsafe(24), encoding="ascii")


def start(args):
    protect(args.config)
    protect(args.instance, directory=True)
    conf = settings(args.config)
    for name in ("MAIL_KEYRING_FILE","TLS_KEY_FILE","TLS_CERT_FILE","TLS_CA_FILE"):
        if conf.get(name):
            path = Path(conf[name])
            if not path.is_absolute():
                raise ValueError(f"{name} requires absolute path")
            protect(path)
    for label in MODULES:
        protect(args.instance / label, directory=True)
        for path in (args.instance / label).iterdir():
            if path.is_file() and not path.is_symlink():
                protect(path)
    for path in args.instance.glob("*.log"):
        protect(path)
    pending = args.instance / "setup.pending"
    if fresh_instance(args):
        pending.touch(exist_ok=True)
    fresh = pending.is_file() and settings(args.config).get("MULTI_USER_ENABLED") != "1"
    if fresh:
        write_setup_code(args.instance / "setup.code")
    if not fresh and not (args.instance / "core/secretary.db").is_file():
        raise ValueError("Create the owner or restore a copy on this instance first")
    if not (args.web_dir / "index.html").is_file():
        build_web(args)
    build(args)
    command = [sys.executable, str(Path(__file__).resolve()), "--instance", str(args.instance),
               "--config", str(args.config), "--web-dir", str(args.web_dir), "supervise"]
    with (args.instance / "supervisor.log").open("ab") as log:
        options = {"creationflags": subprocess.DETACHED_PROCESS} if WINDOWS else {"start_new_session": True}
        process = subprocess.Popen(command, stdout=log, stderr=log, stdin=subprocess.DEVNULL, **options)
    for _ in range(30):
        if process.poll() is not None:
            raise RuntimeError("Supervisor failed to start. Consult supervisor.log")
        if (args.instance / "supervisor.pid").exists() and reachable(args, "/readyz"):
            pending.unlink(missing_ok=True)
            (args.instance / "setup.code").unlink(missing_ok=True)
            print("Core ready. Run status to inspect non-blocking integrations.")
            return
        if fresh and (args.instance / "supervisor.pid").exists() and reachable(args, "/api/setup/status"):
            print("Open the local app. Setup code valid for 15 minutes is in", args.instance / "setup.code")
            return
        time.sleep(0.5)
    (args.instance / "stop").touch()
    raise RuntimeError("Core readiness not reached. Check logs. Shutdown requested.")


def stop(args):
    marker = args.instance / "supervisor.pid"
    if not marker.exists():
        print("Native instance is stopped")
        return
    (args.instance / "stop").touch()
    for _ in range(96):
        if not marker.exists():
            print("Native instance stopped")
            return
        time.sleep(0.5)
    raise RuntimeError("Shutdown deadline exceeded. Check the instance supervisor and logs")


def url(args, route):
    origin = settings(args.config).get("PUBLIC_HTTPS_ORIGIN")
    if origin and settings(args.config).get("TLS_CERT_FILE"): return origin+route
    return "http://127.0.0.1:" + settings(args.config).get("WEB_PORT", "8080") + route


def reachable(args, route):
    try:
        conf=settings(args.config)
        context=ssl.create_default_context(cafile=conf.get("TLS_CA_FILE") or None)
        context.maximum_version=ssl.TLSVersion.TLSv1_2
        with urllib.request.urlopen(url(args, route), timeout=2,context=context) as response:
            return response.status == 200
    except (OSError, urllib.error.URLError):
        return False


def test(args):
    for module in MODULES.values():
        run(["go", "test", "-count=1", "./..."], ROOT / module)
        run(["go", "vet", "./..."], ROOT / module)
        if args.race:
            run(["go", "test", "-race", "-timeout=30m", "-count=1", "./..."], ROOT / module)
    run([str(venv_python()), "-m", "pip", "check"])
    run([str(venv_python()), "-m", "unittest", "discover", "-v"], ROOT / "agent")
    run([sys.executable, "-m", "unittest", "discover", "-s", "ops", "-v"])
    flutter_packages()
    run(["flutter", "--no-version-check", "analyze", "--no-pub"], ROOT / "app")
    run(["flutter", "--no-version-check", "test", "--no-pub"], ROOT / "app")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, default=ROOT_SETTINGS)
    parser.add_argument("--instance", type=Path, default=ROOT / ".local/default")
    parser.add_argument("--web-dir", type=Path, default=ROOT / ".local/web")
    commands = parser.add_subparsers(dest="action", required=True)
    for name in ("doctor", "setup", "build", "build-web", "start", "stop", "status", "supervise", "owner", "reset-password", "rotate-credentials"):
        commands.add_parser(name)
    commands.add_parser("add-user").add_argument("login")
    commands.add_parser("test").add_argument("--race", action="store_true")
    durable = commands.add_parser("verify-durable")
    durable.add_argument("--full", action="store_true")
    verify = commands.add_parser("verify-isolation")
    verify.add_argument("--race", action="store_true")
    verify.add_argument("--docker", action="store_true")
    verify.add_argument("--smoke", action="store_true")
    verify.add_argument("--with-ollama", action="store_true")
    verify.add_argument("--full", action="store_true")
    commands.add_parser("logs").add_argument("--tail", type=int, default=35)
    commands.add_parser("init").add_argument("owner")
    backup = commands.add_parser("backup")
    backup.add_argument("destination", type=Path, nargs="?")
    backup.add_argument("--legacy", action="store_true")
    commands.add_parser("restore").add_argument("snapshot", type=Path)
    args = parser.parse_args()
    for field in ("config", "instance", "web_dir"):
        setattr(args, field, getattr(args, field).resolve())
    action = args.action
    if action == "init":
        import re
        if not re.fullmatch(r"[a-z0-9_.-]{3,32}", args.owner):
            raise ValueError("Owner login must match [a-z0-9_.-]{3,32}")
        fd=os.open(args.config,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600)
        os.close(fd)
        protect(args.config)
        with args.config.open("w", encoding="utf8") as file:
            file.write((ROOT / ".env.example").read_text(encoding="utf8").replace(
                "OWNER_LOGIN=\n", f"OWNER_LOGIN={args.owner}\n"
            ).replace("AGENT_API_KEY=\n", f"AGENT_API_KEY={secrets.token_hex(32)}\n")
              .replace("CALENDAR_API_KEY=\n", f"CALENDAR_API_KEY={secrets.token_hex(32)}\n")
              .replace("MAIL_CREDENTIALS_KEY=\n", f"MAIL_CREDENTIALS_KEY={secrets.token_hex(32)}\n"))
    elif action == "doctor":
        print(sys.version.split()[0])
        for tool in ("go", "flutter", "docker", "ollama"):
            print(f"{tool}: {'found' if shutil.which(tool) else 'missing'}")
        if shutil.which("docker"):
            result = subprocess.run(["docker", "info", "--format", "{{.ServerVersion}}"], capture_output=True)
            print("Docker engine:", "available" if result.returncode == 0 else "unavailable")
    elif action == "rotate-credentials":
        if (args.instance / "supervisor.pid").exists():
            raise ValueError("Stop instance before rotating credentials")
        env=instance_env(args,args.instance/"stop")
        if not env.get("MAIL_KEYRING_FILE"):
            raise ValueError("MAIL_KEYRING_FILE required")
        protect(Path(env["MAIL_KEYRING_FILE"]))
        build(args)
        run([str(binaries(args.instance)["core"]),"rotate-credentials",str(args.instance/"core/secretary.db")],env=env)
    elif action == "setup":
        run([sys.executable, "-m", "venv", str(venv_python().parent.parent)])
        run([str(venv_python()), "-m", "pip", "install", "--require-hashes",
             "-r", str(ROOT / "agent/requirements.lock.txt")])
        run([str(venv_python()), "-m", "pip", "check"])
    elif action in {"start", "build", "owner", "reset-password", "add-user"}:
        if (args.instance / "supervisor.pid").exists():
            raise ValueError("Stop the native instance first")
        for label in MODULES:
            (args.instance / label).mkdir(parents=True, exist_ok=True)
        protect(args.instance,directory=True)
        for label in MODULES:
            protect(args.instance/label,directory=True)
        if action == "start":
            start(args)
        elif action == "build":
            build(args)
        else:
            build(args)
            env = instance_env(args, args.instance / "stop")
            if action == "owner" and (args.instance / "calendar/calendar.db").exists():
                raise ValueError("Refusing to register an owner for an existing calendar dataset")
            if action == "add-user":
                if env.get("MULTI_USER_ENABLED") != "1" or not (args.instance / "core/secretary.db").is_file():
                    raise ValueError("add-user requires MULTI_USER_ENABLED=1 and an initialized instance")
                env["OWNER_LOGIN"] = args.login.strip().lower()
            cmd = "create-user" if action in {"owner", "add-user"} else action
            run([str(binaries(args.instance)["core"]), cmd, env["OWNER_LOGIN"]],
                args.instance / "core", env=env)
    elif action == "build-web":
        args.web_dir.parent.mkdir(parents=True, exist_ok=True)
        build_web(args)
    elif action == "supervise":
        supervise(args)
    elif action == "stop":
        stop(args)
    elif action == "status":
        conf=settings(args.config)
        context=ssl.create_default_context(cafile=conf.get("TLS_CA_FILE") or None)
        context.maximum_version=ssl.TLSVersion.TLSv1_2
        with urllib.request.urlopen(url(args, "/api/status"), timeout=5,context=context) as response:
            print(response.read().decode())
    elif action == "logs":
        from collections import deque
        for path in sorted(args.instance.glob("*.log")):
            print(path.name)
            with path.open(encoding="utf8", errors="replace") as stream:
                print("".join(deque(stream, maxlen=max(0, args.tail))), end="")
    elif action == "backup":
        core, calendar = (ROOT / "go-gateway", ROOT / "calendar-mcp") if args.legacy else (
            args.instance / "core", args.instance / "calendar")
        destination = args.destination
        if destination is None:
            backup_root = Path(os.environ.get("LOCALAPPDATA", str(ROOT / ".local"))) / "AISecretaryBackups"
            backup_root.mkdir(mode=0o700, parents=True, exist_ok=True)
            destination = backup_root / datetime.now().strftime("%Y%m%d-%H%M%S-%f")
        transfer("backup", core / "secretary.db", calendar / "calendar.db", destination)
        print(destination.resolve())
    elif action == "restore":
        transfer("restore", args.snapshot / "core/secretary.db",
                 args.snapshot / "calendar/calendar.db", args.instance)
    elif action == "test":
        test(args)
    elif action == "verify-durable":
        import verify_durable
        verify_durable.verify(args.full)
    elif action == "verify-isolation":
        import verify_isolation
        if args.full:
            verify_isolation.verify_all(with_race=True, with_docker=True, with_smoke=True, with_ollama=True)
        else:
            verify_isolation.verify_all(with_race=args.race, with_docker=args.docker, with_smoke=args.smoke, with_ollama=args.with_ollama)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, RuntimeError, subprocess.CalledProcessError) as exc:
        print(f"secretary: {exc}", file=sys.stderr)
        sys.exit(1)
