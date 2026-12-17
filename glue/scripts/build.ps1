<#
.SYNOPSIS
  Static checks + packaging. Does not touch AWS.
    1. Python syntax for Python 3.9 (Glue Python Shell) and 3.13 (Glue 6.0)
    2. config-derived SQL is up to date
    3. wheels (dist/)
    4. terraform fmt -check, init -backend=false, validate (all environments + bootstrap)
#>
[CmdletBinding()]
param([switch]$SkipTerraform)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$Py = Join-Path $Root ".venv\Scripts\python.exe"
if (-not (Test-Path $Py)) { throw "Run .\scripts\setup.ps1 first" }
Set-Location $Root

Write-Host "== Python syntax (3.9 / 3.13 grammar)"
& $Py -B (Join-Path $Root "scripts\check_syntax.py")
if ($LASTEXITCODE -ne 0) { throw "syntax check failed" }

Write-Host "== Generated SQL up to date"
& $Py -B scripts\render_sql.py --check
if ($LASTEXITCODE -ne 0) { throw "run .\scripts\generate-sample-data.ps1 (render_sql) and commit" }

Write-Host "== Package"
& (Join-Path $PSScriptRoot "package-library.ps1")

if (-not $SkipTerraform) {
    Write-Host "== Terraform"
    terraform -chdir=infra fmt -check -recursive
    if ($LASTEXITCODE -ne 0) { throw "terraform fmt -check failed (run terraform fmt -recursive infra)" }
    foreach ($dir in @("environments\dev", "environments\stg", "environments\prd", "bootstrap")) {
        terraform -chdir="infra\$dir" init -backend=false -input=false | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "terraform init failed in $dir" }
        terraform -chdir="infra\$dir" validate
        if ($LASTEXITCODE -ne 0) { throw "terraform validate failed in $dir" }
    }
}
Write-Host "Build OK"
