<#
.SYNOPSIS
  Regenerate the synthetic sample data (sample_data/) and the config-derived SQL.
.PARAMETER Large
  Also write N extra POS lines to sample_data/pos_transaction/generated/ (not committed).
#>
[CmdletBinding()]
param([int]$Large = 0)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$Py = Join-Path $Root ".venv\Scripts\python.exe"
if (-not (Test-Path $Py)) { $Py = "python" }

$argsList = @("-B", (Join-Path $Root "scripts\generate_sample_data.py"))
if ($Large -gt 0) { $argsList += @("--large", $Large) }
& $Py @argsList
if ($LASTEXITCODE -ne 0) { throw "sample data generation failed" }
& $Py -B (Join-Path $Root "scripts\render_sql.py")
if ($LASTEXITCODE -ne 0) { throw "render_sql failed" }
