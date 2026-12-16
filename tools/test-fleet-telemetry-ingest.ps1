[CmdletBinding()]
param()

# P1.4 ingest contract test. Temp dir only; live piso-evidence/fleet untouched.

$ErrorActionPreference = 'Stop'
$ingest = Join-Path $PSScriptRoot 'fleet-telemetry-ingest.ps1'
$events = Join-Path $PSScriptRoot 'fleet-events.ps1'
$failures = 0
$enc = New-Object System.Text.UTF8Encoding($false)

function New-TestDir {
    $d = Join-Path $env:TEMP ('fleet-tel-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $d -Force | Out-Null
    return $d
}

function Report([string]$name, [bool]$ok) {
    if ($ok) { Write-Output "PASS $name" }
    else { Write-Output "FAIL $name"; $script:failures++ }
}

function Invoke-Script([string]$script, [string[]]$Params) {
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script) + $Params
    $out = & powershell @all 2>&1
    return [pscustomobject]@{ Out = @($out); Code = $LASTEXITCODE }
}

$d = New-TestDir
try {
    $telemetry = Join-Path $d 'telemetry.jsonl'
    $line1 = '{"ts":"2026-01-01T00:00:00Z","event":"telemetry.event","event_id":"telemetry-s1-event-1","data":{"session_id":"s1","hook":"event","tool":null,"call_id":null,"status":"idle","duration_ms":0,"args_redacted":{}}}'
    $line2 = '{"ts":"2026-01-01T00:00:01Z","event":"telemetry.event","event_id":"telemetry-s1-before-2","data":{"session_id":"s1","hook":"tool.execute.before","tool":"bash","call_id":"c1","status":"before","duration_ms":0,"args_redacted":{"command":"echo ok"}}}'
    $content = $line1 + "`n" + $line2 + "`n" + 'NOT JSON' + "`n"
    [IO.File]::WriteAllText($telemetry, $content, $enc)

    $r = Invoke-Script $ingest @('-Dir', $d, '-Once')
    $text = ($r.Out | ForEach-Object { $_.ToString() }) -join "`n"
    $appended = @([regex]::Matches($text, 'EVENT_APPENDED')).Count
    $invalid = @([regex]::Matches($text, 'TELEMETRY_INVALID line=\d+ reason=')).Count

    Report 'two-appended' (($appended -eq 2) -and ($text -match 'EVENT_APPENDED event_id=telemetry-s1-event-1') -and ($text -match 'EVENT_APPENDED event_id=telemetry-s1-before-2'))
    Report 'one-invalid' (($invalid -eq 1) -and ($text -match 'TELEMETRY_INVALID line=3 reason=json-parse'))
    Report 'invalid-exit-1' ($r.Code -eq 1)

    $v = Invoke-Script $events @('-Dir', $d, '-Validate')
    $vtext = ($v.Out | ForEach-Object { $_.ToString() }) -join ' '
    Report 'events-validate' (($v.Code -eq 0) -and ($vtext -match 'EVENT_VALID count=2'))

    $r2 = Invoke-Script $ingest @('-Dir', $d, '-Once')
    $text2 = ($r2.Out | ForEach-Object { $_.ToString() }) -join "`n"
    $log = Join-Path $d 'events.jsonl'
    $lines = @(Get-Content -LiteralPath $log)
    Report 'rerun-no-duplicates' (($r2.Code -eq 0) -and ($text2 -notmatch 'EVENT_APPENDED') -and ($lines.Count -eq 2))
    Report 'state-marker-created' (Test-Path -LiteralPath (Join-Path $d '.ingested'))

    # Truncation: a smaller replacement file must reset the offset, not skip lines.
    $d2 = Join-Path $d 'trunc'; New-Item -ItemType Directory -Path $d2 -Force | Out-Null
    $t2 = Join-Path $d2 'telemetry.jsonl'
    [IO.File]::WriteAllText($t2, ($line1 + "`n"), $enc)
    $null = Invoke-Script $ingest @('-Dir', $d2, '-Once')
    $short = '{"ts":"2026-01-01T00:00:02Z","event":"telemetry.event","event_id":"telemetry-short-2"}'
    [IO.File]::WriteAllText($t2, ($short + "`n"), $enc)
    $r3 = Invoke-Script $ingest @('-Dir', $d2, '-Once')
    $text3 = ($r3.Out | ForEach-Object { $_.ToString() }) -join "`n"
    $lines3 = @(Get-Content -LiteralPath (Join-Path $d2 'events.jsonl'))
    Report 'truncation-resets-offset' (($r3.Code -eq 0) -and ($text3 -match 'EVENT_APPENDED event_id=telemetry-short-2') -and ($lines3.Count -eq 2))

    # Retention: MaxBytes triggers a single rotation and resets state.
    $d3 = Join-Path $d 'retain'; New-Item -ItemType Directory -Path $d3 -Force | Out-Null
    $t3 = Join-Path $d3 'telemetry.jsonl'
    [IO.File]::WriteAllText($t3, ($line1 + "`n" + $line2 + "`n"), $enc)
    $r4 = Invoke-Script $ingest @('-Dir', $d3, '-Once', '-MaxBytes', '1')
    $text4 = ($r4.Out | ForEach-Object { $_.ToString() }) -join "`n"
    $lines4 = @(Get-Content -LiteralPath (Join-Path $d3 'events.jsonl'))
    $t3len = (Get-Item -LiteralPath $t3).Length
    Report 'retention-rotates' (($r4.Code -eq 0) -and ($text4 -match 'TELEMETRY_ROTATED') -and (Test-Path -LiteralPath (Join-Path $d3 'telemetry.jsonl.1')) -and ($t3len -eq 0) -and ($lines4.Count -eq 2))
} finally {
    if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
}

if ($failures -eq 0) {
    Write-Output 'RESULT PASS failures=0'
    exit 0
} else {
    Write-Output "RESULT FAIL failures=$failures"
    exit 1
}
