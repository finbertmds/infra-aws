<#
.SYNOPSIS
  Plan (and optionally apply) one environment. NEVER runs apply unless -Apply is given,
  and asks for an explicit confirmation of the environment name before applying.
.EXAMPLE
  .\scripts\deploy.ps1 -Environment dev                # build + terraform plan only
  .\scripts\deploy.ps1 -Environment dev -Apply          # plan, confirm, apply the saved plan
.NOTES
  Prerequisites: AWS credentials (profile/SSO) for the target account, infra/environments/<env>/
  backend.hcl and terraform.tfvars created from the *.example files.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateSet("dev", "stg", "prd")][string]$Environment,
    [switch]$Apply
)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$EnvDir = Join-Path $Root "infra\environments\$Environment"

foreach ($f in @("backend.hcl", "terraform.tfvars")) {
    if (-not (Test-Path (Join-Path $EnvDir $f))) { throw "Missing $EnvDir\$f (copy from $f.example)" }
}

& (Join-Path $PSScriptRoot "build.ps1") -SkipTerraform

terraform -chdir="$EnvDir" init -input=false -backend-config=backend.hcl
if ($LASTEXITCODE -ne 0) { throw "terraform init failed" }
terraform -chdir="$EnvDir" plan -input=false -out=tfplan
if ($LASTEXITCODE -ne 0) { throw "terraform plan failed" }

if (-not $Apply) {
    Write-Host "Plan saved to $EnvDir\tfplan. Re-run with -Apply to apply it."
    return
}
$answer = Read-Host "Type the environment name ($Environment) to apply this plan"
if ($answer -ne $Environment) { throw "Aborted." }
terraform -chdir="$EnvDir" apply -input=false tfplan
if ($LASTEXITCODE -ne 0) { throw "terraform apply failed" }
Write-Host "Applied. Next: put the TiDB secret value, run sql/ migrations, upload the CA (docs/08_deployment_guide.md)."
