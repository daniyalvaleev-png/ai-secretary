"""Authenticated encrypted backup of a stopped local instance and its key/config files.

Run with the project's pinned Agent venv (cryptography dependency). The backup
encryption key is a separate 32-byte hex key supplied through a protected file.
"""
import argparse
import io
import json
import os
from pathlib import Path
import secrets
import shutil
import tempfile
import zipfile

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from file_security import acquire_db_lock, protect, require_space
from snapshot import transfer

MAGIC = b"AISEC-BACKUP-1\0"
MAX_BYTES = 128 * 1024**2
REQUIRED = {"core/secretary.db", "calendar/calendar.db", "manifest.json", "instance.env"}
OPTIONAL = {"mail-keyring.json", "tls/server.pem", "tls/server.key", "tls/ca.pem"}
ENV_PATH_MAP = {
    "MAIL_KEYRING_FILE": "mail-keyring.json",
    "TLS_CERT_FILE": "tls/server.pem",
    "TLS_KEY_FILE": "tls/server.key",
    "TLS_CA_FILE": "tls/ca.pem",
}


def encryption_key(path):
    protect(path)
    try:
        key = bytes.fromhex(path.read_text(encoding="ascii").strip())
    except (ValueError, UnicodeError):
        raise ValueError("Invalid backup key format") from None
    if len(key) != 32:
        raise ValueError("Backup key must contain 32 bytes in hex")
    return key


