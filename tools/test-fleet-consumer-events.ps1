[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$invariant = [System.Globalization.CultureInfo]::InvariantCulture
$root = Split-Path -Parent $PSScriptRoot
$temp = Join-Path $env:TEMP ('fleet-consumer-events-' + [Guid]::NewGuid().ToString('N'))
$failures = 0

function Check([bool]$condition, [string]$label, $detail = '') {
    if ($condition) {
        Write-Output ('PASS ' + $label)
    } else {
        $script:failures++
        Write-Output ('FAIL ' + $label + ' ' + [string]$detail)
    }
}

function Write-Utf8([string]$path, [string]$text) {
    [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false)))
}

try {
    New-Item -ItemType Directory -Path $temp -Force | Out-Null
    $now = [DateTime]::UtcNow
    $ts = $now.ToString('o', $invariant)

    $progress = @(
        ('QUEUED ' + $ts + ' consumer-job'),
        ('START ' + $ts + ' consumer-job objective=consumer-events-test'),
        ('STEP 1 ' + $ts + ' noop')
    ) -join "`r`n"
    Write-Utf8 (Join-Path $temp 'consumer-job.progress') ($progress + "`r`n")

    $meta = [ordered]@{
        ts = $ts
        job_id = 'consumer-job'
        target = 'repo:test'
        slice = 'consumer events test'
        worker = 'test-worker'
        model = 'opencode/test-free'
        fallback_chain = @()
    } | ConvertTo-Json -Compress
    Write-Utf8 (Join-Path $temp 'consumer-job.meta.json') $meta

    $health = [ordered]@{
        status = 'alive'
        mode = 'once'
        ts = $ts
        pid = $PID
        persona = 'default'
        boss = 'web-lead'
        stale_minutes = 60
        interval_seconds = 15
    } | ConvertTo-Json -Compress
    Write-Utf8 (Join-Path $temp 'watchdog-health.json') $health

    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'fleet-progress-watchdog.ps1') `
        -Once -Dir $temp -Quiet -StaleMinutes 60 -IntervalSeconds 15 -Persona default -Boss web-lead -PlanId p1-events-v0 2>&1 | Out-Null
    $watchdogExit = $LASTEXITCODE

    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'fleet-boss-report.ps1') `
        -Dir $temp -Quiet -SinceMinutes 1 2>&1 | Out-Null
    $bossExit = $LASTEXITCODE

    $eventsPath = Join-Path $temp 'events.jsonl'
    Check (Test-Path -LiteralPath $eventsPath) 'events.jsonl created'
    $events = @()
    if (Test-Path -LiteralPath $eventsPath) {
        foreach ($line in @(Get-Content -LiteralPath $eventsPath)) {
            if (-not ([string]$line).Trim()) { continue }
            try { $events += ($line | ConvertFrom-Json) } catch { }
        }
    }

    $scans = @($events | Where-Object { $_.event -eq 'watchdog.scan' })
    Check ($scans.Count -ge 1) 'watchdog.scan emitted' ('count=' + $scans.Count + ' watchdog_exit=' + $watchdogExit)
    if ($scans.Count -ge 1) {
        Check ($scans[0].event_id -match '^[A-Za-z0-9._:-]+$') 'watchdog.scan event_id valid' $scans[0].event_id
        Check ($scans[0].status -eq 'scan') 'watchdog.scan status=scan' $scans[0].status
        Check ($null -ne $scans[0].data.files) 'watchdog.scan carries file count' ($scans[0].data | ConvertTo-Json -Compress)
    }

    $bossStates = @($events | Where-Object { $_.event -eq 'boss.state' })
    Check ($bossStates.Count -ge 1) 'boss.state emitted' ('count=' + $bossStates.Count + ' boss_exit=' + $bossExit)
    if ($bossStates.Count -ge 1) {
        Check ($bossStates[0].event_id -match '^[A-Za-z0-9._:-]+$') 'boss.state event_id valid' $bossStates[0].event_id
        Check ($bossStates[0].status -in @('idle', 'attention')) 'boss.state status valid' $bossStates[0].status
        Check ($null -ne $bossStates[0].data.needs_action) 'boss.state carries needs_action' ($bossStates[0].data | ConvertTo-Json -Compress)
    }

    $validateOut = @(& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'fleet-events.ps1') -Validate -Dir $temp 2>&1)
    Check ($LASTEXITCODE -eq 0) 'temp events validate' (($validateOut | Out-String).Trim())
} catch {
    $script:failures++
    Write-Output ('FAIL unhandled ' + $_.Exception.Message)
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:failures -eq 0) {
    Write-Output 'CONSUMER EVENTS PASS'
    exit 0
}
Write-Output ('CONSUMER EVENTS FAIL failures=' + $script:failures)
exit 1
