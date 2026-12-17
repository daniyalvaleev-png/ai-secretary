# Requires PowerShell 7+ and Python 3.13 (py launcher, or python on Linux).
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    if (Get-Command py -ErrorAction SilentlyContinue) {
        & py -3.13 ./ops/manage.py @args
    } else {
        & python ./ops/manage.py @args
    }
    exit $LASTEXITCODE
} finally {
    Pop-Location
}
