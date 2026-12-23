import importlib.util
from contextlib import closing
import json
from pathlib import Path
import secrets
import sqlite3
import tempfile
import unittest

@unittest.skipUnless(importlib.util.find_spec("cryptography"),"run in pinned Agent venv")
class ProtectedBackupTests(unittest.TestCase):
    def test_authenticated_restore_with_keyring_and_identity(self):
        from protected_backup import backup,restore
        from keyring import advance
        with tempfile.TemporaryDirectory(prefix="aisec-encrypted-test-") as temporary:
            root=Path(temporary)
            instance=root/"instance"
            for label,name in (("core","secretary.db"),("calendar","calendar.db")):
                directory=instance/label
                directory.mkdir(parents=True)
                with closing(sqlite3.connect(directory/name)) as db:
                    db.execute("CREATE TABLE fixture(value TEXT)")
                    db.execute("INSERT INTO fixture VALUES(?)",("synthetic-instance-id",))
                    db.commit()
            config=root/"fixture.env"
            config.write_text("MAIL_CREDENTIALS_KEY="+secrets.token_hex(32),encoding="utf8")
            ring=root/"mail-keyring-fixture.json"
            advance(config,ring,legacy=True)
            tls=root/"fixture-tls.key"
            tls.write_text("synthetic-private-certificate-material",encoding="utf8")
            config.write_text("MAIL_KEYRING_FILE="+str(ring)+"\nTLS_KEY_FILE="+str(tls),encoding="utf8")
            key=root/"fixture-backup.key"
            key.write_text(secrets.token_hex(32),encoding="ascii")
            encrypted=root/"fixture.aisec-backup"
            backup(instance,config,key,encrypted,ring)
            self.assertNotIn(b"synthetic-instance-id",encrypted.read_bytes())
            wrong=root/"wrong.key"
            wrong.write_text(secrets.token_hex(32),encoding="ascii")
            rejected=root/"rejected"
            with self.assertRaises(ValueError): restore(encrypted,wrong,rejected)
            self.assertFalse(rejected.exists())
            tampered=root/"tampered.aisec-backup"
            bytes_=bytearray(encrypted.read_bytes()); bytes_[-1]^=1
            tampered.write_bytes(bytes_)
            with self.assertRaises(ValueError): restore(tampered,key,rejected)
            self.assertFalse(rejected.exists())
            restored=root/"restored"
            restore(encrypted,key,restored)
            self.assertEqual(json.loads((restored/"mail-keyring.json").read_text()),json.loads(ring.read_text()))
            self.assertEqual((restored/"tls/server.key").read_text(),tls.read_text())
            with closing(sqlite3.connect(restored/"core/secretary.db")) as db:
                self.assertEqual(db.execute("SELECT value FROM fixture").fetchone(),("synthetic-instance-id",))
            with self.assertRaises(FileExistsError): restore(encrypted,key,restored)