def save_new(path, data):
    """Atomically write a new protected file without overwriting an existing destination."""
    path = Path(path)
    if path.exists():
        raise FileExistsError(f"Destination already exists: {path}")
    tmp = path.parent / f".{path.name}.{secrets.token_hex(8)}.tmp"
    fd = os.open(tmp, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    os.close(fd)
    try:
        protect(tmp)
        with tmp.open("wb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        try:
            os.link(tmp, path)
            os.unlink(tmp)
        except OSError:
            if path.exists():
                raise FileExistsError(f"Destination already exists: {path}") from None
            os.rename(tmp, path)
    except Exception:
        if tmp.exists():
            try:
                tmp.unlink()
            except OSError:
                pass
        raise


def _rewrite_restored_env(raw_bytes, destination, restored_names):
    """Rewrite absolute config paths in restored instance.env to point to restored files."""
    text = raw_bytes.decode("utf8")
    lines = []
    for line in text.splitlines(keepends=True):
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or "=" not in line:
            lines.append(line)
            continue
        key, _, rest = line.partition("=")
        k = key.strip()
        rel = ENV_PATH_MAP.get(k)
        if rel and rel in restored_names:
            newline = "\r\n" if line.endswith("\r\n") else ("\n" if line.endswith("\n") else "")
            resolved = (destination / rel).resolve().as_posix()
            lines.append(f"{k}={resolved}{newline}")
        else:
            lines.append(line)
    return "".join(lines).encode("utf8")


def backup(instance, config, keyfile, output, keyring=None):
    if (instance / "supervisor.pid").exists():
        raise ValueError("Stop Core and Calendar before backup")
    if output.exists():
        raise FileExistsError("Backup destination already exists")
    from manage import settings
    protect(config)
    if keyring:
        protect(keyring)
    conf = settings(config)
    configured = conf.get("MAIL_KEYRING_FILE")
    if configured and (keyring is None or keyring.resolve() != Path(configured).resolve()):
        raise ValueError("Include the configured mail keyring in protected backup")
    key = encryption_key(keyfile)
    forbidden_keys = [
        conf.get("MAIL_CREDENTIALS_KEY", ""),
        conf.get("AGENT_API_KEY", ""),
        conf.get("CALENDAR_API_KEY", ""),
    ]
    if keyring:
        if keyring.resolve() == keyfile.resolve():
            raise ValueError("Backup encryption key must not be the keyring file")
        forbidden_keys.extend(json.loads(keyring.read_text(encoding="utf8"))["keys"].values())
    if config.resolve() == keyfile.resolve():
        raise ValueError("Backup encryption key must not be the config file")
    if any(value and value.strip().lower() == key.hex() for value in forbidden_keys):
        raise ValueError("Backup encryption key must be independent of service and mail keys")

    core_db = instance / "core/secretary.db"
    cal_db = instance / "calendar/calendar.db"
    files = [core_db, cal_db, config]
    if keyring:
        files.append(keyring)
    tlsfiles = {}
    for setting, name in (("TLS_CERT_FILE", "tls/server.pem"), ("TLS_KEY_FILE", "tls/server.key"), ("TLS_CA_FILE", "tls/ca.pem")):
        if conf.get(setting):
            source = Path(conf[setting])
            protect(source)
            tlsfiles[name] = source
    files.extend(tlsfiles.values())
    if sum(p.stat().st_size for p in files) > MAX_BYTES:
        raise ValueError("Backup exceeds bounded archive size")
    require_space(output.parent, MAX_BYTES * 3)
    with acquire_db_lock(core_db):
        with tempfile.TemporaryDirectory(prefix="aisec-protected-") as temporary:
            root = Path(temporary)
            protect(root, directory=True)
            snapshot = root / "snapshot"
            transfer("backup", core_db, cal_db, snapshot)
            sources = {
                "core/secretary.db": snapshot / "core/secretary.db",
                "calendar/calendar.db": snapshot / "calendar/calendar.db",
                "manifest.json": snapshot / "manifest.json",
                "instance.env": config,
            }
            if keyring:
                sources["mail-keyring.json"] = keyring
            sources.update(tlsfiles)
            if sum(source.stat().st_size for source in sources.values()) > MAX_BYTES:
                raise ValueError("Snapshot exceeds archive bound")
            buffer = io.BytesIO()
            with zipfile.ZipFile(buffer, "w", compression=zipfile.ZIP_DEFLATED) as archive:
                for name, source in sources.items():
                    archive.write(source, name)
            if buffer.tell() > MAX_BYTES:
                raise ValueError("Backup archive exceeds bound")
            nonce = secrets.token_bytes(12)
            encrypted = AESGCM(key).encrypt(nonce, buffer.getvalue(), MAGIC)
            save_new(output, MAGIC + nonce + encrypted)


def restore(source, keyfile, destination):
    destination = Path(destination).resolve()
    if destination.exists():
        raise FileExistsError("Restore destination already exists")
    if source.stat().st_size > MAX_BYTES + 128:
        raise ValueError("Backup exceeds bounded archive size")
    data = source.read_bytes()
    if not data.startswith(MAGIC):
        raise ValueError("Unsupported backup format")
    offset = len(MAGIC)
    try:
        plain = AESGCM(encryption_key(keyfile)).decrypt(data[offset:offset + 12], data[offset + 12:], MAGIC)
    except Exception:
        raise ValueError("Backup authentication failed") from None

    with zipfile.ZipFile(io.BytesIO(plain)) as archive:
        names = archive.namelist()
        if (
            len(set(names)) != len(names)
            or not REQUIRED <= set(names) <= REQUIRED | OPTIONAL
            or any(n.startswith("/") or ".." in Path(n).parts for n in names)
            or sum(i.file_size for i in archive.infolist()) > MAX_BYTES
        ):
            raise ValueError("Invalid backup entries")

        extracted = {}
        total_uncompressed = 0
        for name in names:
            raw = archive.read(name)
            total_uncompressed += len(raw)
            if total_uncompressed > MAX_BYTES:
                raise ValueError("Decompressed backup exceeds archive bound")
            extracted[name] = raw

    destination.parent.mkdir(parents=True, exist_ok=True)
    require_space(destination.parent, max(total_uncompressed * 3, 64 * 1024**2))

    staging = destination.parent / f".aisec-restore-staging-{secrets.token_hex(8)}"
    try:
        with tempfile.TemporaryDirectory(prefix="aisec-restore-") as temporary:
            root = Path(temporary)
            protect(root, directory=True)
            for name, raw in extracted.items():
                target = root / name
                target.parent.mkdir(mode=0o700, exist_ok=True)
                save_new(target, raw)
            transfer("restore", root / "core/secretary.db", root / "calendar/calendar.db", staging)
            protect(staging, directory=True)
            for label in ("core", "calendar"):
                protect(staging / label, directory=True)
                protect(staging / label / ("secretary.db" if label == "core" else "calendar.db"))
            restored_set = set(extracted.keys())
            for name in restored_set & ({"instance.env"} | OPTIONAL):
                target = staging / name
                target.parent.mkdir(mode=0o700, exist_ok=True)
                protect(target.parent, directory=True)
                content = (
                    _rewrite_restored_env(extracted[name], destination, restored_set)
                    if name == "instance.env"
                    else extracted[name]
                )
                save_new(target, content)
            protect(staging / "manifest.json")
        if destination.exists():
            raise FileExistsError("Restore destination already exists")
        os.rename(staging, destination)
    except Exception:
        if staging.exists():
            shutil.rmtree(staging, ignore_errors=True)
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    generate = sub.add_parser("generate-key")
    generate.add_argument("--output", type=Path, required=True)
    b = sub.add_parser("backup")
    for name in ("instance", "config", "key-file", "output"):
        b.add_argument("--" + name, type=Path, required=True)
    b.add_argument("--keyring", type=Path)
    r = sub.add_parser("restore")
    for name in ("source", "key-file", "destination"):
        r.add_argument("--" + name, type=Path, required=True)
    args = parser.parse_args()
    if args.action == "generate-key":
        save_new(args.output, secrets.token_hex(32).encode("ascii"))
    elif args.action == "backup":
        backup(args.instance, args.config, args.key_file, args.output, args.keyring)
    else:
        restore(args.source, args.key_file, args.destination)
    print("Protected backup operation complete")


if __name__ == "__main__":
    main()
