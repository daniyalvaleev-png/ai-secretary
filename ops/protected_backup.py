"""Authenticated encrypted backup of a stopped local instance and its key/config files.

Run with the project's pinned Agent venv (cryptography dependency). The backup
encryption key is a separate 32-byte hex key supplied through a protected file.
"""
import argparse
import io
import os
from pathlib import Path
import secrets
import tempfile
import zipfile

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from file_security import protect, require_space
from snapshot import transfer

MAGIC=b"AISEC-BACKUP-1\0"
MAX_BYTES=128*1024**2
REQUIRED={"core/secretary.db","calendar/calendar.db","manifest.json","instance.env"}
OPTIONAL={"mail-keyring.json","tls/server.pem","tls/server.key","tls/ca.pem"}

def encryption_key(path):
    protect(path)
    try:
        key=bytes.fromhex(path.read_text(encoding="ascii").strip())
    except (ValueError,UnicodeError):
        raise ValueError("Invalid backup key format") from None
    if len(key)!=32: raise ValueError("Backup key must contain 32 bytes in hex")
    return key

def save_new(path, data):
    # Restrict permissions before writing any plaintext or key.
    fd=os.open(path,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600)
    os.close(fd)
    protect(path)
    with path.open("wb") as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())

def backup(instance,config,keyfile,output,keyring=None):
    if (instance/"supervisor.pid").exists():
        raise ValueError("Stop Core and Calendar before backup")
    if output.exists(): raise FileExistsError("Backup destination already exists")
    from manage import settings
    protect(config)
    if keyring: protect(keyring)
    conf=settings(config)
    configured=conf.get("MAIL_KEYRING_FILE")
    if configured and (keyring is None or keyring.resolve()!=Path(configured).resolve()):
        raise ValueError("Include the configured mail keyring in protected backup")
    key=encryption_key(keyfile)
    import json
    mail_keys=[conf.get("MAIL_CREDENTIALS_KEY","")]
    if keyring: mail_keys.extend(json.loads(keyring.read_text(encoding="utf8"))["keys"].values())
    if any(value and value.lower()==key.hex() for value in mail_keys):
        raise ValueError("Backup encryption key must be independent of mail keys")
    files=[instance/"core/secretary.db",instance/"calendar/calendar.db",config]
    if keyring: files.append(keyring)
    tlsfiles={}
    for setting,name in (("TLS_CERT_FILE","tls/server.pem"),("TLS_KEY_FILE","tls/server.key"),("TLS_CA_FILE","tls/ca.pem")):
        if conf.get(setting):
            source=Path(conf[setting]);protect(source);tlsfiles[name]=source
    files.extend(tlsfiles.values())
    if sum(p.stat().st_size for p in files)>MAX_BYTES: raise ValueError("Backup exceeds bounded archive size")
    require_space(output.parent,MAX_BYTES*3)
    with tempfile.TemporaryDirectory(prefix="aisec-protected-") as temporary:
        root=Path(temporary)
        protect(root,directory=True)
        snapshot=root/"snapshot"
        transfer("backup",files[0],files[1],snapshot)
        sources={"core/secretary.db":snapshot/"core/secretary.db","calendar/calendar.db":snapshot/"calendar/calendar.db","manifest.json":snapshot/"manifest.json","instance.env":config}
        if keyring: sources["mail-keyring.json"]=keyring
        sources.update(tlsfiles)
        if sum(source.stat().st_size for source in sources.values())>MAX_BYTES: raise ValueError("Snapshot exceeds archive bound")
        buffer=io.BytesIO()
        with zipfile.ZipFile(buffer,"w",compression=zipfile.ZIP_DEFLATED) as archive:
            for name,source in sources.items(): archive.write(source,name)
        if buffer.tell()>MAX_BYTES: raise ValueError("Backup archive exceeds bound")
        nonce=secrets.token_bytes(12)
        encrypted=AESGCM(key).encrypt(nonce,buffer.getvalue(),MAGIC)
        save_new(output,MAGIC+nonce+encrypted)

def restore(source,keyfile,destination):
    if destination.exists(): raise FileExistsError("Restore destination already exists")
    if source.stat().st_size>MAX_BYTES+128: raise ValueError("Backup exceeds bounded archive size")
    data=source.read_bytes()
    if not data.startswith(MAGIC): raise ValueError("Unsupported backup format")
    offset=len(MAGIC)
    try:
        plain=AESGCM(encryption_key(keyfile)).decrypt(data[offset:offset+12],data[offset+12:],MAGIC)
    except Exception:
        raise ValueError("Backup authentication failed") from None
    with zipfile.ZipFile(io.BytesIO(plain)) as archive:
        names=archive.namelist()
        if len(set(names))!=len(names) or not REQUIRED<=set(names)<=REQUIRED|OPTIONAL or sum(i.file_size for i in archive.infolist())>MAX_BYTES:
            raise ValueError("Invalid backup entries")
        with tempfile.TemporaryDirectory(prefix="aisec-restore-") as temporary:
            root=Path(temporary)
            protect(root,directory=True)
            for name in names:
                target=root/name
                target.parent.mkdir(mode=0o700,exist_ok=True)
                save_new(target,archive.read(name))
            transfer("restore",root/"core/secretary.db",root/"calendar/calendar.db",destination)
            protect(destination,directory=True)
            for label in ("core","calendar"):
                protect(destination/label,directory=True)
                protect(destination/label/("secretary.db" if label=="core" else "calendar.db"))
            for name in set(names)&({"instance.env"}|OPTIONAL):
                target=destination/name
                target.parent.mkdir(mode=0o700,exist_ok=True)
                protect(target.parent,directory=True)
                save_new(target,(root/name).read_bytes())
            protect(destination/"manifest.json")

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    sub=parser.add_subparsers(dest="action",required=True)
    generate=sub.add_parser("generate-key")
    generate.add_argument("--output",type=Path,required=True)
    b=sub.add_parser("backup")
    for name in ("instance","config","key-file","output"): b.add_argument("--"+name,type=Path,required=True)
    b.add_argument("--keyring",type=Path)
    r=sub.add_parser("restore")
    for name in ("source","key-file","destination"): r.add_argument("--"+name,type=Path,required=True)
    args=parser.parse_args()
    if args.action=="generate-key": save_new(args.output,secrets.token_hex(32).encode("ascii"))
    elif args.action=="backup": backup(args.instance,args.config,args.key_file,args.output,args.keyring)
    else: restore(args.source,args.key_file,args.destination)
    print("Protected backup operation complete")

if __name__=="__main__": main()
