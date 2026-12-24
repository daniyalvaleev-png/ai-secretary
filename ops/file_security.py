"""Restrict explicit managed files/directories to the current OS account."""
from contextlib import contextmanager
import os
import shutil
import subprocess
from pathlib import Path


def require_space(path, minimum):
    if shutil.disk_usage(path).free < minimum:
        raise RuntimeError("Insufficient free disk space; free space manually before this operation")


@contextmanager
def acquire_db_lock(db_path):
    """Acquire the same non-blocking exclusive process lock used by Core (<db>.lock)."""
    lock_path = Path(str(db_path) + ".lock")
    fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        if os.name == "nt":
            import msvcrt
            try:
                os.lseek(fd, 0, os.SEEK_SET)
                msvcrt.locking(fd, msvcrt.LK_NBLCK, 1)
            except OSError:
                raise RuntimeError("Database is in use by a running Core process; stop Core first") from None
        else:
            import fcntl
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                raise RuntimeError("Database is in use by a running Core process; stop Core first") from None
        try:
            yield lock_path
        finally:
            if os.name == "nt":
                import msvcrt
                os.lseek(fd, 0, os.SEEK_SET)
                msvcrt.locking(fd, msvcrt.LK_UNLCK, 1)
            else:
                import fcntl
                fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        os.close(fd)


def protect(path, directory=False):
    path = Path(path)
    if path.is_symlink() or path.is_junction() or not (path.is_dir() if directory else path.is_file()):
        raise ValueError("Expected a regular managed path")
    if os.name != "nt":
        path.chmod(0o700 if directory else 0o600)
        if path.stat().st_mode & 0o077:
            raise RuntimeError("Could not restrict managed permissions")
        return
    # Build a protected DACL with one explicit identity. Use a literal path
    # supplied via an environment variable, never interpolate a shell command.
    # Supports both PowerShell 7 (.NET FileSystemAclExtensions) and Windows PowerShell 5.1.
    env = dict(os.environ, AISEC_ACL_PATH=str(path.resolve()), AISEC_ACL_DIRECTORY="1" if directory else "0")
    command = r"""
$ErrorActionPreference='Stop'
$account=[System.Security.Principal.WindowsIdentity]::GetCurrent().User
$p=$env:AISEC_ACL_PATH
$isDir=$env:AISEC_ACL_DIRECTORY -eq '1'
$acl=if($isDir){[System.Security.AccessControl.DirectorySecurity]::new()}else{[System.Security.AccessControl.FileSecurity]::new()}
$acl.SetAccessRuleProtection($true,$false)
$inheritance=if($isDir){[System.Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit'}else{[System.Security.AccessControl.InheritanceFlags]::None}
$rule=[System.Security.AccessControl.FileSystemAccessRule]::new($account,'FullControl',$inheritance,'None','Allow')
$acl.AddAccessRule($rule)
$info=if($isDir){[System.IO.DirectoryInfo]::new($p)}else{[System.IO.FileInfo]::new($p)}
$ext='System.IO.FileSystemAclExtensions' -as [type]
if($ext){
  $ext::SetAccessControl($info,$acl)
}else{
  $info.SetAccessControl($acl)
}
$after=Get-Acl -LiteralPath $p
if(!$after.AreAccessRulesProtected -or $after.Access.Count -ne 1 -or $after.Access[0].IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value -ne $account.Value){throw 'ACL verification failed'}
"""
    subprocess.run([shutil.which("pwsh") or "powershell.exe", "-NoProfile", "-NonInteractive", "-Command", command], env=env, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    parser.add_argument("--directory", action="store_true")
    args = parser.parse_args()
    protect(args.path, directory=args.directory)
    print("Managed permissions restricted")
