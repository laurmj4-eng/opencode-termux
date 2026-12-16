[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$jobScript = Join-Path $PSScriptRoot 'fleet-job.ps1'
$hbScript = Join-Path $PSScriptRoot 'fleet-heartbeat.ps1'
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

$script:failures = 0
$script:tempDirs = @()

function New-TestDir([string]$name) {
    $d = Join-Path ([IO.Path]::GetTempPath()) ('fleet-producer-events-' + $name + '-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $d -Force | Out-Null
    $script:tempDirs += $d
    return $d
}

function Run-PS([string]$script, [string[]]$params) {
    $out = @()
    try {
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $script @params 2>&1
    } catch {
        $out = @($out) + @('REDIRECT-ERROR ' + $_.Exception.Message)
    }
    $code = $LASTEXITCODE
    return @{ code = $code; text = ($out -join "`n") }
}

function Check([string]$name, [bool]$ok, [string]$detail) {
    if ($ok) {
        Write-Output ('PASS ' + $name)
    } else {
        Write-Output ('FAIL ' + $name + ' :: ' + $detail)
        $script:failures++
    }
}

function Read-Events([string]$dir) {
    $p = Join-Path $dir 'events.jsonl'
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    $lines = @(Get-Content -LiteralPath $p | Where-Object { $_ -and $_.Trim() })
    $parsed = @()
    foreach ($l in $lines) {
        $parsed += ($l | ConvertFrom-Json)
    }
    return ,$parsed
}

function Get-Event([object[]]$events, [string]$name) {
    foreach ($e in $events) {
        if ($e.event -eq $name) { return $e }
    }
    return $null
}

try {
    # case 1: meta creation emits job.created
    $dir = New-TestDir 'created'
    $r = Run-PS $jobScript @('-TaskId', 'job1', '-Target', 't', '-Slice', 's', '-Dir', $dir, '-PlanId', 'plan1', '-Model', 'm1', '-Worker', 'w1')
    Check 'created-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $events = Read-Events $dir
    $e = Get-Event $events 'job.created'
    Check 'created-event-present' ($null -ne $e) ("events=" + $events.Count)
    if ($null -ne $e) {
        Check 'created-name' ($e.event -eq 'job.created') $e.event
        Check 'created-jobid' ($e.job_id -eq 'job1') ([string]$e.job_id)
        Check 'created-planid' ($e.plan_id -eq 'plan1') ([string]$e.plan_id)
        Check 'created-taskid' ($e.task_id -eq 'job1') ([string]$e.task_id)
        Check 'created-model' ($e.model -eq 'm1') ([string]$e.model)
        Check 'created-status' ($e.status -eq 'created') ([string]$e.status)
        Check 'created-data-dir' ($e.data.dir -eq [IO.Path]::GetFullPath($dir)) ([string]$e.data.dir)
    }

    # case 2: binding emits job.assigned
    $dir = New-TestDir 'assigned'
    $r = Run-PS $jobScript @('-TaskId', 'job2', '-Target', 't', '-Slice', 's', '-Dir', $dir, '-TaskSessionId', 'sess2', '-PlanId', 'plan2', '-Model', 'm2')
    Check 'assigned-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $events = Read-Events $dir
    $e = Get-Event $events 'job.assigned'
    Check 'assigned-event-present' ($null -ne $e) ("events=" + $events.Count)
    if ($null -ne $e) {
        Check 'assigned-status' ($e.status -eq 'assigned') ([string]$e.status)
        Check 'assigned-taskid' ($e.task_id -eq 'sess2') ([string]$e.task_id)
        Check 'assigned-jobid' ($e.job_id -eq 'job2') ([string]$e.job_id)
    }
    $created = Get-Event $events 'job.created'
    Check 'assigned-created-also' ($null -ne $created) 'job.created missing'

    # case 3: START -> job.started
    $dir = New-TestDir 'started'
    $r = Run-PS $jobScript @('-TaskId', 'job3', '-Target', 't', '-Slice', 's', '-Dir', $dir, '-PlanId', 'plan3', '-Model', 'm3')
    $r = Run-PS $hbScript @('-TaskId', 'job3', '-Event', 'START', '-Dir', $dir, '-Command', 'do thing')
    Check 'started-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $events = Read-Events $dir
    $e = Get-Event $events 'job.started'
    Check 'started-event-present' ($null -ne $e) ("events=" + $events.Count)
    if ($null -ne $e) {
        Check 'started-status' ($e.status -eq 'started') ([string]$e.status)
        Check 'started-model' ($e.model -eq 'm3') ([string]$e.model)
        Check 'started-planid' ($e.plan_id -eq 'plan3') ([string]$e.plan_id)
    }

    # case 4: STEP -> job.step
    $dir = New-TestDir 'step'
    $r = Run-PS $jobScript @('-TaskId', 'job4', '-Target', 't', '-Slice', 's', '-Dir', $dir, '-PlanId', 'plan4', '-Model', 'm4')
    $r = Run-PS $hbScript @('-TaskId', 'job4', '-Event', 'STEP', '-Dir', $dir, '-Command', 'step cmd', '-Step', '2')
    Check 'step-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $events = Read-Events $dir
    $e = Get-Event $events 'job.step'
    Check 'step-event-present' ($null -ne $e) ("events=" + $events.Count)
    if ($null -ne $e) {
        Check 'step-status' ($e.status -eq 'step') ([string]$e.status)
        Check 'step-step' ([int]$e.step -eq 2) ([string]$e.step)
        Check 'step-data-command' ($e.data.command -eq 'step cmd') ([string]$e.data.command)
    }

    # case 5: DONE -> job.done
    $dir = New-TestDir 'done'
    $r = Run-PS $jobScript @('-TaskId', 'job5', '-Target', 't', '-Slice', 's', '-Dir', $dir, '-PlanId', 'plan5', '-Model', 'm5')
    $r = Run-PS $hbScript @('-TaskId', 'job5', '-Event', 'DONE', '-Dir', $dir)
    Check 'done-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $events = Read-Events $dir
    $e = Get-Event $events 'job.done'
    Check 'done-event-present' ($null -ne $e) ("events=" + $events.Count)
    if ($null -ne $e) { Check 'done-status' ($e.status -eq 'done') ([string]$e.status) }

    # case 6: LIMIT -> job.limit
    $dir = New-TestDir 'limit'
    $r = Run-PS $jobScript @('-TaskId', 'job6', '-Target', 't', '-Slice', 's', '-Dir', $dir, '-PlanId', 'plan6', '-Model', 'm6')
    $r = Run-PS $hbScript @('-TaskId', 'job6', '-Event', 'LIMIT', '-Dir', $dir, '-Detail', 'limit detail')
    Check 'limit-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $events = Read-Events $dir
    $e = Get-Event $events 'job.limit'
    Check 'limit-event-present' ($null -ne $e) ("events=" + $events.Count)
    if ($null -ne $e) { Check 'limit-status' ($e.status -eq 'limit') ([string]$e.status) }

    # case 7: ERROR -> job.error
    $dir = New-TestDir 'error'
    $r = Run-PS $jobScript @('-TaskId', 'job7', '-Target', 't', '-Slice', 's', '-Dir', $dir, '-PlanId', 'plan7', '-Model', 'm7')
    $r = Run-PS $hbScript @('-TaskId', 'job7', '-Event', 'ERROR', '-Dir', $dir, '-Detail', 'err detail')
    Check 'error-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $events = Read-Events $dir
    $e = Get-Event $events 'job.error'
    Check 'error-event-present' ($null -ne $e) ("events=" + $events.Count)
    if ($null -ne $e) { Check 'error-status' ($e.status -eq 'error') ([string]$e.status) }

    # case 8: CANCELLED -> job.cancelled
    $dir = New-TestDir 'cancelled'
    $r = Run-PS $jobScript @('-TaskId', 'job8', '-Target', 't', '-Slice', 's', '-Dir', $dir, '-PlanId', 'plan8', '-Model', 'm8')
    $r = Run-PS $hbScript @('-TaskId', 'job8', '-Event', 'CANCELLED', '-Dir', $dir, '-Detail', 'cancel detail')
    Check 'cancelled-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $events = Read-Events $dir
    $e = Get-Event $events 'job.cancelled'
    Check 'cancelled-event-present' ($null -ne $e) ("events=" + $events.Count)
    if ($null -ne $e) { Check 'cancelled-status' ($e.status -eq 'cancelled') ([string]$e.status) }

    # case 9: event fields include job_id/plan_id/task_id/model (already covered; explicit)
    $dir = New-TestDir 'fields'
    $r = Run-PS $jobScript @('-TaskId', 'job9', '-Target', 't', '-Slice', 's', '-Dir', $dir, '-PlanId', 'plan9', '-Model', 'm9', '-TaskSessionId', 'sess9')
    $events = Read-Events $dir
    $e = Get-Event $events 'job.created'
    $names = @($e.PSObject.Properties.Name)
    Check 'fields-has-jobid' ($names -contains 'job_id') 'job_id missing'
    Check 'fields-has-planid' ($names -contains 'plan_id') 'plan_id missing'
    Check 'fields-has-taskid' ($names -contains 'task_id') 'task_id missing'
    Check 'fields-has-model' ($names -contains 'model') 'model missing'

    # case 10: event write failure (bad event dir) does not change job exit/stdout
    $dir = New-TestDir 'jobfail'
    $badEvents = Join-Path $dir 'events.jsonl'
    New-Item -ItemType Directory -Path $badEvents -Force | Out-Null
    $r = Run-PS $jobScript @('-TaskId', 'jobfail', '-Target', 't', '-Slice', 's', '-Dir', $dir, '-PlanId', 'planf', '-Model', 'mf')
    Check 'jobfail-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    Check 'jobfail-stdout-metapath' ($r.text.Trim() -eq (Join-Path $dir 'jobfail.meta.json')) ("text=$($r.text)")

    # case 11: heartbeat event write failure
    $dir = New-TestDir 'hbfail'
    $r = Run-PS $jobScript @('-TaskId', 'hbfail', '-Target', 't', '-Slice', 's', '-Dir', $dir, '-PlanId', 'planh', '-Model', 'mh')
    $badEvents = Join-Path $dir 'events.jsonl'
    New-Item -ItemType Directory -Path $badEvents -Force | Out-Null
    $r = Run-PS $hbScript @('-TaskId', 'hbfail', '-Event', 'STEP', '-Dir', $dir, '-Command', 'cmdx')
    Check 'hbfail-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    Check 'hbfail-stdout-progress' ($r.text -match '^STEP \d+ ') ("text=$($r.text)")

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
