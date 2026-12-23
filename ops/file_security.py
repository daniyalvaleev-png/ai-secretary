"""Restrict explicit managed files/directories to the current OS account."""
import os
import shutil
import subprocess
from pathlib import Path

def require_space(path, minimum):
    if shutil.disk_usage(path).free < minimum:
        raise RuntimeError("Insufficient free disk space; free space manually before this operation")

def protect(path, directory=False):
    path=Path(path)
    if path.is_symlink() or path.is_junction() or not (path.is_dir() if directory else path.is_file()):
        raise ValueError("Expected a regular managed path")
    if os.name!="nt":
        path.chmod(0o700 if directory else 0o600)
        if path.stat().st_mode & 0o077:
            raise RuntimeError("Could not restrict managed permissions")
        return
    # Build a protected DACL with one explicit identity. Use a literal path
    # supplied via an environment variable, never interpolate a shell command.
    env=dict(os.environ, AISEC_ACL_PATH=str(path.resolve()), AISEC_ACL_DIRECTORY="1" if directory else "0")
    command=r"""
$ErrorActionPreference='Stop'
$account=[System.Security.Principal.WindowsIdentity]::GetCurrent().User
$p=$env:AISEC_ACL_PATH
$acl=if($env:AISEC_ACL_DIRECTORY -eq '1'){[System.Security.AccessControl.DirectorySecurity]::new()}else{[System.Security.AccessControl.FileSecurity]::new()}
$acl.SetAccessRuleProtection($true,$false)
$inheritance=if($env:AISEC_ACL_DIRECTORY -eq '1'){[System.Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit'}else{[System.Security.AccessControl.InheritanceFlags]::None}
$rule=[System.Security.AccessControl.FileSystemAccessRule]::new($account,'FullControl',$inheritance,'None','Allow')
$acl.AddAccessRule($rule)
if($env:AISEC_ACL_DIRECTORY -eq '1'){
 [System.IO.FileSystemAclExtensions]::SetAccessControl([System.IO.DirectoryInfo]::new($p),$acl)
}else{
 [System.IO.FileSystemAclExtensions]::SetAccessControl([System.IO.FileInfo]::new($p),$acl)
}
$after=Get-Acl -LiteralPath $p
if(!$after.AreAccessRulesProtected -or $after.Access.Count -ne 1 -or $after.Access[0].IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value -ne $account.Value){throw 'ACL verification failed'}
"""
    subprocess.run([shutil.which("pwsh") or "powershell.exe","-NoProfile","-NonInteractive","-Command",command],env=env,check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)


if __name__=="__main__":
    import argparse
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path",type=Path)
    parser.add_argument("--directory",action="store_true")
    args=parser.parse_args()
    protect(args.path,directory=args.directory)
    print("Managed permissions restricted")
