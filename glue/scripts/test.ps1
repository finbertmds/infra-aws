<#
.SYNOPSIS
  Run the tests that work without AWS.
.PARAMETER Integration
  Also run tests/integration against a LOCAL TiDB (docker compose ... up -d tidb).
  Requires $env:TIDB_HOST; the test database name must start with etl_it / etl_local.
.PARAMETER Terraform
  Also run the offline Terraform tests (mocked AWS provider).
#>
[CmdletBinding()]
param([switch]$Integration, [switch]$Terraform)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$Py = Join-Path $Root ".venv\Scripts\python.exe"
if (-not (Test-Path $Py)) { throw "Run .\scripts\setup.ps1 first" }
Set-Location $Root

$pytestArgs = @("-B", "-m", "pytest", "-p", "no:cacheprovider", "-q", "tests\unit")
if ($Integration) {
    if (-not $env:TIDB_HOST) { throw "Set `$env:TIDB_HOST (local TiDB only)" }
    $pytestArgs += "tests\integration"
}
& $Py @pytestArgs
if ($LASTEXITCODE -ne 0) { throw "pytest failed" }

if ($Terraform) {
    terraform -chdir=infra\modules\platform init -input=false | Out-Null
    terraform -chdir=infra\modules\platform test
    if ($LASTEXITCODE -ne 0) { throw "terraform test failed" }
}
