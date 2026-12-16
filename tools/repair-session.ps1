<#
.SYNOPSIS
  Repairs OpenCode sessions stuck in compaction loops or token limit traps.
.EXAMPLE
  .\tools\repair-session.ps1 -All
  .\tools\repair-session.ps1 -SessionTitle "Greeting opener"
#>
param(
    [string]$SessionTitle = "",
    [string]$SessionId = "",
    [switch]$All
)

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$pyScript = Join-Path $scriptDir "repair-session.py"

$pyExe = (Get-Command python -ErrorAction SilentlyContinue).Source
if (-not $pyExe) {
    Write-Error "Python executable not found in PATH."
    exit 1
}

$pyArgs = @($pyScript)
if ($All) { $pyArgs += "--all" }
if ($SessionTitle) { $pyArgs += @("--title", $SessionTitle) }
if ($SessionId) { $pyArgs += @("--sid", $SessionId) }

& $pyExe @pyArgs
if ($LASTEXITCODE -eq 0) {
    Write-Host "[OK] Session repair complete." -ForegroundColor Green
} else {
    Write-Error "Session repair exited with code $LASTEXITCODE"
}
