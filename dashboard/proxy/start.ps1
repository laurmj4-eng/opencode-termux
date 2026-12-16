param(
  [switch]$Restart,
  [int]$Port = 8100
)

# Starts the zero-restart key pool proxy in the background.
# opencode talks to http://127.0.0.1:$Port/v1 and never needs a restart again.

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$log  = Join-Path $here 'proxy.out.log'
$err  = Join-Path $here 'proxy.err.log'

if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
  throw 'node is not on PATH'
}
if (-not (Test-Path -LiteralPath (Join-Path $here 'pool-proxy.mjs'))) {
  throw "pool-proxy.mjs not found in $here"
}

# Probe the health endpoint FIRST: Get-NetTCPConnection is flaky on Windows and
# previously made this script start a second instance that died on EADDRINUSE.
$already = $false
try {
  $h = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/__pool/health" -TimeoutSec 3
  $already = [bool]$h.ok
} catch { $already = $false }

if ($already -and -not $Restart) {
  Write-Host "[pool-proxy] already healthy on :$Port - use -Restart to replace"
  exit 0
}

$existing = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
if ($existing) {
  $proc = Get-Process -Id $existing.OwningProcess -ErrorAction SilentlyContinue
  if ($proc) {
    Write-Host "[pool-proxy] stopping pid $($proc.Id) on :$Port"
    Stop-Process -Id $proc.Id -Force
    Start-Sleep -Milliseconds 600
  }
}

$env:PORT = "$Port"
$p = Start-Process -FilePath node `
  -ArgumentList 'pool-proxy.mjs' `
  -WorkingDirectory $here `
  -WindowStyle Hidden `
  -PassThru `
  -RedirectStandardOutput $log `
  -RedirectStandardError $err

Start-Sleep -Seconds 2
if ($p.HasExited) {
  Write-Host "[pool-proxy] process exited immediately (exit=$($p.ExitCode)) - last stderr:"
  Get-Content -LiteralPath $err -Tail 8 -ErrorAction SilentlyContinue
  exit 1
}
try {
  $health = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/__pool/health" -TimeoutSec 5
  Write-Host "[pool-proxy] up on http://127.0.0.1:$Port/v1 (pid $($p.Id)) health=$($health.ok)"
} catch {
  Write-Host "[pool-proxy] started pid $($p.Id) but health check failed - see $err"
  exit 1
}
