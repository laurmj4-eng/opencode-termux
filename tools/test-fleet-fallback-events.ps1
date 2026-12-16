[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$fallbackScript = Join-Path $PSScriptRoot 'fleet-fallback.ps1'
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

$script:failures = 0
$script:tempDirs = @()

function New-TestDir([string]$name) {
    $d = Join-Path $env:TEMP ('fleet-fallback-ev-' + $name + '-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $d -Force | Out-Null
    $script:tempDirs += $d
    return $d
}

function Write-TextNoBom([string]$path, [string]$text) {
    [IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false)))
}

function Run-Fallback([string[]]$params) {
    $out = @()
    try {
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $fallbackScript @params 2>&1
    } catch {
        $out = @($out) + @('REDIRECT-ERROR ' + $_.Exception.Message)
    }
    $code = $LASTEXITCODE
    return @{ code = $code; text = ($out -join "`n"); lines = @($out) }
}

function Check([string]$name, [bool]$ok, [string]$detail) {
    if ($ok) {
        Write-Output ('PASS ' + $name)
    } else {
        Write-Output ('FAIL ' + $name + ' :: ' + $detail)
        $script:failures++
    }
}

function Write-Setup([string]$dir, [string]$taskId, [string[]]$chain, [bool]$cooled) {
    $ts = [DateTime]::UtcNow.ToString('o', $invariant)

    $progress = Join-Path $dir ($taskId + '.progress')
    Write-TextNoBom $progress ("QUEUED $ts $taskId`r`n")

    $meta = [ordered]@{
        target = 'http://127.0.0.1:8080'
        slice = 'P1.1'
        plan_id = 'p1-events-v0'
        fallback_chain = @($chain)
    }
    $metaPath = Join-Path $dir ($taskId + '.meta.json')
    Write-TextNoBom $metaPath ($meta | ConvertTo-Json -Depth 8)

    $models = [ordered]@{}
    foreach ($hop in $chain) {
        $parts = ([string]$hop).Split('/', 2)
        $modelName = if ($parts.Count -eq 2) { $parts[1] } else { [string]$hop }
        if ($cooled) {
            $models[$modelName] = [ordered]@{
                status = 'cooled'
                reason = 'test'
                updated_at = $ts
                cooldown_until = [DateTime]::UtcNow.AddMinutes(30).ToString('o', $invariant)
            }
        } else {
            $models[$modelName] = [ordered]@{ status = 'available'; reason = ''; updated_at = $ts }
        }
    }
    $reg = [ordered]@{ version = 1; updated_at = $ts; models = $models }
    $regPath = Join-Path $dir 'models.json'
    Write-TextNoBom $regPath ($reg | ConvertTo-Json -Depth 8)

    return @{ progress = $progress; meta = $metaPath; registry = $regPath }
}

function Read-Events([string]$dir) {
    $p = Join-Path $dir 'events.jsonl'
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    $lines = @(Get-Content -LiteralPath $p | Where-Object { $_ -and $_.Trim() })
    $parsed = @()
    foreach ($l in $lines) { $parsed += ($l | ConvertFrom-Json) }
    return ,$parsed
}

function Get-Event([object[]]$events, [string]$name) {
    foreach ($e in $events) { if ($e.event -eq $name) { return $e } }
    return $null
}

