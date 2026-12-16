[CmdletBinding()]
param()

# P2 live-ingest test: start the wrapper once, wait, and verify the marker/event.
# Temp dir only; no live fleet state touched.

$ErrorActionPreference = 'Stop'
$wrapper = Join-Path $PSScriptRoot 'start-fleet-telemetry-ingest.ps1'
$failures = 0
$enc = New-Object System.Text.UTF8Encoding($false)

function Report([string]$name, [bool]$ok) {
    if ($ok) { Write-Output "PASS $name" }
    else { Write-Output "FAIL $name"; $script:failures++ }
}

function Invoke-Script([string]$script, [string[]]$Params) {
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script) + $Params
    $out = & powershell @all 2>&1
    return [pscustomobject]@{ Out = @($out); Code = $LASTEXITCODE; Text = ((@($out) | ForEach-Object { [string]$_ }) -join "`n") }
}

$d = Join-Path $env:TEMP ('fleet-telemetry-live-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $d -Force | Out-Null
try {
    $line = '{"ts":"2026-01-01T00:00:00Z","event":"telemetry.event","event_id":"telemetry-live-1","data":{"hook":"test"}}'
    [IO.File]::WriteAllText((Join-Path $d 'telemetry.jsonl'), ($line + "`n"), $enc)

    $r = Invoke-Script $wrapper @('-Dir', $d, '-Once', '-Wait')
    Report 'wrapper-exit-0' (($r.Code -eq 0) -and ($r.Text -match 'TELEMETRY_INGEST_EXIT code=0'))
    Report 'wrapper-marker-created' (Test-Path -LiteralPath (Join-Path $d '.ingested'))
    $lines = @(Get-Content -LiteralPath (Join-Path $d 'events.jsonl'))
    Report 'wrapper-event-appended' (($lines.Count -eq 1) -and ($lines[0] -match 'telemetry-live-1'))
} catch {
    Write-Output ('FAIL unexpected: ' + $_.Exception.Message)
    $script:failures++
} finally {
    if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($script:failures -eq 0) {
    Write-Output 'RESULT PASS failures=0'
    exit 0
}
Write-Output ('RESULT FAIL failures=' + $script:failures)
exit 1
