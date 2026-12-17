<#
.SYNOPSIS
  Build the wheels uploaded to s3://<etl-bucket>/libraries/ by Terraform:
    dist/etl_framework-<ver>-py3-none-any.whl   (this repository, pure Python)
    dist/PyMySQL-1.1.1-py3-none-any.whl          (pure Python, works on Python 3.9 - 3.13)
  Glue jobs run without internet access, so every dependency is shipped as a wheel.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$Py = Join-Path $Root ".venv\Scripts\python.exe"
if (-not (Test-Path $Py)) { throw "Run .\scripts\setup.ps1 first" }

Set-Location $Root
if (Test-Path "dist") { Remove-Item -Recurse -Force "dist" }
New-Item -ItemType Directory -Force "dist" | Out-Null

& $Py -m pip wheel . --disable-pip-version-check --no-deps -q -w dist
if ($LASTEXITCODE -ne 0) { throw "building etl_framework wheel failed" }
& $Py -m pip download "PyMySQL==1.1.1" --disable-pip-version-check --no-deps --only-binary=:all: -q -d dist
if ($LASTEXITCODE -ne 0) { throw "downloading PyMySQL wheel failed" }

foreach ($d in @("build", "src\etl_framework.egg-info")) {
    if (Test-Path $d) { Remove-Item -Recurse -Force $d }
}
foreach ($f in Get-ChildItem dist) {
    Write-Host ("{0}  {1:N0} bytes" -f $f.Name, $f.Length)
}