try {
    # ---------------------------------------------------------------- case 1
    # Dry-run appends fallback.ran status=dry-run and preserves [DRY-RUN] stdout.
    $dir = New-TestDir 'dryrun'
    $s = Write-Setup $dir 'job1' @('w1/m1', 'w2/m2') $false
    $r = Run-Fallback @('-TaskId', 'job1', '-Progress', $s.progress, '-Meta', $s.meta,
                        '-Registry', $s.registry, '-Dir', $dir, '-Attempt', '1',
                        '-Agent', 'w1', '-Model', 'm1', '-DryRun')
    Check 'dryrun-exit0' ($r.code -eq 0) "code=$($r.code) text=$($r.text)"
    Check 'dryrun-preserves-dryrun-line' ($r.text -match '\[DRY-RUN\] worker=w1 model=m1 task=job1 attempt=1') $r.text
    $events = Read-Events $dir
    $e = Get-Event $events 'fallback.ran'
    Check 'dryrun-event-present' ($null -ne $e) "events=$($events.Count)"
    Check 'dryrun-event-status' ($null -ne $e -and $e.status -eq 'dry-run') ([string]$(if ($e) { $e.status } else { 'none' }))
    Check 'dryrun-event-detail' ($null -ne $e -and $e.detail -eq 'attempt=1') ([string]$(if ($e) { $e.detail } else { 'none' }))

    # ---------------------------------------------------------------- case 2
    # Event carries job_id/plan_id/target/slice/worker/model and data fields.
    $dir = New-TestDir 'fields'
    $s = Write-Setup $dir 'job2' @('wA/mA') $false
    $r = Run-Fallback @('-TaskId', 'job2', '-Progress', $s.progress, '-Meta', $s.meta,
                        '-Registry', $s.registry, '-Dir', $dir, '-Attempt', '1',
                        '-Agent', 'wA', '-Model', 'mA', '-DryRun')
    Check 'fields-exit0' ($r.code -eq 0) "code=$($r.code) text=$($r.text)"
    $events = Read-Events $dir
    $e = Get-Event $events 'fallback.ran'
    Check 'fields-event-present' ($null -ne $e) "events=$($events.Count)"
    if ($null -ne $e) {
        Check 'fields-job-id' ($e.job_id -eq 'job2') ([string]$e.job_id)
        Check 'fields-plan-id' ($e.plan_id -eq 'p1-events-v0') ([string]$e.plan_id)
        Check 'fields-target' ($e.target -eq 'http://127.0.0.1:8080') ([string]$e.target)
        Check 'fields-slice' ($e.slice -eq 'P1.1') ([string]$e.slice)
        Check 'fields-worker' ($e.worker -eq 'wA') ([string]$e.worker)
        Check 'fields-model' ($e.model -eq 'mA') ([string]$e.model)
        Check 'fields-event-id' ($e.event_id -match '^job2-fallback-1-\d+$') ([string]$e.event_id)
        Check 'fields-required-ts' (-not [string]::IsNullOrWhiteSpace([string]$e.ts)) ([string]$e.ts)
        $dataOk = ($e.data.attempt -eq 1) -and
                  ($e.data.previous_model -eq 'mA') -and
                  ($e.data.previous_worker -eq 'wA') -and
                  (@($e.data.fallback_chain).Count -eq 1)
        Check 'fields-data' $dataOk ($e.data | ConvertTo-Json -Compress)
    }

    # ---------------------------------------------------------------- case 3
    # Exactly one event per run (no MarkFailed, no model.cooled noise).
    $dir = New-TestDir 'oneevent'
    $s = Write-Setup $dir 'job3' @('w/m') $false
    $r = Run-Fallback @('-TaskId', 'job3', '-Progress', $s.progress, '-Meta', $s.meta,
                        '-Registry', $s.registry, '-Dir', $dir, '-Attempt', '1',
                        '-Agent', 'w', '-Model', 'm', '-DryRun')
    Check 'oneevent-exit0' ($r.code -eq 0) "code=$($r.code) text=$($r.text)"
    $events = Read-Events $dir
    Check 'oneevent-count' ($events.Count -eq 1) "count=$($events.Count)"
    Check 'oneevent-is-fallback-ran' ($events.Count -eq 1 -and $events[0].event -eq 'fallback.ran') ([string]$(if ($events.Count) { $events[0].event } else { 'none' }))

    # ---------------------------------------------------------------- case 4
    # All cooled chain -> [BLOCKED] models exhausted, exit 1, job.blocked event.
    $dir = New-TestDir 'blocked'
    $s = Write-Setup $dir 'job4' @('w1/m1', 'w2/m2') $true
    $r = Run-Fallback @('-TaskId', 'job4', '-Progress', $s.progress, '-Meta', $s.meta,
                        '-Registry', $s.registry, '-Dir', $dir, '-Attempt', '2')
    Check 'blocked-exit1' ($r.code -eq 1) "code=$($r.code) text=$($r.text)"
    Check 'blocked-stdout-exact' ($r.text -match '\[BLOCKED\] models exhausted') $r.text
    $events = Read-Events $dir
    $e = Get-Event $events 'job.blocked'
    Check 'blocked-event-present' ($null -ne $e) "events=$($events.Count)"
    if ($null -ne $e) {
        Check 'blocked-event-status' ($e.status -eq 'blocked') ([string]$e.status)
        Check 'blocked-event-detail' ($e.detail -eq 'models exhausted') ([string]$e.detail)
        Check 'blocked-event-job-id' ($e.job_id -eq 'job4') ([string]$e.job_id)
        $dataOk = ($e.data.attempt -eq 2) -and (@($e.data.fallback_chain).Count -eq 2)
        Check 'blocked-event-data' $dataOk ($e.data | ConvertTo-Json -Compress)
    }
    Check 'blocked-no-fallback-ran' ($null -eq (Get-Event $events 'fallback.ran')) "events=$($events.Count)"

    # ---------------------------------------------------------------- case 5
    # Event write failure does not change fallback stdout or exit code.
    $dir = New-TestDir 'eventfail'
    $s = Write-Setup $dir 'job5' @('w/m') $false
    New-Item -ItemType Directory -Path (Join-Path $dir 'events.jsonl') -Force | Out-Null
    $r = Run-Fallback @('-TaskId', 'job5', '-Progress', $s.progress, '-Meta', $s.meta,
                        '-Registry', $s.registry, '-Dir', $dir, '-Attempt', '1',
                        '-Agent', 'w', '-Model', 'm', '-DryRun')
    Check 'eventfail-exit0' ($r.code -eq 0) "code=$($r.code) text=$($r.text)"
    Check 'eventfail-preserves-dryrun' ($r.text -match '\[DRY-RUN\] worker=w model=m task=job5 attempt=1') $r.text
    Check 'eventfail-no-error-leak' ($r.text -notmatch 'EVENT_IO_ERROR|EVENT_INVALID|UnauthorizedAccessException|REDIRECT-ERROR') $r.text

    # ---------------------------------------------------------------- case 6
    # Non-dry-run emits status=ran using a stub launcher (opencode is never launched).
    $dir = New-TestDir 'ran'
    $s = Write-Setup $dir 'job6' @('w/m') $false
    $stub = Join-Path $dir 'fake-launcher.ps1'
    Write-TextNoBom $stub "param([string]`$Persona, [Parameter(ValueFromRemainingArguments=`$true)]`$Rest)`nexit 0`n"
    $r = Run-Fallback @('-TaskId', 'job6', '-Progress', $s.progress, '-Meta', $s.meta,
                        '-Registry', $s.registry, '-Dir', $dir, '-Attempt', '1',
                        '-Agent', 'w', '-Model', 'm', '-Opencode', $stub)
    Check 'ran-exit0' ($r.code -eq 0) "code=$($r.code) text=$($r.text)"
    $events = Read-Events $dir
    $e = Get-Event $events 'fallback.ran'
    Check 'ran-event-present' ($null -ne $e) "events=$($events.Count)"
    Check 'ran-event-status' ($null -ne $e -and $e.status -eq 'ran') ([string]$(if ($e) { $e.status } else { 'none' }))

    if ($script:failures -gt 0) {
        Write-Output ('RESULT FAIL failures=' + $script:failures)
        exit 1
    }
    Write-Output 'RESULT PASS failures=0'
    exit 0
} finally {
    foreach ($d in $script:tempDirs) {
        if (Test-Path -LiteralPath $d) {
            Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
