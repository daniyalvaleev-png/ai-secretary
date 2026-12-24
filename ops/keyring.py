"""Create a new keyring version without overwriting any prior key file."""
import argparse
import json
from pathlib import Path
import secrets
from file_security import protect
from manage import settings
from protected_backup import save_new


def _valid_hex_key(raw):
    if not isinstance(raw, str):
        return False
    try:
        return len(bytes.fromhex(raw.strip())) == 32
    except ValueError:
        return False


def advance(source, output, legacy=False):
    protect(source)
    if legacy:
        key = settings(source).get("MAIL_CREDENTIALS_KEY", "").strip()
        if not _valid_hex_key(key):
            raise ValueError("Missing valid legacy mail key")
        data = {"active": 1, "keys": {"1": key}}
    else:
        data = json.loads(source.read_text(encoding="utf8"))
        if not isinstance(data, dict) or not isinstance(data.get("active"), int) or isinstance(data.get("active"), bool):
            raise ValueError("Invalid existing keyring")
        keys = data.get("keys")
        if not isinstance(keys, dict) or str(data["active"]) not in keys:
            raise ValueError("Invalid existing keyring")
        seen = set()
        for k, v in keys.items():
            try:
                ver = int(k)
            except (TypeError, ValueError):
                raise ValueError("Invalid keyring version key") from None
            if ver < 1 or ver > data["active"] or str(ver) != str(k):
                raise ValueError("Invalid keyring version range")
            if not _valid_hex_key(v):
                raise ValueError(f"Invalid key hex for version {ver}")
            norm = v.strip().lower()
            if norm in seen:
                raise ValueError("Duplicate key material in existing keyring")
            seen.add(norm)
    version = max(int(k) for k in data["keys"]) + 1
    data["keys"][str(version)] = secrets.token_hex(32)
    data["active"] = version
    save_new(output, json.dumps(data, indent=2).encode())
    print(f"Created keyring version {version}; previous keys retained")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--legacy-env", action="store_true")
    args = parser.parse_args()
    advance(args.source, args.output, args.legacy_env)
