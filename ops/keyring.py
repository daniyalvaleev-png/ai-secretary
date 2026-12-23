"""Create a new keyring version without overwriting any prior key file."""
import argparse
import json
from pathlib import Path
import secrets
from file_security import protect
from manage import settings
from protected_backup import save_new

def advance(source,output,legacy=False):
    protect(source)
    if legacy:
        key=settings(source).get("MAIL_CREDENTIALS_KEY","")
        try:
            valid=len(bytes.fromhex(key))==32
        except ValueError:
            valid=False
        if not valid: raise ValueError("Missing valid legacy mail key")
        data={"active":1,"keys":{"1":key}}
    else:
        data=json.loads(source.read_text(encoding="utf8"))
        if str(data["active"]) not in data["keys"]: raise ValueError("Invalid existing keyring")
    version=max(int(k) for k in data["keys"])+1
    data["keys"][str(version)]=secrets.token_hex(32)
    data["active"]=version
    save_new(output,json.dumps(data,indent=2).encode())
    print(f"Created keyring version {version}; previous keys retained")

if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source",type=Path)
    parser.add_argument("output",type=Path)
    parser.add_argument("--legacy-env",action="store_true")
    args=parser.parse_args()
    advance(args.source,args.output,args.legacy_env)
