[CmdletBinding()]
param(
    [string]$Dir = '',

    [string]$AlertFile,

    [string]$HealthFile,

    [string]$QuotaFile,

    [int]$JobStaleMinutes = 10,

    [int]$SinceMinutes = 240,

    [string]$Persona,

    [switch]$IncludeDone,

    [switch]$Json,

    [switch]$Quiet,

    [switch]$DryRun,

    [string]$Since
)

$ErrorActionPreference = 'Stop'

# Portable PowerShell host resolution: pwsh on Termux/Linux, powershell.exe on Windows.
function Get-PSHostPath {
    $c = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($c -and $c.Source) { return $c.Source }
    $c = Get-Command powershell -ErrorAction SilentlyContinue
    if ($c -and $c.Source) { return $c.Source }
    return 'powershell.exe'
}
$psHost = Get-PSHostPath
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

if ($PSBoundParameters.ContainsKey('Since')) {
    try {
        $sinceUtc = [DateTime]::Parse($Since, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    } catch {
        try {
            $sinceUtc = [DateTime]::Parse($Since, $invariant, [System.Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
        } catch {
            throw
        }
    }
} else {
    $sinceUtc = [DateTime]::MinValue
}

if (-not $Dir) { $Dir = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet' }
$Dir = [IO.Path]::GetFullPath($Dir)
if (-not (Test-Path -LiteralPath $Dir)) { New-Item -ItemType Directory -Path $Dir -Force | Out-Null }
if (-not $AlertFile) { $AlertFile = Join-Path $Dir 'boss-alerts.jsonl' }
if (-not $HealthFile) { $HealthFile = Join-Path $Dir 'watchdog-health.json' }
if (-not $QuotaFile) { $QuotaFile = Join-Path $Dir 'provider-quota.json' }

function Get-JobState([string]$task) {
    if (-not $task) { return 'n/a' }
    $path = Join-Path $Dir ($task + '.progress')
    if (-not (Test-Path -LiteralPath $path)) { return 'missing' }
    $lines = @()
    try { $lines = @(Get-Content -LiteralPath $path -ErrorAction Stop) } catch { return 'unreadable' }
    $lastRealTerminal = -1
    $lastRealType = ''
    $lastError = -1
    $lastActivity = -1
    $hasQueued = $false
    $hasStartStep = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $clean = ([string]$lines[$i]).TrimStart([char]0xFEFF)
        if (-not $clean) { continue }
        if ($clean -match '^START(\s|$)' -or $clean -match '^STEP\s') {
            $lastActivity = $i
            $hasStartStep = $true
        } elseif ($clean -match '^DONE(\s|$)') {
            $lastRealTerminal = $i
            $lastRealType = 'DONE'
        } elseif ($clean -match '^(CANCELLED|CANCELED)(\s|$)') {
            $lastRealTerminal = $i
            $lastRealType = 'CANCELLED'
        } elseif ($clean -match '^LIMIT(\s|$)') {
            $lastRealTerminal = $i
            $lastRealType = 'LIMIT'
        } elseif ($clean -match '^ERROR(\s|$)') {
            if ($i -gt $lastError) { $lastError = $i }
        } elseif ($clean -match '^QUEUED(\s|$)') {
            $hasQueued = $true
        }
    }
    if ($lastRealTerminal -gt $lastActivity) { return 'terminal:' + $lastRealType }
    if ($lastError -gt $lastActivity -and $lastError -gt $lastRealTerminal) { return 'terminal:ERROR' }
    if ($hasQueued -and -not $hasStartStep) { return 'pending' }
    return 'active'
}

$watchdog = [ordered]@{
    status = 'missing'
    mode = $null
    ts = $null
    age_seconds = $null
    pid = $null
    pid_alive = $null
    persona = $null
    boss = $null
    stale_minutes = $null
    interval_seconds = $null
    health_file = $HealthFile
}

if (Test-Path -LiteralPath $HealthFile) {
    try {
        $health = Get-Content -LiteralPath $HealthFile -Raw | ConvertFrom-Json
        $watchdog.mode = [string]$health.mode
        $watchdog.ts = [string]$health.ts
        $watchdog.pid = $health.pid
        $watchdog.persona = [string]$health.persona
        $watchdog.boss = [string]$health.boss
        $watchdog.stale_minutes = $health.stale_minutes
        $watchdog.interval_seconds = $health.interval_seconds
        $reportedStatus = [string]$health.status
        $ageSeconds = $null
        if ($health.ts) {
            try {
                $rawTs = $health.ts
                if ($rawTs -is [datetime]) {
                    $ts = if ($rawTs.Kind -eq [System.DateTimeKind]::Unspecified) { [DateTime]::SpecifyKind($rawTs, [System.DateTimeKind]::Utc) } else { $rawTs.ToUniversalTime() }
                } else {
                    $ts = [DateTime]::Parse([string]$rawTs, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind)
                    if ($ts.Kind -eq [System.DateTimeKind]::Unspecified) { $ts = [DateTime]::SpecifyKind($ts, [System.DateTimeKind]::Utc) } else { $ts = $ts.ToUniversalTime() }
                }
                $ageSeconds = [math]::Round(([DateTime]::UtcNow - $ts).TotalSeconds, 0)
                $watchdog.ts = $ts.ToString('o')
            } catch { }
        }
        $watchdog.age_seconds = $ageSeconds
        $staleMinutes = 5
        if ($null -ne $health.stale_minutes -and [int]$health.stale_minutes -gt 0) { $staleMinutes = [int]$health.stale_minutes }
        $intervalSeconds = 30
        if ($null -ne $health.interval_seconds -and [int]$health.interval_seconds -gt 0) { $intervalSeconds = [int]$health.interval_seconds }
        $maxAgeSeconds = [math]::Max(($staleMinutes * 60 * 2), ($intervalSeconds * 3))
        if ($null -ne $health.pid -and [int]$health.pid -gt 0) {
            try {
                $null = Get-Process -Id ([int]$health.pid) -ErrorAction Stop
                $watchdog.pid_alive = $true
            } catch {
                $watchdog.pid_alive = $false
            }
        }
        if ($reportedStatus -eq 'stopped') {
            $watchdog.status = 'stopped'
        } elseif ($null -eq $ageSeconds -or $ageSeconds -gt $maxAgeSeconds) {
            $watchdog.status = 'stale'
        } elseif ($watchdog.mode -eq 'once') {
            $watchdog.status = 'snapshot'
        } elseif ($watchdog.pid_alive -eq $false) {
            $watchdog.status = 'dead'
        } else {
            $watchdog.status = 'alive'
        }
    } catch {
        $watchdog.status = 'unreadable'
    }
}

$quota = [ordered]@{
    active = $false
    source = $null
    detail = $null
    models = @()
    set_at = $null
    expires_at = $null
    hold_fallback = $null
    file = $QuotaFile
}
if (Test-Path -LiteralPath $QuotaFile) {
    try {
        $q = Get-Content -LiteralPath $QuotaFile -Raw | ConvertFrom-Json
        $expires = [DateTime]::MinValue
        if ($q.expires_at) {
            try {
                $expires = [DateTime]::Parse([string]$q.expires_at, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
            } catch { }
        }
        $quota.source = [string]$q.source
        $quota.detail = [string]$q.detail
        $quota.models = @($q.models)
        $quota.set_at = [string]$q.set_at
        $quota.expires_at = [string]$q.expires_at
        $quota.hold_fallback = $q.hold_fallback
        $quota.active = [bool]$q.active -and $expires -gt [DateTime]::UtcNow
    } catch { }
}

$alerts = New-Object System.Collections.Generic.List[object]
if (Test-Path -LiteralPath $AlertFile) {
    try {
        $cutoff = [DateTime]::UtcNow.AddMinutes(-$SinceMinutes)
        foreach ($line in @(Get-Content -LiteralPath $AlertFile -ErrorAction SilentlyContinue)) {
            if (-not ([string]$line).Trim()) { continue }
            try {
                $record = [string]$line | ConvertFrom-Json
                if ($Persona -and [string]$record.persona -ne $Persona) { continue }
                $ts = [DateTime]::UtcNow
                try {
                    $ts = [DateTime]::Parse([string]$record.ts, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
                } catch { }
                if ($ts -lt $cutoff) { continue }
                $jobState = Get-JobState ([string]$record.task)
                $isOpen = $IncludeDone -or ($jobState -ne 'terminal:DONE' -and $jobState -ne 'terminal:CANCELLED')
                if (-not $isOpen) { continue }
                $alerts.Add([ordered]@{
                    ts = [string]$record.ts
                    persona = [string]$record.persona
                    boss = [string]$record.boss
                    event = [string]$record.event
                    severity = [string]$record.severity
                    task = [string]$record.task
                    worker = [string]$record.worker
                    model = [string]$record.model
                    target = [string]$record.target
                    slice = [string]$record.slice
                    reason = [string]$record.reason
                    action = [string]$record.action
                    attempt = $record.attempt
                    fallback = [string]$record.fallback
                    fallback_exit = $record.fallback_exit
                    detail = [string]$record.detail
                    job_state = $jobState
                })
            } catch { }
        }
    } catch { }
}

if ($PSBoundParameters.ContainsKey('Since')) {
    $filtered = New-Object System.Collections.Generic.List[object]
    foreach ($alert in $alerts) {
        $alertTs = $null
        $parsed = $false
        try {
            $alertTs = [DateTime]::Parse([string]$alert.ts, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
            $parsed = $true
        } catch {
            try {
                $alertTs = [DateTime]::Parse([string]$alert.ts, $invariant, [System.Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
                $parsed = $true
            } catch { }
        }
        if ($parsed -and $alertTs -ge $sinceUtc) {
            $filtered.Add($alert)
        }
    }
    $alerts = $filtered
}

# Stale-job board: a worker can go silent without writing ERROR/LIMIT, so no
# alert exists for it. Surface any open .progress file older than the SLA, one
# synthetic alert per task, unless a real alert already covers it.
$alertedTasks = @{}
foreach ($existingAlert in $alerts) {
    if ($existingAlert.task) { $alertedTasks[[string]$existingAlert.task] = $true }
}
$boardPersona = if ($Persona) { $Persona } elseif ($watchdog.persona) { [string]$watchdog.persona } else { 'unknown' }
$boardCount = 0
foreach ($progressFile in @(Get-ChildItem -LiteralPath $Dir -Filter '*.progress' -File -ErrorAction SilentlyContinue)) {
    if ($boardCount -ge 8) { break }
    $taskName = [IO.Path]::GetFileNameWithoutExtension($progressFile.Name)
    if ($alertedTasks.ContainsKey($taskName)) { continue }
    $jobState = Get-JobState $taskName
    if ($jobState -ne 'active' -and $jobState -ne 'pending') { continue }
    $metaPath = Join-Path $Dir ($taskName + '.meta.json')
    if (Test-Path -LiteralPath $metaPath) {
        try {
            $metaInfo = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
            if ([string]$metaInfo.status -match '^(?i:done|cancelled|canceled)$') { continue }
        } catch { }
    }
    $ageMinutes = [math]::Round(([DateTime]::UtcNow - $progressFile.LastWriteTimeUtc).TotalMinutes, 1)
    if ($ageMinutes -lt $JobStaleMinutes) { continue }
    # Do not resurrect abandoned jobs from previous days; the board is for the
    # current engagement window, not the whole ledger.
    if ($SinceMinutes -gt 0 -and $ageMinutes -gt $SinceMinutes) { continue }
    $lastLineText = ''
    try { $lastLineText = [string](Get-Content -LiteralPath $progressFile.FullName -Tail 1 -ErrorAction Stop) } catch { }
    if ($lastLineText.Length -gt 160) { $lastLineText = $lastLineText.Substring(0, 160) }
    if ($quota.active) {
        $boardAction = 'provider quota active until ' + [string]$quota.expires_at + ': do not cool or re-dispatch; wait for the window or rotate the key/IP.'
    } else {
        $boardAction = 'worker silent: inspect the progress file, then resume with task_id or re-dispatch on the next model.'
    }
    $alerts.Add([ordered]@{
        ts = $progressFile.LastWriteTimeUtc.ToString('o')
        persona = $boardPersona
        boss = [string]$watchdog.boss
        event = 'awaiting-report'
        severity = 'high'
        task = $taskName
        worker = ''
        model = ''
        target = ''
        slice = ''
        reason = 'no-report'
        action = $boardAction
        attempt = 0
        fallback = ''
        fallback_exit = $null
        detail = ('progress_age=' + $ageMinutes + 'm last=' + $lastLineText)
        job_state = $jobState
    })
    $alertedTasks[$taskName] = $true
    $boardCount++
}

$unresolved = $alerts.Count
$watchdogHealthy = ($watchdog.status -eq 'alive') -or ($watchdog.status -eq 'snapshot') -or ($watchdog.status -eq 'stopped')
$staleSeconds = 0
if ($watchdog -and $watchdog.stale_minutes) { $staleSeconds = [int]$watchdog.stale_minutes * 60 }
if ($watchdogHealthy -and $watchdog.status -ne 'stopped' -and $null -ne $watchdog.age_seconds -and $staleSeconds -gt 0 -and [int]$watchdog.age_seconds -gt $staleSeconds) {
    $watchdogHealthy = $false
    $watchdog | Add-Member -NotePropertyName status -NotePropertyValue 'stale' -Force
}
$needsAction = ($unresolved -gt 0) -or (-not $watchdogHealthy) -or [bool]$quota.active

# Best-effort canonical boss.state event. Quiet capture keeps stdout/exit
# semantics unchanged even if the event writer is unavailable.
function Write-BossStateEvent {
    $eventsScript = Join-Path $PSScriptRoot 'fleet-events.ps1'
    if (-not (Test-Path -LiteralPath $eventsScript)) { return }
    try {
        $status = if ($needsAction) { 'attention' } else { 'idle' }
        $personaValue = if ($Persona) { $Persona } else { [string]$watchdog.persona }
        $data = [ordered]@{
            watchdog_status = [string]$watchdog.status
            unresolved = $unresolved
            needs_action = $needsAction
            persona = $personaValue
            boss = [string]$watchdog.boss
            provider_quota_active = [bool]$quota.active
            provider_quota_until = [string]$quota.expires_at
            provider_quota_source = [string]$quota.source
        } | ConvertTo-Json -Compress
        $ht = @{
            Append = $true
            Dir = $Dir
            Event = 'boss.state'
            EventId = ('boss-state-' + [DateTime]::UtcNow.Ticks)
            Status = $status
            Detail = ('watchdog=' + [string]$watchdog.status + ' unresolved=' + $unresolved)
            DataJson = $data
            Quiet = $true
        }
        $null = & $eventsScript @ht 2>&1
    } catch { }
}
if (-not $DryRun) { Write-BossStateEvent }

$cooldownPath = Join-Path $Dir 'watchdog-restart.json'
$startScript = Join-Path $PSScriptRoot 'start-fleet-progress-watchdog.ps1'
$restartLine = $null
$watchdogRestartField = $null
if (-not $watchdogHealthy) {
    $now = [DateTime]::UtcNow
    $windowStart = $now
    $count = 0
    if (Test-Path -LiteralPath $cooldownPath) {
        try {
            $cd = Get-Content -LiteralPath $cooldownPath -Raw | ConvertFrom-Json
            $ws = [DateTime]::Parse([string]$cd.window_start, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
            if (($now - $ws).TotalHours -lt 1) {
                $windowStart = $ws
                $count = [int]$cd.count
            }
        } catch { }
    }
    if ($count -ge 3) {
        $restartLine = 'WATCHDOG_RESTART_SUPPRESSED reason=cooldown'
        $watchdogRestartField = 'SUPPRESSED reason=cooldown'
    } elseif ($DryRun) {
        $restartLine = 'WATCHDOG_RESTART_DRYRUN'
        $watchdogRestartField = 'DRYRUN'
        $count++
        $cdObj = [ordered]@{ last_restart = $now.ToString('o'); count = $count; window_start = $windowStart.ToString('o') }
        [System.IO.File]::WriteAllText($cooldownPath, ($cdObj | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    } else {
        $output = @()
        if ($watchdog.status -eq 'stale') {
            try { $null = @(& $psHost -NoProfile -ExecutionPolicy Bypass -File $startScript -Stop -Dir $Dir 2>&1) } catch { }
        }
        try { $output = @(& $psHost -NoProfile -ExecutionPolicy Bypass -File $startScript -Restart -UseFallbackScript -Dir $Dir 2>&1) } catch { $output = @() }
        $spawnedPid = ''
        foreach ($o in $output) {
            if ([string]$o -match 'WATCHDOG_PID=(\d+)') { $spawnedPid = $Matches[1] }
        }
        if ($spawnedPid) {
            $restartLine = 'WATCHDOG_RESTARTED pid=' + $spawnedPid
            $watchdogRestartField = 'RESTARTED pid=' + $spawnedPid
            $count++
            $cdObj = [ordered]@{ last_restart = $now.ToString('o'); count = $count; window_start = $windowStart.ToString('o') }
            [System.IO.File]::WriteAllText($cooldownPath, ($cdObj | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
        } else {
            $restartLine = 'WATCHDOG_RESTART_SUPPRESSED reason=spawn_failed'
            $watchdogRestartField = 'SUPPRESSED reason=spawn_failed'
        }
    }
}

if ($Json) {
    $payload = [ordered]@{
        watchdog = $watchdog
        provider_quota = $quota
        unresolved = $unresolved
        alerts = @($alerts.ToArray())
        needs_action = $needsAction
        watchdog_restart = $watchdogRestartField
    }
    ConvertTo-Json -InputObject $payload -Depth 6 -Compress
} elseif (-not $Quiet) {
    $watchdogLine = 'WATCHDOG: ' + $watchdog.status
    if ($null -ne $watchdog.pid) { $watchdogLine += ' pid=' + $watchdog.pid }
    if ($null -ne $watchdog.age_seconds) { $watchdogLine += ' age=' + $watchdog.age_seconds + 's' }
    if ($watchdog.ts) { $watchdogLine += ' ts=' + $watchdog.ts }
    Write-Output $watchdogLine
    if ($quota.active) {
        Write-Output ('PROVIDER_QUOTA: ACTIVE source=' + [string]$quota.source + ' until=' + [string]$quota.expires_at + ' models=' + (@($quota.models) -join ',') + ' action=hold dispatch and fallbacks; do NOT cool models')
    } else {
        Write-Output 'PROVIDER_QUOTA: inactive'
    }
    Write-Output ('BOSS_ALERTS=' + $unresolved)
    foreach ($alert in $alerts.ToArray()) {
        Write-Output ('[BOSS ALERT] ts=' + $alert.ts + ' event=' + $alert.event + ' severity=' + $alert.severity + ' task=' + $alert.task + ' worker=' + $alert.worker + ' model=' + $alert.model + ' job=' + $alert.job_state + ' reason=' + $alert.reason)
        if ($alert.action) { Write-Output ('  action: ' + $alert.action) }
        if ($alert.detail) { Write-Output ('  detail: ' + $alert.detail) }
    }
    if (-not $watchdogHealthy) {
        Write-Output ('[BOSS ALERT] event=watchdog severity=high reason=watchdog-' + $watchdog.status + ' action=restart the watchdog: powershell -NoProfile -ExecutionPolicy Bypass -File tools\start-fleet-progress-watchdog.ps1 -UseFallbackScript')
    }
    if ($restartLine) { Write-Output $restartLine }
}

if (-not $Json -and $Quiet -and $restartLine) { Write-Output $restartLine }

if ($needsAction) { exit 0 } else { exit 1 }
