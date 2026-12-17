<#
.SYNOPSIS
  Create the local Python environment (.venv) and check the toolchain.
.EXAMPLE
  .\scripts\setup.ps1
#>
[CmdletBinding()]
param(
    [string]$Python = "python"
)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

if (-not (Test-Path ".venv")) {
    & $Python -m venv .venv
    if ($LASTEXITCODE -ne 0) { throw "python -m venv failed" }
}
$Py = Join-Path $Root ".venv\Scripts\python.exe"
& $Py -m pip install --disable-pip-version-check -q -r requirements-dev.txt
if ($LASTEXITCODE -ne 0) { throw "pip install failed" }

Write-Host "Python   : $(& $Py --version)"
foreach ($tool in @("terraform", "docker", "aws", "java")) {
    $cmd = Get-Command $tool -ErrorAction SilentlyContinue
    if ($cmd) { Write-Host ("{0,-9}: {1}" -f $tool, $cmd.Source) }
    else { Write-Warning "$tool not found (needed for: terraform=infra, docker=local TiDB/Glue, aws=deploy, java=local Spark)" }
}
Write-Host "Setup done. Next: .\scripts\test.ps1"
