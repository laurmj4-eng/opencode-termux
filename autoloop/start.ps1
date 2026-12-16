param(
  [switch]$DryRun,
  [switch]$SelfTest
)

$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot

if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'node_modules'))) {
  Write-Host '[autoloop] installing dependencies...'
  npm install --no-audit --no-fund
}

$extra = @()
if ($DryRun)   { $extra += '--dry-run' }
if ($SelfTest) { $extra += '--self-test' }

node supervisor.mjs config.json @extra
exit $LASTEXITCODE
