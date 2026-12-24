import importlib.util
from contextlib import closing
import json
import os
from pathlib import Path
import secrets
import shutil
import sqlite3
import ssl
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.request
from unittest import mock

@unittest.skipUnless(importlib.util.find_spec("cryptography"), "run in pinned Agent venv")
class ProtectedBackupTests(unittest.TestCase):
    def test_authenticated_restore_with_keyring_and_identity(self):
        from protected_backup import backup, restore
        from keyring import advance
        with tempfile.TemporaryDirectory(prefix="aisec-encrypted-test-") as temporary:
            root = Path(temporary)
            instance = root / "instance"
            for label, name in (("core", "secretary.db"), ("calendar", "calendar.db")):
                directory = instance / label
                directory.mkdir(parents=True)
                with closing(sqlite3.connect(directory / name)) as db:
                    db.execute("CREATE TABLE fixture(value TEXT)")
                    db.execute("INSERT INTO fixture VALUES(?)", ("synthetic-instance-id",))
                    db.commit()
            config = root / "fixture.env"
            agent_key = secrets.token_hex(32)
            cal_key = secrets.token_hex(32)
            config.write_text(
                f"MAIL_CREDENTIALS_KEY={secrets.token_hex(32)}\nAGENT_API_KEY={agent_key}\nCALENDAR_API_KEY={cal_key}\n",
                encoding="utf8",
            )
            ring = root / "mail-keyring-fixture.json"
            advance(config, ring, legacy=True)
            tls = root / "fixture-tls.key"
            tls.write_text("synthetic-private-certificate-material", encoding="utf8")
            config.write_text(
                f"MAIL_KEYRING_FILE={ring}\nTLS_KEY_FILE={tls}\nAGENT_API_KEY={agent_key}\nCALENDAR_API_KEY={cal_key}\n",
                encoding="utf8",
            )
            # Backup key must be independent from service keys (R52-06).
            reused = root / "reused-agent.key"
            reused.write_text(agent_key, encoding="ascii")
            with self.assertRaises(ValueError):
                backup(instance, config, reused, root / "bad.aisec-backup", ring)

            key = root / "fixture-backup.key"
            key.write_text(secrets.token_hex(32), encoding="ascii")
            encrypted = root / "fixture.aisec-backup"
            backup(instance, config, key, encrypted, ring)
            self.assertNotIn(b"synthetic-instance-id", encrypted.read_bytes())

            wrong = root / "wrong.key"
            wrong.write_text(secrets.token_hex(32), encoding="ascii")
            rejected = root / "rejected"
            with self.assertRaises(ValueError):
                restore(encrypted, wrong, rejected)
            self.assertFalse(rejected.exists())

            tampered = root / "tampered.aisec-backup"
            bytes_ = bytearray(encrypted.read_bytes())
            bytes_[-1] ^= 1
            tampered.write_bytes(bytes_)
            with self.assertRaises(ValueError):
                restore(tampered, key, rejected)
            self.assertFalse(rejected.exists())

            restored = root / "restored"
            restore(encrypted, key, restored)
            self.assertEqual(json.loads((restored / "mail-keyring.json").read_text()), json.loads(ring.read_text()))
            self.assertEqual((restored / "tls/server.key").read_text(), tls.read_text())
            # R52-06: Restored instance.env must rewrite absolute paths into the restored directory.
            restored_env = (restored / "instance.env").read_text(encoding="utf8")
            self.assertIn(f"MAIL_KEYRING_FILE={(restored / 'mail-keyring.json').resolve().as_posix()}", restored_env)
            self.assertIn(f"TLS_KEY_FILE={(restored / 'tls/server.key').resolve().as_posix()}", restored_env)
            self.assertNotIn(str(ring), restored_env)
            with closing(sqlite3.connect(restored / "core/secretary.db")) as db:
                self.assertEqual(db.execute("SELECT value FROM fixture").fetchone(), ("synthetic-instance-id",))
            with self.assertRaises(FileExistsError):
                restore(encrypted, key, restored)

    def test_backup_refuses_locked_db_and_restore_cleans_up_on_failure(self):
        from file_security import acquire_db_lock
        from keyring import advance
        from protected_backup import backup, restore
        with tempfile.TemporaryDirectory(prefix="aisec-lock-test-") as temporary:
            root = Path(temporary)
            instance = root / "instance"
            for label, name in (("core", "secretary.db"), ("calendar", "calendar.db")):
                directory = instance / label
                directory.mkdir(parents=True)
                with closing(sqlite3.connect(directory / name)) as db:
                    db.execute("CREATE TABLE t(x INT)")
                    db.commit()
            config = root / "fixture.env"
            config.write_text("MAIL_CREDENTIALS_KEY=" + secrets.token_hex(32) + "\n", encoding="utf8")
            key = root / "backup.key"
            key.write_text(secrets.token_hex(32), encoding="ascii")

            # R52-04: Backup blocked when Core holds <db>.lock even without supervisor.pid.
            with acquire_db_lock(instance / "core/secretary.db"):
                with self.assertRaises(RuntimeError):
                    backup(instance, config, key, root / "blocked.aisec-backup")
            self.assertFalse((root / "blocked.aisec-backup").exists())

            # Create valid backup, then simulate mid-restore low disk space -> destination must not exist.
            out = root / "ok.aisec-backup"
            backup(instance, config, key, out)
            dest = root / "atomic-dest"
            with mock.patch("protected_backup.require_space", side_effect=RuntimeError("Insufficient free disk space")):
                with self.assertRaises(RuntimeError):
                    restore(out, key, dest)
            self.assertFalse(dest.exists())
            self.assertEqual(list(root.glob(".aisec-restore-staging-*")), [])

            # R52-05: keyring advance rejects duplicate key entries in an existing keyring.
            bad_ring = root / "bad-ring.json"
            k1 = secrets.token_hex(32)
            bad_ring.write_text(json.dumps({"active": 2, "keys": {"1": k1, "2": k1}}), encoding="utf8")
            with self.assertRaises(ValueError):
                advance(bad_ring, root / "next-ring.json", legacy=False)

    def test_restored_instance_boots_with_preserved_identity_and_keyring(self):
        """End-to-end restore acceptance: backup a real Core+Calendar instance, restore to a new
        directory, boot Core from the restored config/keyring/TLS, and verify identity & owner keys."""
        from manage import ROOT
        from protected_backup import backup, restore
        from keyring import advance
        from smoke import available_ports, LOGIN
        from smoke_tls import certificates
        from file_security import protect

        with tempfile.TemporaryDirectory(prefix="aisec-e2e-restore-", ignore_cleanup_errors=True) as temporary:
            root = Path(temporary)
            protect(root, directory=True)
            src_inst = root / "src-instance"
            (src_inst / "core").mkdir(parents=True)
            (src_inst / "calendar").mkdir(parents=True)
            core_bin = root / ("core.exe" if os.name == "nt" else "core")
            cal_bin = root / ("calendar.exe" if os.name == "nt" else "calendar")
            subprocess.run(["go", "build", "-trimpath", "-o", str(core_bin), "."], cwd=ROOT / "go-gateway", check=True)
            subprocess.run(["go", "build", "-trimpath", "-o", str(cal_bin), "."], cwd=ROOT / "calendar-mcp", check=True)

            cert, tls_key, ca = certificates(root)
            port = available_ports(None)
            origin = f"https://127.0.0.1:{port}"
            password = secrets.token_hex(16)
            legacy_mail_key = secrets.token_hex(32)
            src_env = root / "src.env"
            src_env.write_text(f"MAIL_CREDENTIALS_KEY={legacy_mail_key}\n", encoding="utf8")
            ring = root / "src-keyring.json"
            advance(src_env, ring, legacy=True)
            src_env.write_text(
                f"OWNER_LOGIN={LOGIN}\nAGENT_API_KEY={secrets.token_hex(32)}\nCALENDAR_API_KEY={secrets.token_hex(32)}\n"
                f"MAIL_KEYRING_FILE={ring.as_posix()}\nPUBLIC_HTTPS_ORIGIN={origin}\n"
                f"TLS_CERT_FILE={cert.as_posix()}\nTLS_KEY_FILE={tls_key.as_posix()}\nTLS_CA_FILE={ca.as_posix()}\n"
                "MAIL_SYNC_ENABLED=0\nMAIL_SEND_ENABLED=0\n",
                encoding="utf8",
            )
            env = dict(os.environ, OWNER_LOGIN=LOGIN, MAIL_KEYRING_FILE=str(ring),
                       AGENT_API_KEY="a" * 64, CALENDAR_API_KEY="b" * 64)
            subprocess.run([str(core_bin), "create-user", LOGIN], cwd=src_inst / "core", env=env,
                           input=f"{password}\n{password}\n", text=True, check=True)
            with closing(sqlite3.connect(src_inst / "calendar/calendar.db")) as cdb:
                cdb.commit()
            subprocess.run([str(cal_bin), "migrate-db", str(src_inst / "calendar/calendar.db")],
                           cwd=src_inst / "calendar", check=True)

            # Record original instance_id and insert an owner_client_keys row via real Core startup or SQLite.
            with closing(sqlite3.connect(src_inst / "core/secretary.db")) as db:
                orig_instance_id = db.execute("SELECT instance_id FROM server_identity WHERE id=1").fetchone()[0]
                owner_id = db.execute("SELECT id FROM users WHERE login=?", (LOGIN,)).fetchone()[0]
                db.execute("INSERT INTO owner_client_keys(owner_id, draft_key) VALUES(?, randomblob(32))", (owner_id,))
                orig_draft_key = db.execute("SELECT draft_key FROM owner_client_keys WHERE owner_id=?", (owner_id,)).fetchone()[0]
                db.commit()

            bkey = root / "backup.key"
            bkey.write_text(secrets.token_hex(32), encoding="ascii")
            archive = root / "e2e.aisec-backup"
            backup(src_inst, src_env, bkey, archive, ring)

            # Delete original source files completely to prove restored instance is 100% self-contained!
            shutil.rmtree(src_inst)
            ring.unlink()
            cert.unlink()
            tls_key.unlink()
            ca.unlink()

            restored = root / "restored-instance"
            restore(archive, bkey, restored)

            # Verify preserved instance_id and owner_client_keys byte-for-byte.
            with closing(sqlite3.connect(restored / "core/secretary.db")) as db:
                self.assertEqual(db.execute("SELECT instance_id FROM server_identity WHERE id=1").fetchone()[0], orig_instance_id)
                self.assertEqual(db.execute("SELECT draft_key FROM owner_client_keys WHERE owner_id=?", (owner_id,)).fetchone()[0], orig_draft_key)

            # Boot Core from the restored instance using the rewritten instance.env!
            from manage import settings
            restored_conf = settings(restored / "instance.env")
            boot_env = dict(os.environ)
            boot_env.update(restored_conf)
            boot_env["API_ADDR"] = f"127.0.0.1:{port}"
            proc = subprocess.Popen([str(core_bin)], cwd=restored / "core", env=boot_env,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            try:
                ctx = ssl.create_default_context(cafile=restored_conf["TLS_CA_FILE"])
                ctx.minimum_version = ssl.TLSVersion.TLSv1_2
                for _ in range(50):
                    try:
                        with urllib.request.urlopen(origin + "/livez", timeout=2, context=ctx) as r:
                            if r.status == 200:
                                break
                    except Exception:
                        time.sleep(0.1)
                else:
                    raise AssertionError("Restored Core did not become healthy over TLS")

                req = urllib.request.Request(
                    origin + "/api/login",
                    headers={"Content-Type": "application/json"},
                    data=json.dumps({"login": LOGIN, "password": password}).encode(),
                )
                with urllib.request.urlopen(req, timeout=10, context=ctx) as r:
                    token = json.loads(r.read())["token"]
                me_req = urllib.request.Request(origin + "/api/me", headers={"Authorization": f"Bearer {token}"})
                with urllib.request.urlopen(me_req, timeout=10, context=ctx) as r:
                    me = json.loads(r.read())
                self.assertEqual(me["instance_id"], orig_instance_id)
                self.assertEqual(me["login"], LOGIN)
            finally:
                proc.terminate()
                proc.communicate(timeout=10)
