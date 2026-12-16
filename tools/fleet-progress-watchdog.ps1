[CmdletBinding()]
param(
    [string]$Dir = '',

    [int]$IntervalSeconds = 30,

    [int]$StaleMinutes = 5,

    [switch]$Once,

    [int]$MaxMinutes = 0,

    [string]$StallLog,

    [string]$LogFile,

    [string]$AlertFile,

    [string]$InboxFile,

    [string]$HealthFile,

    [string]$Persona,

    [string]$Boss,

    [string]$FallbackCommand,

    [string]$FallbackCommandFile,

    [int]$FallbackTimeoutSeconds = 600,

    [int]$MaxFallbacks = 2,

    [int]$MetaLookbackMinutes = 1440,

    [switch]$AutoResume,

    [int]$ModelSuspectThreshold = 2,

    [int]$ModelSuspectWindowMinutes = 30,

    [int]$InboxLookbackMinutes = 180,

    [int]$InboxMaxRows = 25,

    [string]$PlanId,

    [string]$Since,

    [switch]$All,

    [string]$LockFile,

    [int]$ScanLeaseTtlSeconds = 0,

    # Provider-quota circuit breaker. Detection sources: the opencode harness
    # log (a worker stuck in a TUI retry dialog writes nothing to .progress)
    # and fleet-preflight. While active, fallbacks are held and model-suspect
    # cooling is suppressed: one exhausted free pool must not read as N bad
    # models.
    [string]$QuotaFile,

    [switch]$QuotaWatch,

    [string]$OpencodeLog,

    [int]$QuotaTtlMinutes = 15,

    [int]$QuotaLookbackMinutes = 10,

    [int]$QuotaScanBytes = 4194304,

    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

function Get-PSHostPath {
    $c = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($c -and $c.Source) { return $c.Source }
    $c = Get-Command powershell -ErrorAction SilentlyContinue
    if ($c -and $c.Source) { return $c.Source }
    return 'powershell.exe'
}
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

if (-not $Dir) { $Dir = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet' }
$RepoRoot = Split-Path -Parent $PSScriptRoot
$Dir = [IO.Path]::GetFullPath($Dir)
if (-not (Test-Path -LiteralPath $Dir)) {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
}
if (-not $StallLog) { $StallLog = Join-Path $Dir 'stalls.jsonl' }
if (-not $LogFile) { $LogFile = Join-Path $Dir 'watchdog.log' }
if (-not $AlertFile) { $AlertFile = Join-Path $Dir 'boss-alerts.jsonl' }
if (-not $InboxFile) { $InboxFile = Join-Path $Dir 'boss-inbox.md' }
if (-not $HealthFile) { $HealthFile = Join-Path $Dir 'watchdog-health.json' }
if (-not $LockFile) { $LockFile = Join-Path $Dir 'watchdog.lock' }
if (-not $QuotaFile) { $QuotaFile = Join-Path $Dir 'provider-quota.json' }
if (-not $Persona) {
    if ($env:CYBERSTRIKE_PERSONA) { $Persona = [string]$env:CYBERSTRIKE_PERSONA } else { $Persona = 'hacker' }
}
if (-not $Boss) {
    if ($Persona -eq 'default') { $Boss = 'web-lead' } else { $Boss = 'hacker' }
}
if (-not $FallbackCommand -and $FallbackCommandFile -and (Test-Path -LiteralPath $FallbackCommandFile)) {
    $rawFallback = Get-Content -LiteralPath $FallbackCommandFile -Raw
    if ($null -ne $rawFallback) { $FallbackCommand = ([string]$rawFallback).Trim() }
}

$script:Persona = $Persona
$script:Boss = $Boss
$script:AlertTotal = 0
$script:ModelHealthPath = Join-Path $Dir 'model-health.json'
$script:ModelHealth = @{}
$script:QuotaActive = $false
$script:QuotaInfo = $null
$script:InstanceId = [guid]::NewGuid().ToString('N')
$script:LockStream = $null
$script:ScanLeaseJobId = 'watchdog-scan'
$script:ScanLeaseOwner = 'watchdog'
$script:ScanLeaseTtlSeconds = if ($ScanLeaseTtlSeconds -gt 0) { $ScanLeaseTtlSeconds } else { 300 }
$script:ScanLeaseHeldByUs = $false
$script:ScanLeaseInfo = $null
$script:ScanLeaseStatus = 'none'
$script:ScanLeaseTakeover = $false
$script:ScanLeaseTakeoverAt = ''
$script:PlanId = [string]$PlanId
$script:AllScope = [bool]$All
$script:SinceUtc = [DateTime]::UtcNow.AddMinutes(-10)
if ($script:AllScope) {
    $script:SinceUtc = [DateTime]::MinValue
} elseif ($Since) {
    try {
        $script:SinceUtc = [DateTime]::Parse($Since, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    } catch {
        try {
            $script:SinceUtc = [DateTime]::Parse($Since, $invariant, [System.Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
        } catch {
            throw "fleet-progress-watchdog: invalid -Since value: $Since"
        }
    }
}

function Get-UtcNowText {
    return [DateTime]::UtcNow.ToString('o', $invariant)
}

function Write-AtomicText([string]$path, [string]$text) {
    # Atomic state write: write $path + '.tmp' then Move-Item -Force to $path.
    $tmpPath = $path + '.tmp'
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($tmpPath, $text, $encoding)
    Move-Item -LiteralPath $tmpPath -Destination $path -Force
}

function Add-Utf8Line([string]$path, [string]$line) {
    $encoding = New-Object System.Text.UTF8Encoding($false)
    $bytes = $encoding.GetBytes($line + "`r`n")
    $lastError = $null
    for ($attempt = 0; $attempt -lt 6; $attempt++) {
        try {
            $stream = [System.IO.File]::Open($path, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
            try {
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Flush()
            } finally {
                $stream.Dispose()
            }
            return
        } catch [System.IO.IOException] {
            $lastError = $_
            Start-Sleep -Milliseconds ([int](50 * [math]::Pow(2, $attempt)))
        }
    }
    throw $lastError
}

function Add-UniqueJsonLine([string]$Path, [string]$Line, [string]$EventId) {
    if (-not $EventId) { Add-Utf8Line -path $Path -line $Line; return $true }
    $needle = '"event_id":"' + $EventId + '"'
    if (Test-Path -LiteralPath $Path) {
        try {
            $tail = @(Get-Content -LiteralPath $Path -Tail 200 -ErrorAction Stop)
            foreach ($existing in $tail) {
                if (([string]$existing).Contains($needle)) { return $false }
            }
        } catch { }
    }
    Add-Utf8Line -path $Path -line $Line
    return $true
}

function Write-Log([string]$message) {
    $line = (Get-UtcNowText) + ' ' + $message
    try {
        if (Test-Path -LiteralPath $LogFile) {
            $size = (Get-Item -LiteralPath $LogFile).Length
            if ($size -gt 5MB) { Move-Item -LiteralPath $LogFile -Destination ($LogFile + '.1') -Force }
        }
        Add-Utf8Line -path $LogFile -line $line
    } catch {
        Write-Warning ("fleet-progress-watchdog: log write failed: " + $_.Exception.Message)
    }
    if (-not $Quiet) { Write-Host $line }
}

function Invoke-ScanLease {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Acquire', 'Renew', 'Release', 'Takeover', 'Check')]
        [string]$Mode,
        [int]$Epoch = 0
    )
    $leaseScript = Join-Path $PSScriptRoot 'fleet-lease.ps1'
    if (-not (Test-Path -LiteralPath $leaseScript)) {
        return [pscustomobject]@{ Code = 2; Text = 'fleet-lease.ps1 missing'; Lease = $null }
    }
    $leaseArgs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $leaseScript,
        '-Dir', $Dir, '-JobId', $script:ScanLeaseJobId, '-Owner', $script:ScanLeaseOwner,
        '-TtlSeconds', [string]$script:ScanLeaseTtlSeconds, '-Json', ('-' + $Mode)
    )
    if ($Mode -in @('Renew', 'Release')) { $leaseArgs += @('-Epoch', [string]$Epoch) }
    $output = & powershell @leaseArgs 2>&1
    $code = $LASTEXITCODE
    $text = (($output | ForEach-Object { [string]$_ }) -join "`n").Trim()
    $lease = $null
    try { $lease = $text | ConvertFrom-Json -ErrorAction Stop } catch { }
    return [pscustomobject]@{ Code = $code; Text = $text; Lease = $lease }
}

function Acquire-ScanLease {
    if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'fleet-lease.ps1'))) {
        $script:ScanLeaseStatus = 'unavailable'
        Write-Log 'SCAN_LEASE_UNAVAILABLE reason=missing'
        return
    }
    $view = Invoke-ScanLease -Mode 'Check'
    if ($null -eq $view.Lease) {
        Write-Log ("SCAN_LEASE_ERROR " + $view.Text)
        exit 1
    }
    $status = [string]$view.Lease.status
    if ($status -eq 'held') {
        $script:ScanLeaseStatus = 'held'
        $script:ScanLeaseInfo = $view.Lease
        Write-Log ("SCAN_LEASE_HELD owner=" + $view.Lease.owner + " expires_at=" + $view.Lease.expires_at)
        return
    }
    if ($status -eq 'expired') {
        $result = Invoke-ScanLease -Mode 'Takeover'
        if ($result.Code -ne 0 -or $null -eq $result.Lease) {
            Write-Log ("SCAN_LEASE_TAKEOVER_FAILED " + $result.Text)
            exit 1
        }
        $script:ScanLeaseStatus = 'takeover'
        $script:ScanLeaseTakeover = $true
        $script:ScanLeaseTakeoverAt = Get-UtcNowText
        $script:ScanLeaseInfo = $result.Lease
        $script:ScanLeaseHeldByUs = $true
        Write-Log ("SCAN_LEASE_TAKEOVER owner=" + $result.Lease.owner + " epoch=" + $result.Lease.epoch + " expires_at=" + $result.Lease.expires_at)
        return
    }
    $result = Invoke-ScanLease -Mode 'Acquire'
    if ($result.Code -ne 0 -or $null -eq $result.Lease) {
        $script:ScanLeaseStatus = 'held'
        $script:ScanLeaseInfo = $view.Lease
        Write-Log ("SCAN_LEASE_HELD " + $result.Text)
        return
    }
    $script:ScanLeaseStatus = 'acquired'
    $script:ScanLeaseInfo = $result.Lease
    $script:ScanLeaseHeldByUs = $true
    Write-Log ("SCAN_LEASE_ACQUIRED owner=" + $result.Lease.owner + " epoch=" + $result.Lease.epoch + " expires_at=" + $result.Lease.expires_at)
}

function Renew-ScanLease {
    if (-not $script:ScanLeaseHeldByUs -or $null -eq $script:ScanLeaseInfo) { return }
    $result = Invoke-ScanLease -Mode 'Renew' -Epoch ([int]$script:ScanLeaseInfo.epoch)
    if ($result.Code -eq 0 -and $null -ne $result.Lease) {
        $script:ScanLeaseInfo = $result.Lease
        $script:ScanLeaseStatus = 'renewed'
        return
    }
    $script:ScanLeaseHeldByUs = $false
    $script:ScanLeaseStatus = 'lost'
    Write-Log ("SCAN_LEASE_RENEW_FAILED " + $result.Text)
}

function Release-ScanLease {
    if (-not $script:ScanLeaseHeldByUs -or $null -eq $script:ScanLeaseInfo) { return }
    $result = Invoke-ScanLease -Mode 'Release' -Epoch ([int]$script:ScanLeaseInfo.epoch)
    if ($result.Code -eq 0) {
        Write-Log ("SCAN_LEASE_RELEASED epoch=" + $script:ScanLeaseInfo.epoch)
    } else {
        Write-Log ("SCAN_LEASE_RELEASE_FAILED " + $result.Text)
    }
    $script:ScanLeaseHeldByUs = $false
}

# Best-effort canonical event append via tools/fleet-events.ps1. Event failures
# never change watchdog exit codes or stdout: output is captured and swallowed.
function Write-ConsumerEvent {
    param(
        [Parameter(Mandatory = $true)][string]$EventName,
        [Parameter(Mandatory = $true)][string]$EventId,
        [string]$JobId = '',
        [string]$PlanId = '',
        [string]$Status = '',
        [string]$Detail = '',
        [string]$Target = '',
        [string]$Slice = '',
        [string]$Model = '',
        [string]$Worker = '',
        [string]$DataJson = ''
    )
    $eventsScript = Join-Path $PSScriptRoot 'fleet-events.ps1'
    if (-not (Test-Path -LiteralPath $eventsScript)) { return }
    try {
        $ht = @{ Append = $true; Dir = $Dir; Event = $EventName; EventId = $EventId; Quiet = $true }
        if ($JobId) { $ht['JobId'] = $JobId }
        if ($PlanId) { $ht['PlanId'] = $PlanId }
        if ($Status) { $ht['Status'] = $Status }
        if ($Detail) { $ht['Detail'] = $Detail }
        if ($Target) { $ht['Target'] = $Target }
        if ($Slice) { $ht['Slice'] = $Slice }
        if ($Model) { $ht['Model'] = $Model }
        if ($Worker) { $ht['Worker'] = $Worker }
        if ($DataJson) { $ht['DataJson'] = $DataJson }
        $null = & $eventsScript @ht 2>&1
    } catch {
        # swallow: best-effort only
    }
}

function Get-Key([string]$text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$text)
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash) -replace '-', '').Substring(0, 16)
    } finally {
        $sha.Dispose()
    }
}

function New-State([string]$task) {
    return [pscustomobject]@{
        task = $task
        stalled = $false
        last_stall_ticks = [long]0
        attempts = 0
        blocked = $false
        terminal = $false
        clock_back = $false
        limit_key = ''
        error_key = ''
        error_keys = @()
        quota_hold = $false
        repeat_key = ''
        repeat_resumes = 0
    }
}

function Read-State([string]$path, [string]$task) {
    $state = New-State $task
    if (-not (Test-Path -LiteralPath $path)) { return $state }
    try {
        $existing = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $state.stalled = [bool]$existing.stalled
        $state.last_stall_ticks = [long]$existing.last_stall_ticks
        $state.attempts = [int]$existing.attempts
        $state.blocked = [bool]$existing.blocked
        $state.terminal = [bool]$existing.terminal
        $state.clock_back = [bool]$existing.clock_back
        $state.quota_hold = [bool]$existing.quota_hold
        if ($existing.limit_key) { $state.limit_key = [string]$existing.limit_key }
        if ($existing.repeat_key) { $state.repeat_key = [string]$existing.repeat_key }
        $state.repeat_resumes = [int]$existing.repeat_resumes
        if ($existing.error_key) { $state.error_key = [string]$existing.error_key }
        if ($existing.error_keys) {
            foreach ($key in @($existing.error_keys)) {
                $text = [string]$key
                if ($text -and $state.error_keys -notcontains $text) { $state.error_keys += $text }
            }
        }
        if ($existing.error_key -and $state.error_keys -notcontains [string]$existing.error_key) {
            $state.error_keys += [string]$existing.error_key
        }
    } catch {
        Write-Log ("STATE_RESET task=" + $task + " error=" + $_.Exception.Message)
    }
    return $state
}

function Save-State([string]$path, $state) {
    $record = [ordered]@{
        task = $state.task
        stalled = [bool]$state.stalled
        last_stall_ticks = [long]$state.last_stall_ticks
        attempts = [int]$state.attempts
        blocked = [bool]$state.blocked
        terminal = [bool]$state.terminal
        clock_back = [bool]$state.clock_back
        limit_key = [string]$state.limit_key
        repeat_key = [string]$state.repeat_key
        repeat_resumes = [int]$state.repeat_resumes
        error_key = [string]$state.error_key
        error_keys = @($state.error_keys)
        quota_hold = [bool]$state.quota_hold
        updated_utc = (Get-UtcNowText)
    }
    $tmpPath = $path + '.tmp'
    try {
        $json = $record | ConvertTo-Json -Compress
        $encoding = New-Object System.Text.UTF8Encoding($false)
        $stream = [System.IO.File]::Open($tmpPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $bytes = $encoding.GetBytes($json)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
        } finally {
            $stream.Dispose()
        }
        Move-Item -LiteralPath $tmpPath -Destination $path -Force
        $parsed = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        if (-not $parsed.task) { throw 'state parse validation failed' }
    } catch {
        try { if (Test-Path -LiteralPath $tmpPath) { Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue } } catch { }
        Write-Log ("STATE_WRITE_FAILED path=" + $path + " error=" + $_.Exception.Message)
    }
}

function Get-JobSummary([string]$path) {
    $summary = [pscustomobject]@{
        exists = $false
        terminal = ''
        terminal_line = ''
        started = $false
        step_count = 0
        last_step = 0
        last_line = ''
        limit_line = ''
        limit_detail = ''
        error_line = ''
        error_detail = ''
        error_lines = @()
        last_terminal_index = -1
        last_activity_index = -1
        last_error_index = -1
        last_command = ''
        repeat_steps = 0
        saw_done = $false
        saw_done_at = ''
    }
    if (-not (Test-Path -LiteralPath $path)) { return $summary }
    $summary.exists = $true
    $lines = @()
    try {
        $lines = @(Get-Content -LiteralPath $path -ErrorAction Stop)
    } catch {
        return $summary
    }
    $lastTerminalIndex = -1
    $lastTerminalType = ''
    $lastActivityIndex = -1
    $lastErrorIndex = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $clean = ([string]$lines[$i]).TrimStart([char]0xFEFF)
        if (-not $clean) { continue }
        if ($clean -match '^START(\s|$)') {
            $summary.started = $true
            $lastActivityIndex = $i
        } elseif ($clean -match '^STEP\s+(\d+)\s+(\S+)(?:\s+(.*))?$') {
            $summary.step_count++
            $summary.last_step = [int]$Matches[1]
            $stepCommand = ''
            if ($Matches.Count -gt 3 -and $Matches[3]) { $stepCommand = ([string]$Matches[3]).Trim() }
            if ($stepCommand) {
                if ($stepCommand -eq $summary.last_command) {
                    $summary.repeat_steps++
                } else {
                    $summary.repeat_steps = 1
                }
                $summary.last_command = $stepCommand
            }
            $lastActivityIndex = $i
        } elseif ($clean -match '^DONE(\s|$)') {
            $lastTerminalIndex = $i
            $lastTerminalType = 'DONE'
            $summary.saw_done = $true
            $summary.saw_done_at = $clean
        } elseif ($clean -match '^LIMIT(\s|$)') {
            $lastTerminalIndex = $i
            $lastTerminalType = 'LIMIT'
            $summary.limit_line = $clean
            $summary.limit_detail = ($clean -replace '^LIMIT\s+\S+\s*', '').Trim()
        } elseif ($clean -match '^(CANCELLED|CANCELED)(\s|$)') {
            $lastTerminalIndex = $i
            $lastTerminalType = 'CANCELLED'
        } elseif ($clean -match '^ERROR(\s|$)') {
            $lastErrorIndex = $i
            $summary.error_line = $clean
            $summary.error_detail = ($clean -replace '^ERROR\s+\S+\s*', '').Trim()
            $summary.error_lines += [pscustomobject]@{
                index = $i
                line = $clean
                detail = $summary.error_detail
            }
        }
        $summary.last_line = $clean
    }
    $summary.last_terminal_index = $lastTerminalIndex
    $summary.last_activity_index = $lastActivityIndex
    $summary.last_error_index = $lastErrorIndex
    # DONE is sticky: a later LIMIT (for example a step-cap notice appended
    # after the report was written) must not resurrect a completed job for
    # auto-resume or a bogus "limit" alert.
    if ($summary.saw_done) {
        $summary.terminal = 'DONE'
        $summary.terminal_line = $summary.saw_done_at
    } elseif ($lastTerminalIndex -gt $lastActivityIndex) {
        $summary.terminal = $lastTerminalType
        $summary.terminal_line = [string]$lines[$lastTerminalIndex]
    }
    return $summary
}

function Set-StalledMarker([string]$path, [string]$task, [string]$progress, [DateTime]$mtime, [int]$attempt, [string]$fallback, [string]$reason) {
    $record = [ordered]@{
        task = $task
        progress = $progress
        ts = (Get-UtcNowText)
        last_mtime_utc = $mtime.ToString('o', $invariant)
        attempt = $attempt
        fallback = $fallback
        reason = $reason
    }
    try {
        [System.IO.File]::WriteAllText($path, ($record | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        Write-Log ("MARKER_WRITE_FAILED path=" + $path + " error=" + $_.Exception.Message)
    }
}

function Remove-StalledMarker([string]$path) {
    if (Test-Path -LiteralPath $path) {
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    }
}

function Get-LimitClass([string]$detail) {
    if ($detail -match '(?i)429|rate.?limit|quota|usage|too many requests|capacity|overloaded') { return 'provider-quota' }
    if ($detail -match '(?i)token|context|budget|step|timeout|timed out') { return 'budget' }
    return 'unspecified'
}

function Get-ErrorClass([string]$detail) {
    if ($detail -match '(?i)429|rate.?limit|quota|usage|too many requests|capacity|overloaded') { return 'provider-quota' }
    if ($detail -match '(?i)timeout|timed out|deadline') { return 'timeout' }
    if ($detail -match '(?i)auth|unauthorized|401|403|api.?key|token') { return 'auth' }
    return 'provider-error'
}

function Parse-UtcText([string]$value) {
    if (-not $value) { return [DateTime]::MinValue }
    try {
        return [DateTime]::Parse($value, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    } catch {
        try {
            return [DateTime]::Parse($value, $invariant, [System.Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime()
        } catch {
            return [DateTime]::MinValue
        }
    }
}

function Update-QuotaState {
    $script:QuotaActive = $false
    $script:QuotaInfo = $null
    if (-not (Test-Path -LiteralPath $QuotaFile)) { return }
    try {
        $record = Get-Content -LiteralPath $QuotaFile -Raw | ConvertFrom-Json
    } catch {
        Write-Log ("QUOTA_READ_FAILED error=" + $_.Exception.Message)
        return
    }
    if (-not [bool]$record.active) { return }
    $expires = Parse-UtcText ([string]$record.expires_at)
    if ($expires -eq [DateTime]::MinValue) { return }
    if ([DateTime]::UtcNow -ge $expires) { return }
    $script:QuotaActive = $true
    $script:QuotaInfo = $record
}

function Test-QuotaHoldFallback {
    if (-not $script:QuotaActive) { return $false }
    if ($null -eq $script:QuotaInfo) { return $false }
    # Missing field on an old file means hold: the safe interpretation.
    if ($null -eq $script:QuotaInfo.PSObject.Properties['hold_fallback']) { return $true }
    return [bool]$script:QuotaInfo.hold_fallback
}

function Get-QuotaExpiresText {
    if ($null -eq $script:QuotaInfo) { return '' }
    return [string]$script:QuotaInfo.expires_at
}

function Invoke-QuotaWatchProbe {
    Update-QuotaState
    if (-not $QuotaWatch -and -not $OpencodeLog) { return 0 }
    $watchScript = Join-Path $PSScriptRoot 'fleet-quota-watch.ps1'
    if (-not (Test-Path -LiteralPath $watchScript)) {
        Write-Log 'QUOTA_WATCH_UNAVAILABLE reason=missing'
        return 0
    }
    $watchArgs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $watchScript,
        '-Dir', $Dir, '-Json', '-Quiet',
        '-TtlMinutes', [string]$QuotaTtlMinutes,
        '-LookbackMinutes', [string]$QuotaLookbackMinutes,
        '-LookbackBytes', [string]$QuotaScanBytes,
        '-MaxReadBytes', [string]$QuotaScanBytes
    )
    if ($OpencodeLog) { $watchArgs += @('-LogPath', $OpencodeLog) }
    $out = & powershell @watchArgs 2>&1
    $code = $LASTEXITCODE
    $payload = $null
    $lines = @($out | ForEach-Object { [string]$_ })
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        $candidate = $lines[$i].Trim()
        if (-not $candidate.StartsWith('{')) { continue }
        try { $payload = $candidate | ConvertFrom-Json; break } catch { }
    }
    if ($null -eq $payload) {
        if ($code -ne 3) { Write-Log ('QUOTA_WATCH_NO_PAYLOAD exit=' + $code) }
        Update-QuotaState
        return 0
    }
    if (-not [bool]$payload.detected) {
        Update-QuotaState
        return 0
    }
    $hits = @($payload.new_hits)
    if ($hits.Count -eq 0) {
        Update-QuotaState
        return 0
    }
    $models = @()
    $sessions = @()
    $tasks = @()
    $keys = @()
    $sample = ''
    foreach ($hit in $hits) {
        if ($hit.model -and $models -notcontains [string]$hit.model) { $models += [string]$hit.model }
        if ($hit.session_id -and $sessions -notcontains [string]$hit.session_id) { $sessions += [string]$hit.session_id }
        if ($hit.task -and $tasks -notcontains [string]$hit.task) { $tasks += [string]$hit.task }
        if ($hit.key) { $keys += [string]$hit.key }
        if (-not $sample -and $hit.line) { $sample = [string]$hit.line }
    }
    $detail = 'log_hits=' + $hits.Count
    if ($models.Count -gt 0) { $detail += ' models=' + ($models -join ',') }
    if ($sessions.Count -gt 0) { $detail += ' sessions=' + ($sessions -join ',') }
    if ($sample) { $detail += ' evidence="' + $sample.Substring(0, [Math]::Min(240, $sample.Length)) + '"' }
    $action = Get-AlertAction 'provider-quota' 'provider-quota' $detail
    $eventId = 'quota-log-' + (Get-Key (($keys -join '|') + '|' + $detail))
    $task = if ($tasks.Count -gt 0) { [string]$tasks[0] } else { '' }
    $model = if ($models.Count -gt 0) { [string]$models[0] } else { '' }
    Update-QuotaState
    $expires = Get-QuotaExpiresText
    if ($expires) { $detail += ' until=' + $expires }
    Write-Event -EventName 'provider-quota' -Task $task -ProgressPath '' -AgeMinutes 0 -LastMtime ([DateTime]::UtcNow) -LastLine $sample -EventId $eventId -Attempt 0 -Fallback 'none' -FallbackExit $null -Target '' -Slice '' -Reason 'provider-quota' -StallClass 'provider-quota' -Detail $detail -Action $action -Model $model -Worker ''
    Write-Alert -EventName 'provider-quota' -Task $task -Worker '' -Model $model -Target '' -Slice '' -Reason 'provider-quota' -Action $action -Attempt 0 -Fallback 'none' -FallbackExit $null -Detail $detail -Severity 'high' -ProgressPath '' -EventId $eventId
    return 1
}

function Get-AlertAction([string]$eventName, [string]$stallClass, [string]$detail) {
    switch ($eventName) {
        'provider-quota' { return 'provider free-usage pool exhausted (detected in the harness log, not in .progress). Hold dispatch and fallbacks; do NOT cool individual models - they are collateral. Retry after the quota window expires, or rotate the key/IP.' }
        'stalled' {
            switch ($stallClass) {
                'no-start' { return 'worker never started (provider 429/quota or dispatch failure). Re-dispatch on the next model hop; cooldown this model.' }
                'no-progress' { return 'worker started but produced no tool output (hang or provider stall). Fallback resume; if it repeats, cooldown the model.' }
                default { return 'worker stopped heartbeating after its last STEP (hung command or step cap). Resume after the last STEP on the next hop.' }
            }
        }
        'limit' { return 'worker hit its usage/step budget (free-tier quota likely exhausted). Resume after the last STEP on a different model; do not reuse this model for the rest of the task.' }
        'error' { return 'worker self-reported a provider error. Re-dispatch on the next hop; cooldown the model if it repeats.' }
        'blocked' { return 'all fallback attempts exhausted. Emit [BLOCKED] for this slice and stop retrying it.' }
        'model-suspect' { return 'model is failing repeatedly inside the window. Exclude it for the rest of the task and route to the recommended next hop.' }
        default { return 'inspect stalls.jsonl and the job progress file.' }
    }
}

function Write-Event {
    param(
        [string]$EventName,
        [string]$Task,
        [string]$ProgressPath,
        [double]$AgeMinutes,
        [DateTime]$LastMtime,
        [string]$LastLine,
        [string]$EventId,
        [int]$Attempt,
        [string]$Fallback,
        $FallbackExit,
        [string]$Target,
        [string]$Slice,
        [string]$Reason,
        [string]$StallClass = '',
        [string]$Detail = '',
        [string]$Action = '',
        [string]$Model = '',
        [string]$Worker = ''
    )
    $record = [ordered]@{
        ts = (Get-UtcNowText)
        persona = $script:Persona
        boss = $script:Boss
        event = $EventName
        task = $Task
        worker = $Worker
        model = $Model
        progress = $ProgressPath
        target = $Target
        slice = $Slice
        age_minutes = [math]::Round($AgeMinutes, 2)
        last_mtime_utc = $LastMtime.ToString('o', $invariant)
        last_line = $LastLine
        event_id = $EventId
        attempt = $Attempt
        fallback = $Fallback
        fallback_exit = $FallbackExit
        reason = $Reason
        stall_class = $StallClass
        detail = $Detail
        action = $Action
    }
    $json = $record | ConvertTo-Json -Compress
    try {
        [void](Add-UniqueJsonLine -Path $StallLog -Line $json -EventId $EventId)
    } catch {
        Write-Warning ("fleet-progress-watchdog: stall log write failed: " + $_.Exception.Message)
    }
    Write-Log ("EVENT " + $json)
}

function Write-Alert {
    param(
        [string]$EventName,
        [string]$Task,
        [string]$Worker,
        [string]$Model,
        [string]$Target,
        [string]$Slice,
        [string]$Reason,
        [string]$Action,
        [int]$Attempt,
        [string]$Fallback,
        $FallbackExit,
        [string]$Detail,
        [string]$Severity,
        [string]$ProgressPath,
        [string]$EventId
    )
    $record = [ordered]@{
        ts = (Get-UtcNowText)
        persona = $script:Persona
        boss = $script:Boss
        event = $EventName
        severity = $Severity
        task = $Task
        worker = $Worker
        model = $Model
        target = $Target
        slice = $Slice
        reason = $Reason
        action = $Action
        attempt = $Attempt
        fallback = $Fallback
        fallback_exit = $FallbackExit
        detail = $Detail
        progress = $ProgressPath
        event_id = $EventId
    }
    $json = $record | ConvertTo-Json -Compress
    try {
        $appended = Add-UniqueJsonLine -Path $AlertFile -Line $json -EventId $EventId
        if ($appended) { $script:AlertTotal++ }
    } catch {
        Write-Warning ("fleet-progress-watchdog: alert write failed: " + $_.Exception.Message)
    }
    # Best-effort watchdog.alert mirror of every alert written above.
    $consumerAlertId = $Task + '-alert-' + [DateTime]::UtcNow.Ticks
    $consumerAlertData = (@{ reason = $Reason; fallback = $Fallback; next = $Action } | ConvertTo-Json -Compress)
    Write-ConsumerEvent -EventName 'watchdog.alert' -EventId $consumerAlertId -JobId $Task -Status 'alert' -Detail $Reason -Target $Target -Slice $Slice -Model $Model -Worker $Worker -DataJson $consumerAlertData
    Write-Log ("ALERT " + $json)
    if (-not $Quiet) {
        Write-Host ("[BOSS ALERT] persona=" + $script:Persona + " event=" + $EventName + " task=" + $Task + " worker=" + $Worker + " model=" + $Model + " reason=" + $Reason + " action=" + $Action)
    }
}

function Read-JobMeta([string]$task) {
    $result = @{ target = ''; slice = ''; worker = ''; model = ''; fallback_chain = @(); plan_id = ''; task_id = ''; created_at = '' }
    $metaPath = Join-Path $Dir ($task + '.meta.json')
    if (-not (Test-Path -LiteralPath $metaPath)) { return $result }
    try {
        $meta = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
        if ($meta.target) { $result.target = [string]$meta.target }
        if ($meta.slice) { $result.slice = [string]$meta.slice }
        if ($meta.worker) { $result.worker = [string]$meta.worker }
        if ($meta.model) { $result.model = [string]$meta.model }
        if ($null -ne $meta.fallback_chain) { $result.fallback_chain = @($meta.fallback_chain) }
        if ($meta.plan_id) { $result.plan_id = [string]$meta.plan_id }
        if ($meta.task_id) { $result.task_id = [string]$meta.task_id }
        if ($meta.created_at) { $result.created_at = [string]$meta.created_at }
    } catch { }
    return $result
}

function Get-MetaCreatedUtc($meta, [string]$metaPath) {
    if ($meta -and $meta.created_at) {
        try { return [DateTime]::Parse([string]$meta.created_at, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() } catch { }
        try { return [DateTime]::Parse([string]$meta.created_at, $invariant, [System.Globalization.DateTimeStyles]::AssumeLocal).ToUniversalTime() } catch { }
    }
    if ($metaPath -and (Test-Path -LiteralPath $metaPath)) {
        try { return (Get-Item -LiteralPath $metaPath).LastWriteTimeUtc } catch { }
    }
    return [DateTime]::MinValue
}

function Test-JobInScope([string]$task, [string]$progressPath) {
    if ($script:AllScope) { return $true }
    $metaPath = Join-Path $Dir ($task + '.meta.json')
    $meta = Read-JobMeta $task
    $createdUtc = Get-MetaCreatedUtc $meta $metaPath
    $progressMtime = [DateTime]::MinValue
    if ($progressPath -and (Test-Path -LiteralPath $progressPath)) {
        try { $progressMtime = (Get-Item -LiteralPath $progressPath).LastWriteTimeUtc } catch { }
    }
    $effective = $createdUtc
    if ($progressMtime -gt $effective) { $effective = $progressMtime }
    if ($effective -lt $script:SinceUtc.AddSeconds(-30)) { return $false }
    if ($script:PlanId) {
        $plan = [string]$script:PlanId
        $metaPlan = [string]$meta.plan_id
        $metaTask = [string]$meta.task_id
        $matches = ($metaPlan -eq $plan) -or ($metaTask -and $metaTask.StartsWith($plan, [System.StringComparison]::OrdinalIgnoreCase)) -or ($task.StartsWith($plan, [System.StringComparison]::OrdinalIgnoreCase))
        if (-not $matches) { return $false }
    }
    return $true
}

function Test-PidAlive([int]$procId) {
    if ($procId -le 0) { return $false }
    try { Get-Process -Id $procId -ErrorAction Stop | Out-Null; return $true } catch { return $false }
}

function Get-LockInfo([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try { return Get-Content -LiteralPath $path -Raw | ConvertFrom-Json } catch { return $null }
}

function Acquire-WatchdogLock {
    $lockPath = $script:LockFile
    $lockDir = Split-Path -Parent $lockPath
    if (-not (Test-Path -LiteralPath $lockDir)) { New-Item -ItemType Directory -Path $lockDir -Force | Out-Null }
    $info = Get-LockInfo $lockPath
    if ($info -and $info.pid) {
        $pidValue = 0
        try { $pidValue = [int]$info.pid } catch { $pidValue = 0 }
        if ($pidValue -gt 0 -and -not (Test-PidAlive $pidValue) -and (Test-Path -LiteralPath $lockPath)) {
            try {
                $probe = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
                $probe.Dispose()
                Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
                Write-Log ("LOCK_STALE_REMOVED pid=" + $pidValue)
            } catch { }
        }
    }
    try {
        $script:LockStream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    } catch [System.IO.IOException] {
        $owner = Get-LockInfo $lockPath
        $ownerPid = if ($owner -and $owner.pid) { [string]$owner.pid } else { 'unknown' }
        Write-Output ("WATCHDOG_ALREADY_RUNNING pid=" + $ownerPid)
        exit 0
    }
    $record = [ordered]@{
        pid = $PID
        instance_id = $script:InstanceId
        started_at = (Get-UtcNowText)
        plan_id = $script:PlanId
        since = if ($script:AllScope) { 'ALL' } else { $script:SinceUtc.ToString('o', $invariant) }
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($record | ConvertTo-Json -Compress))
    $script:LockStream.SetLength(0)
    $script:LockStream.Write($bytes, 0, $bytes.Length)
    $script:LockStream.Flush()
    Write-Log ("LOCK_ACQUIRED pid=" + $PID + " instance=" + $script:InstanceId)
}

function Release-WatchdogLock {
    try {
        if ($script:LockStream) {
            $script:LockStream.Dispose()
            $script:LockStream = $null
        }
    } catch { }
    try {
        if (Test-Path -LiteralPath $script:LockFile) {
            $info = Get-LockInfo $script:LockFile
            if ($info -and [int]$info.pid -eq $PID) {
                Remove-Item -LiteralPath $script:LockFile -Force -ErrorAction SilentlyContinue
            }
        }
    } catch { }
}

function Test-RegistryCooled([string]$model) {
    if (-not $model) { return $false }
    $modelsScript = Join-Path $PSScriptRoot 'fleet-models.ps1'
    if (-not (Test-Path -LiteralPath $modelsScript)) { return $false }
    $registry = Join-Path $Dir 'models.json'
    & powershell -NoProfile -ExecutionPolicy Bypass -File $modelsScript -Registry $registry -Get $model 2>&1 | Out-Null
    return ($LASTEXITCODE -ne 0)
}

function Set-ModelCooled([string]$model, [string]$reason) {
    if (-not $model) { return }
    if (Test-RegistryCooled $model) { return }
    $modelsScript = Join-Path $PSScriptRoot 'fleet-models.ps1'
    if (-not (Test-Path -LiteralPath $modelsScript)) { return }
    $registry = Join-Path $Dir 'models.json'
    $minutes = [Math]::Max(1, $ModelSuspectWindowMinutes)
    & powershell -NoProfile -ExecutionPolicy Bypass -File $modelsScript -Registry $registry -Set $model -Status cooled -CooldownMinutes $minutes -Reason $reason 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Log ("MODEL_COOLED model=" + $model + " minutes=" + $minutes + " reason=" + $reason)
    } else {
        Write-Log ("MODEL_COOLDOWN_FAILED model=" + $model + " reason=" + $reason)
    }
}

function Get-NextModel([string]$model, [string]$task) {
    $metaFiles = @()
    if ($task) {
        $metaPath = Join-Path $Dir ($task + '.meta.json')
        if (Test-Path -LiteralPath $metaPath) {
            $metaFiles = @(Get-Item -LiteralPath $metaPath -ErrorAction SilentlyContinue)
        }
    }
    if ($metaFiles.Count -eq 0) {
        $metaFiles = @(Get-ChildItem -LiteralPath $Dir -Filter '*.meta.json' -File -ErrorAction SilentlyContinue)
    }
    foreach ($metaFile in $metaFiles) {
        try {
            $meta = Get-Content -LiteralPath $metaFile.FullName -Raw | ConvertFrom-Json
            if ([string]$meta.model -ne $model) { continue }
            foreach ($hop in @($meta.fallback_chain)) {
                $parts = ([string]$hop) -split '/', 2
                if ($parts.Count -eq 2 -and $parts[1] -and $parts[1] -ne $model) {
                    if (-not (Test-RegistryCooled $parts[1])) { return [string]$parts[1] }
                }
            }
        } catch { }
    }
    return ''
}

function Read-ModelHealth {
    $health = @{}
    if (-not (Test-Path -LiteralPath $script:ModelHealthPath)) { return $health }
    try {
        $raw = Get-Content -LiteralPath $script:ModelHealthPath -Raw | ConvertFrom-Json
        if ($raw.models) {
            foreach ($property in $raw.models.PSObject.Properties) {
                $events = @()
                foreach ($entry in @($property.Value.events)) {
                    if ($null -ne $entry) {
                        $events += @{ ts = [string]$entry.ts; task = [string]$entry.task; event = [string]$entry.event }
                    }
                }
                $health[[string]$property.Name] = @{ events = $events; last_alert_utc = [string]$property.Value.last_alert_utc }
            }
        }
    } catch {
        Write-Log ("MODEL_HEALTH_READ_FAILED error=" + $_.Exception.Message)
    }
    return $health
}

function Save-ModelHealth {
    $models = @{}
    foreach ($key in @($script:ModelHealth.Keys)) {
        $entry = $script:ModelHealth[$key]
        $models[$key] = @{ events = @($entry.events); last_alert_utc = [string]$entry.last_alert_utc }
    }
    $record = [ordered]@{
        updated_utc = (Get-UtcNowText)
        window_minutes = $ModelSuspectWindowMinutes
        threshold = $ModelSuspectThreshold
        models = $models
    }
    try {
        [System.IO.File]::WriteAllText($script:ModelHealthPath, ($record | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        Write-Log ("MODEL_HEALTH_WRITE_FAILED error=" + $_.Exception.Message)
    }
}

function Register-ModelFailure([string]$model, [string]$task, [string]$eventName) {
    if (-not $model) { return }
    $entry = $script:ModelHealth[$model]
    if (-not $entry) {
        $entry = @{ events = @(); last_alert_utc = '' }
        $script:ModelHealth[$model] = $entry
    }
    $events = @($entry.events)
    $events += @{ ts = (Get-UtcNowText); task = $task; event = $eventName }
    $cutoff = [DateTime]::UtcNow.AddMinutes(-$ModelSuspectWindowMinutes)
    $kept = @()
    foreach ($item in $events) {
        $ts = [DateTime]::MinValue
        try {
            $ts = [DateTime]::Parse([string]$item.ts, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        } catch {
            $ts = [DateTime]::UtcNow
        }
        if ($ts -ge $cutoff) { $kept += $item }
    }
    $entry.events = $kept
}

function Test-ModelSuspects {
    $actions = 0
    $cutoff = [DateTime]::UtcNow.AddMinutes(-$ModelSuspectWindowMinutes)
    $suspects = @()

    foreach ($model in @($script:ModelHealth.Keys)) {
        $entry = $script:ModelHealth[$model]
        $events = @($entry.events)

        # Prune before counting. The old code counted stale events forever, so a
        # 30-minute window could cool a model for failures from two hours ago.
        # That defect powered the 7-model cooling wave.
        $kept = @()
        foreach ($event in $events) {
            $ts = Parse-UtcText ([string]$event.ts)
            if ($ts -eq [DateTime]::MinValue) { $ts = [DateTime]::UtcNow }
            if ($ts -ge $cutoff) { $kept += $event }
        }
        $entry.events = $kept
        if ($kept.Count -lt $ModelSuspectThreshold) { continue }

        $lastAlert = [DateTime]::MinValue
        if ($entry.last_alert_utc) {
            $lastAlert = Parse-UtcText ([string]$entry.last_alert_utc)
        }
        if (([DateTime]::UtcNow - $lastAlert).TotalMinutes -lt $ModelSuspectWindowMinutes) { continue }

        $lastTask = ''
        $lastEvent = $kept[$kept.Count - 1]
        if ($lastEvent -and $lastEvent.task) { $lastTask = [string]$lastEvent.task }

        # Scope applies to model-suspect too: with -Since set, skip jobs whose
        # progress file is older than the window. No scope (-All / MinValue) or a
        # missing progress file keeps the existing emit behavior.
        if ($script:SinceUtc -ne [DateTime]::MinValue -and $lastTask) {
            $scopedProgress = Join-Path $Dir ($lastTask + '.progress')
            if (Test-Path -LiteralPath $scopedProgress) {
                try {
                    if ((Get-Item -LiteralPath $scopedProgress).LastWriteTimeUtc -lt $script:SinceUtc.AddSeconds(-30)) { continue }
                } catch { }
            }
        }

        $suspects += [pscustomobject]@{
            model = $model
            count = $kept.Count
            lastTask = $lastTask
            next = (Get-NextModel $model $lastTask)
        }
    }

    # One exhausted provider pool is not N bad models. While the quota window is
    # active, never cool the collateral; emit a single alert that names them.
    if ($script:QuotaActive -and $suspects.Count -gt 0) {
        $names = @($suspects | ForEach-Object { [string]$_.model })
        $detail = 'provider quota active; collateral_models=' + ($names -join ',') + ' suppressed=' + $names.Count + ' window=' + $ModelSuspectWindowMinutes + 'm'
        if ($script:QuotaInfo -and $script:QuotaInfo.expires_at) { $detail += ' quota_until=' + [string]$script:QuotaInfo.expires_at }
        $action = Get-AlertAction 'provider-quota' 'provider-quota' $detail
        $quotaKey = ''
        if ($script:QuotaInfo -and $script:QuotaInfo.set_at) { $quotaKey = [string]$script:QuotaInfo.set_at }
        $eventId = 'quota-suspects-' + (Get-Key ($quotaKey + '|' + ($names -join ',')))
        Write-Event -EventName 'provider-quota' -Task '' -ProgressPath '' -AgeMinutes 0 -LastMtime ([DateTime]::UtcNow) -LastLine '' -EventId $eventId -Attempt 0 -Fallback 'none' -FallbackExit $null -Target '' -Slice '' -Reason 'provider-quota' -StallClass 'provider-quota' -Detail $detail -Action $action -Model '' -Worker ''
        Write-Alert -EventName 'provider-quota' -Task '' -Worker '' -Model '' -Target '' -Slice '' -Reason 'provider-quota' -Action $action -Attempt 0 -Fallback 'none' -FallbackExit $null -Detail $detail -Severity 'high' -ProgressPath '' -EventId $eventId
        # Keep the health events (they are evidence) but never mark the models
        # suspect. Do not touch last_alert_utc: this was not a model verdict.
        return 1
    }

    foreach ($suspect in $suspects) {
        $model = [string]$suspect.model
        $entry = $script:ModelHealth[$model]
        $next = [string]$suspect.next
        $detail = 'model=' + $model + ' failures=' + $suspect.count + ' window=' + $ModelSuspectWindowMinutes + 'm'
        if ($next) { $detail += ' next=' + $next }
        $action = Get-AlertAction 'model-suspect' 'model-suspect' $detail
        $eventId = 'model-' + (Get-Key ($model + '|' + (Get-UtcNowText)))

        Set-ModelCooled $model ('model-suspect failures=' + $suspect.count)
        Write-Event -EventName 'model-suspect' -Task ([string]$suspect.lastTask) -ProgressPath '' -AgeMinutes 0 -LastMtime ([DateTime]::UtcNow) -LastLine '' -EventId $eventId -Attempt 0 -Fallback 'none' -FallbackExit $null -Target '' -Slice '' -Reason 'model-suspect' -StallClass 'model-suspect' -Detail $detail -Action $action -Model $model -Worker ''
        Write-Alert -EventName 'model-suspect' -Task ([string]$suspect.lastTask) -Worker '' -Model $model -Target '' -Slice '' -Reason 'model-suspect' -Action $action -Attempt 0 -Fallback 'none' -FallbackExit $null -Detail $detail -Severity 'medium' -ProgressPath '' -EventId $eventId
        $entry.last_alert_utc = (Get-UtcNowText)
        $actions++
    }
    return $actions
}

function Get-JobStateLabel([string]$task) {
    $path = Join-Path $Dir ($task + '.progress')
    if (-not (Test-Path -LiteralPath $path)) { return 'missing' }
    $summary = Get-JobSummary $path
    if ($summary.terminal) { return 'terminal:' + $summary.terminal }
    return 'active'
}

function Write-BossInbox {
    $alerts = New-Object System.Collections.Generic.List[object]
    if (Test-Path -LiteralPath $AlertFile) {
        try {
            $cutoff = [DateTime]::UtcNow.AddMinutes(-$InboxLookbackMinutes)
            foreach ($line in @(Get-Content -LiteralPath $AlertFile -ErrorAction SilentlyContinue)) {
                if (-not ([string]$line).Trim()) { continue }
                try {
                    $record = [string]$line | ConvertFrom-Json
                    $ts = [DateTime]::UtcNow
                    try {
                        $ts = [DateTime]::Parse([string]$record.ts, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
                    } catch { }
                    if ($ts -ge $cutoff) { $alerts.Add($record) }
                } catch { }
            }
        } catch { }
    }

    $recent = @($alerts.ToArray())
    if ($recent.Count -gt $InboxMaxRows) {
        $recent = @($recent[($recent.Count - $InboxMaxRows)..($recent.Count - 1)])
    }
    [array]::Reverse($recent)

    $unresolved = 0
    $body = New-Object System.Collections.Generic.List[string]
    foreach ($record in $recent) {
        $task = [string]$record.task
        $jobState = 'n/a'
        if ($task) { $jobState = Get-JobStateLabel $task }
        if ($jobState -ne 'terminal:DONE' -and $jobState -ne 'terminal:CANCELLED') { $unresolved++ }
        $body.Add('- [' + [string]$record.severity + '] ' + [string]$record.ts + ' event=' + [string]$record.event + ' task=' + $task + ' worker=' + [string]$record.worker + ' model=' + [string]$record.model + ' job=' + $jobState + ' reason=' + [string]$record.reason)
        if ($record.action) { $body.Add('  action: ' + [string]$record.action) }
    }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# FLEET BOSS INBOX')
    $lines.Add('')
    $lines.Add('persona: ' + $script:Persona)
    $lines.Add('boss: ' + $script:Boss)
    $lines.Add('updated: ' + (Get-UtcNowText))
    $lines.Add('window_minutes: ' + $InboxLookbackMinutes)
    if ($script:QuotaActive -and $script:QuotaInfo) {
        $lines.Add('provider_quota: ACTIVE source=' + [string]$script:QuotaInfo.source + ' until=' + [string]$script:QuotaInfo.expires_at + ' (hold dispatch; do not cool models)')
    } else {
        $lines.Add('provider_quota: inactive')
    }
    $lines.Add('unresolved_alerts: ' + $unresolved)
    $lines.Add('alerts_in_window: ' + $recent.Count)
    $lines.Add('')
    if ($body.Count -eq 0) { $lines.Add('- none') } else { foreach ($line in $body) { $lines.Add($line) } }
    $text = ($lines -join "`r`n") + "`r`n"
    try {
        [System.IO.File]::WriteAllText($InboxFile, $text, (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        Write-Log ("INBOX_WRITE_FAILED error=" + $_.Exception.Message)
    }
}

function Write-Health([int]$actions) {
    $mode = if ($Once) { 'once' } else { 'loop' }
    $quotaUntil = ''
    $quotaSource = ''
    if ($script:QuotaInfo) {
        $quotaUntil = [string]$script:QuotaInfo.expires_at
        $quotaSource = [string]$script:QuotaInfo.source
    }
    $record = [ordered]@{
        ts = (Get-UtcNowText)
        mode = $mode
        pid = $PID
        instance_id = $script:InstanceId
        persona = $script:Persona
        boss = $script:Boss
        dir = $Dir
        interval_seconds = $IntervalSeconds
        stale_minutes = $StaleMinutes
        auto_resume = [bool]$AutoResume
        scan_actions = $actions
        alert_total = [int]$script:AlertTotal
        jobs = @(Get-ChildItem -LiteralPath $Dir -Filter '*.progress' -File -ErrorAction SilentlyContinue).Count
        alert_file = $AlertFile
        stall_log = $StallLog
        plan_id = $script:PlanId
        since = if ($script:AllScope) { 'ALL' } else { $script:SinceUtc.ToString('o', $invariant) }
        lock_path = $script:LockFile
        scan_lease_job_id = $script:ScanLeaseJobId
        scan_lease_owner = if ($script:ScanLeaseInfo) { [string]$script:ScanLeaseInfo.owner } else { $script:ScanLeaseOwner }
        scan_lease_epoch = if ($script:ScanLeaseInfo) { [int]$script:ScanLeaseInfo.epoch } else { 0 }
        scan_lease_expires_at = if ($script:ScanLeaseInfo) { [string]$script:ScanLeaseInfo.expires_at } else { '' }
        scan_lease_status = $script:ScanLeaseStatus
        scan_lease_takeover = [bool]$script:ScanLeaseTakeover
        scan_lease_takeover_at = $script:ScanLeaseTakeoverAt
        scan_lease_ttl_seconds = $script:ScanLeaseTtlSeconds
        provider_quota_active = [bool]$script:QuotaActive
        provider_quota_until = $quotaUntil
        provider_quota_source = $quotaSource
        quota_file = $QuotaFile
        quota_watch = ([bool]$QuotaWatch -or [bool]$OpencodeLog)
        version = 2
    }
    try {
        [System.IO.File]::WriteAllText($HealthFile, ($record | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        Write-Log ("HEALTH_WRITE_FAILED error=" + $_.Exception.Message)
    }
}

function Test-SuccessorProgress([string]$task) {
    $files = @(Get-ChildItem -LiteralPath $Dir -Filter ($task + '-fb*.progress') -File -ErrorAction SilentlyContinue)
    return ($files.Count -gt 0)
}

function Invoke-Fallback([string]$task, [string]$progress, [string]$meta, [int]$attempt, [string]$eventId) {
    if (-not $FallbackCommand) {
        return [pscustomobject]@{ Status = 'none'; ExitCode = $null }
    }
    # Race-safe gate: quota may have been detected after the scan-level check.
    Update-QuotaState
    if (Test-QuotaHoldFallback) {
        Write-Log ("FALLBACK_HELD task=" + $task + " reason=provider-quota until=" + (Get-QuotaExpiresText))
        return [pscustomobject]@{ Status = 'quota-blocked'; ExitCode = 3 }
    }
    if (Test-SuccessorProgress -task $task) {
        Write-Log ("FALLBACK_SKIP task=" + $task + " reason=successor-progress")
        return [pscustomobject]@{ Status = 'skipped-successor'; ExitCode = $null }
    }
    $fallbackSummary = Get-JobSummary $progress
    if ([bool]$fallbackSummary.saw_done) {
        Write-Log ("FALLBACK_SKIP task=" + $task + " reason=done-report")
        return [pscustomobject]@{ Status = 'skipped-done'; ExitCode = $null }
    }
    $fallbackDir = Join-Path $Dir '.fallback'
    if (-not (Test-Path -LiteralPath $fallbackDir)) {
        New-Item -ItemType Directory -Path $fallbackDir -Force | Out-Null
    }
    $env:CYBERSTRIKE_PERSONA = $script:Persona
    $expanded = $FallbackCommand.Replace('{task}', $task).Replace('{progress}', $progress).Replace('{dir}', $Dir).Replace('{meta}', $meta).Replace('{attempt}', [string]$attempt).Replace('{event_id}', $eventId).Replace('{persona}', $script:Persona)
    $scriptPath = Join-Path $fallbackDir ($task + '-' + $eventId + '.ps1')
    $outPath = Join-Path $fallbackDir ($task + '-' + $eventId + '.out.log')
    $errPath = Join-Path $fallbackDir ($task + '-' + $eventId + '.err.log')
    try {
        [System.IO.File]::WriteAllText($scriptPath, $expanded + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = Get-PSHostPath
        $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $scriptPath + '"'
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        $psi.WorkingDirectory = $RepoRoot
        $process = New-Object System.Diagnostics.Process
        $process.StartInfo = $psi
        [void]$process.Start()
        try { $process.StandardInput.Close() } catch { }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
    } catch {
        Write-Log ("FALLBACK_START_FAILED task=" + $task + " error=" + $_.Exception.Message)
        return [pscustomobject]@{ Status = 'error'; ExitCode = $null }
    }

    $timedOut = $false
    try {
        if (-not $process.WaitForExit($FallbackTimeoutSeconds * 1000)) {
            $timedOut = $true
        }
    } catch {
        $timedOut = $true
    }
    if ($timedOut) {
        try { & taskkill.exe /PID $process.Id /T /F 2>$null | Out-Null } catch { }
        try { [void]$process.WaitForExit(5000) } catch { }
        if (-not $process.HasExited) {
            try { $process.Kill() } catch { }
            try { [void]$process.WaitForExit(2000) } catch { }
        }
    }

    $exitCode = $null
    try { if ($process.HasExited) { $exitCode = $process.ExitCode } } catch { }

    $outText = ''
    $errText = ''
    try { if ($stdoutTask.Wait(2000)) { $outText = $stdoutTask.Result } } catch { }
    try { if ($stderrTask.Wait(2000)) { $errText = $stderrTask.Result } } catch { }
    try { [System.IO.File]::WriteAllText($outPath, $outText, (New-Object System.Text.UTF8Encoding($false))) } catch { }
    try { [System.IO.File]::WriteAllText($errPath, $errText, (New-Object System.Text.UTF8Encoding($false))) } catch { }

    $status = if ($timedOut) { 'timeout' } elseif ($outText -match '(?m)^\[SKIP\]') { 'skipped-done' } elseif ($exitCode -eq 0) { 'ran' } else { 'error' }
    return [pscustomobject]@{ Status = $status; ExitCode = $exitCode }
}

function Invoke-Scan {
    # Harness-side quota probe runs first: a worker stuck in a TUI retry dialog
    # never writes LIMIT/ERROR, but opencode's own log records the provider error.
    $actions = Invoke-QuotaWatchProbe
    $now = [DateTime]::UtcNow
    $files = @(Get-ChildItem -LiteralPath $Dir -Filter '*.progress' -File -ErrorAction SilentlyContinue)
    $syntheticProgress = @{}

    # A worker can be dispatched and then fail before its mandatory START heartbeat.
    # In that case only the .meta.json exists, so the old progress-only scan was blind.
    # Seed a progress file from the meta timestamp so the normal stale/fallback path sees it.
    $knownProgress = @{}
    foreach ($file in $files) { $knownProgress[$file.BaseName] = $true }

    $metaFiles = @(Get-ChildItem -LiteralPath $Dir -Filter '*.meta.json' -File -ErrorAction SilentlyContinue)
    foreach ($metaFile in $metaFiles) {
        $task = $metaFile.Name -replace '\.meta\.json$', ''
        if ($knownProgress.ContainsKey($task)) { continue }
        if (-not (Test-JobInScope $task '')) { continue }

        $statePath = Join-Path $Dir ($task + '.state.json')
        $metaState = Read-State $statePath $task
        if ([bool]$metaState.terminal -or [bool]$metaState.blocked) { continue }

        $metaTs = $metaFile.LastWriteTimeUtc
        try {
            $meta = Get-Content -LiteralPath $metaFile.FullName -Raw | ConvertFrom-Json
            if ($meta.ts) {
                try {
                    $metaTs = [DateTime]::Parse([string]$meta.ts, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
                } catch { }
            }
        } catch { }

        $metaAge = ($now - $metaTs).TotalMinutes
        if ($metaAge -lt 0) {
            Write-Log ("META_ONLY_CLOCK_BACK task=" + $task + " mtime=" + $metaTs.ToString('o', $invariant))
            continue
        }
        if ($MetaLookbackMinutes -gt 0 -and $metaAge -gt $MetaLookbackMinutes) {
            Write-Log ("META_ONLY_SKIP task=" + $task + " age=" + [math]::Round($metaAge, 2) + "m")
            continue
        }

        $progressPath = Join-Path $Dir ($task + '.progress')
        try {
            $seed = 'QUEUED ' + $metaTs.ToString('o', $invariant) + ' ' + $task
            $encoding = New-Object System.Text.UTF8Encoding($false)
            $bytes = $encoding.GetBytes($seed + "`r`n")
            $stream = [System.IO.File]::Open($progressPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
            try {
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Flush()
            } finally {
                $stream.Dispose()
            }
            (Get-Item -LiteralPath $progressPath).LastWriteTimeUtc = $metaTs
            $files += Get-Item -LiteralPath $progressPath
            $syntheticProgress[$task] = $true
            Write-Log ("META_ONLY_PROGRESS task=" + $task + " age=" + [math]::Round($metaAge, 2) + "m path=" + $progressPath)
        } catch [System.IO.IOException] {
            # A concurrent dispatcher created it; the next scan will pick it up normally.
        } catch {
            Write-Log ("META_ONLY_SEED_FAILED task=" + $task + " error=" + $_.Exception.Message)
        }
    }

    foreach ($file in $files) {
        try {
            $task = $file.BaseName
            $statePath = Join-Path $Dir ($task + '.state.json')
            $markerPath = Join-Path $Dir ($task + '.stalled')
            $metaPath = Join-Path $Dir ($task + '.meta.json')
            if (-not (Test-JobInScope $task $file.FullName)) { continue }
            $state = Read-State $statePath $task
            $summary = Get-JobSummary $file.FullName
            if (-not $summary.exists) { continue }

            # Quota window ended: clear the hold so the normal stall/limit path
            # can resume this job on the next scan.
            if (-not $script:QuotaActive -and [bool]$state.quota_hold) {
                $state.quota_hold = $false
                Save-State $statePath $state
            }

            $mtime = (Get-Item -LiteralPath $file.FullName).LastWriteTimeUtc
            $lastLine = $summary.last_line
            $meta = Read-JobMeta $task
            $target = $meta.target
            $slice = $meta.slice
            $worker = $meta.worker
            $model = $meta.model


            if ($summary.terminal -eq 'DONE') {
                if ([bool]$state.stalled) {
                    Write-Event -EventName 'terminal' -Task $task -ProgressPath $file.FullName -AgeMinutes 0 -LastMtime $mtime -LastLine $lastLine -EventId ($task + '-' + $mtime.Ticks) -Attempt ([int]$state.attempts) -Fallback 'none' -FallbackExit $null -Target $target -Slice $slice -Reason 'terminal:DONE' -StallClass 'done' -Detail '' -Action '' -Model $model -Worker $worker
                    Remove-StalledMarker $markerPath
                    $actions++
                }
                if (-not [bool]$state.terminal -or [bool]$state.stalled -or [bool]$state.blocked) {
                    $state.terminal = $true
                    $state.stalled = $false
                    $state.blocked = $false
                    $state.last_stall_ticks = [long]0
                    Save-State $statePath $state
                }
                continue
            }

            if ($summary.terminal -eq 'CANCELLED') {
                if ([bool]$state.stalled) {
                    Write-Event -EventName 'terminal' -Task $task -ProgressPath $file.FullName -AgeMinutes 0 -LastMtime $mtime -LastLine $lastLine -EventId ($task + '-' + $mtime.Ticks) -Attempt ([int]$state.attempts) -Fallback 'none' -FallbackExit $null -Target $target -Slice $slice -Reason 'terminal:CANCELLED' -StallClass 'cancelled' -Detail '' -Action '' -Model $model -Worker $worker
                    Remove-StalledMarker $markerPath
                    $actions++
                }
                if (-not [bool]$state.terminal -or [bool]$state.stalled -or [bool]$state.blocked) {
                    $state.terminal = $true
                    $state.stalled = $false
                    $state.blocked = $false
                    $state.last_stall_ticks = [long]0
                    Save-State $statePath $state
                }
                continue
            }

            if ($summary.terminal -eq 'LIMIT') {
                $limitKey = Get-Key $summary.limit_line
                if ($state.limit_key -ne $limitKey) {
                    $limitClass = Get-LimitClass $summary.limit_detail
                    $reason = 'limit:' + $limitClass
                    $action = Get-AlertAction 'limit' $limitClass $summary.limit_detail
                    $attempt = [int]$state.attempts
                    $fallback = 'none'
                    $fallbackExit = $null
                    $eventId = $task + '-limit-' + $limitKey
                    if ($script:QuotaActive -and (Test-QuotaHoldFallback) -and $AutoResume -and $FallbackCommand -and $attempt -lt $MaxFallbacks) {
                        if ([bool]$state.quota_hold) { continue }
                        $holdAction = 'provider quota active until ' + (Get-QuotaExpiresText) + ': auto-resume held. Do not cool this model; resume after the quota window expires or the key/IP is rotated.'
                        $holdDetail = $summary.limit_detail + ' quota_until=' + (Get-QuotaExpiresText)
                        Write-Event -EventName 'limit' -Task $task -ProgressPath $file.FullName -AgeMinutes 0 -LastMtime $mtime -LastLine $lastLine -EventId ($eventId + '-quota') -Attempt $attempt -Fallback 'quota-hold' -FallbackExit $null -Target $target -Slice $slice -Reason $reason -StallClass 'limit' -Detail $holdDetail -Action $holdAction -Model $model -Worker $worker
                        Write-Alert -EventName 'limit' -Task $task -Worker $worker -Model $model -Target $target -Slice $slice -Reason $reason -Action $holdAction -Attempt $attempt -Fallback 'quota-hold' -FallbackExit $null -Detail $holdDetail -Severity 'high' -ProgressPath $file.FullName -EventId ($eventId + '-quota')
                        $state.quota_hold = $true
                        $state.limit_key = ''
                        $state.terminal = $false
                        $state.stalled = $false
                        Save-State $statePath $state
                        $actions++
                        continue
                    }
                    if ($AutoResume -and $FallbackCommand -and $attempt -lt $MaxFallbacks) {
                        $attempt++
                        $result = Invoke-Fallback -task $task -progress $file.FullName -meta $metaPath -attempt $attempt -eventId $eventId
                        $fallback = $result.Status
                        $fallbackExit = $result.ExitCode
                        $fallbackData = (@{ attempt = $attempt; fallback = $fallback; exit_code = $fallbackExit } | ConvertTo-Json -Compress)
                        Write-ConsumerEvent -EventName 'watchdog.fallback' -EventId ($eventId + '-fallback') -JobId $task -Status $fallback -Detail $summary.limit_detail -Target $target -Slice $slice -Model $model -Worker $worker -DataJson $fallbackData
                        if ($fallback -eq 'quota-blocked') {
                            $holdAction = 'provider quota active: fallback launcher refused. Attempt rolled back; resume after the quota window expires.'
                            $holdDetail = $summary.limit_detail + ' quota_until=' + (Get-QuotaExpiresText)
                            Write-Event -EventName 'provider-quota' -Task $task -ProgressPath $file.FullName -AgeMinutes 0 -LastMtime $mtime -LastLine $lastLine -EventId ($eventId + '-quota-race') -Attempt ($attempt - 1) -Fallback 'quota-hold' -FallbackExit 3 -Target $target -Slice $slice -Reason 'provider-quota' -StallClass 'provider-quota' -Detail $holdDetail -Action $holdAction -Model $model -Worker $worker
                            Write-Alert -EventName 'provider-quota' -Task $task -Worker $worker -Model $model -Target $target -Slice $slice -Reason 'provider-quota' -Action $holdAction -Attempt ($attempt - 1) -Fallback 'quota-hold' -FallbackExit 3 -Detail $holdDetail -Severity 'high' -ProgressPath $file.FullName -EventId ($eventId + '-quota-race')
                            $state.attempts = $attempt - 1
                            $state.quota_hold = $true
                            $state.limit_key = ''
                            $state.terminal = $false
                            $state.stalled = $false
                            Save-State $statePath $state
                            $actions++
                            continue
                        }
                    }
                    Write-Event -EventName 'limit' -Task $task -ProgressPath $file.FullName -AgeMinutes 0 -LastMtime $mtime -LastLine $lastLine -EventId $eventId -Attempt $attempt -Fallback $fallback -FallbackExit $fallbackExit -Target $target -Slice $slice -Reason $reason -StallClass 'limit' -Detail $summary.limit_detail -Action $action -Model $model -Worker $worker
                    Write-Alert -EventName 'limit' -Task $task -Worker $worker -Model $model -Target $target -Slice $slice -Reason $reason -Action $action -Attempt $attempt -Fallback $fallback -FallbackExit $fallbackExit -Detail $summary.limit_detail -Severity 'high' -ProgressPath $file.FullName -EventId $eventId
                    $fallbackFailed = ($fallback -eq 'error' -or $fallback -eq 'timeout')
                    if ($AutoResume -and $FallbackCommand -and $fallbackFailed -and $attempt -lt $MaxFallbacks) {
                        # Launcher failed before touching progress: retry next scan on the next hop.
                        $state.limit_key = ''
                    } else {
                        $state.limit_key = $limitKey
                    }
                    if ($AutoResume -and $FallbackCommand -and $fallbackFailed -and $attempt -ge $MaxFallbacks -and -not [bool]$state.blocked) {
                        $blockedAction = Get-AlertAction 'blocked' 'limit' $summary.limit_detail
                        $blockedId = $eventId + '-blocked'
                        Write-Event -EventName 'blocked' -Task $task -ProgressPath $file.FullName -AgeMinutes 0 -LastMtime $mtime -LastLine $lastLine -EventId $blockedId -Attempt $attempt -Fallback 'none' -FallbackExit $null -Target $target -Slice $slice -Reason 'models exhausted' -StallClass 'limit' -Detail $summary.limit_detail -Action $blockedAction -Model $model -Worker $worker
                        Write-Alert -EventName 'blocked' -Task $task -Worker $worker -Model $model -Target $target -Slice $slice -Reason 'models exhausted' -Action $blockedAction -Attempt $attempt -Fallback 'none' -FallbackExit $null -Detail $summary.limit_detail -Severity 'high' -ProgressPath $file.FullName -EventId $blockedId
                        $state.blocked = $true
                        $actions++
                    }
                    $state.attempts = $attempt
                    $state.terminal = $true
                    $state.stalled = $false
                    $state.last_stall_ticks = [long]0
                    Remove-StalledMarker $markerPath
                    Save-State $statePath $state
                    Register-ModelFailure $model $task 'limit'
                    $actions++
                } elseif (-not [bool]$state.terminal) {
                    $state.terminal = $true
                    $state.stalled = $false
                    Save-State $statePath $state
                }
                continue
            }

            # A worker that hits a provider error can self-report it with an ERROR heartbeat.
            # Surface every distinct ERROR line that is newer than the last START/STEP; do not
            # auto-resume (the worker may still be alive and retrying). Terminal events win:
            # DONE/CANCELLED/LIMIT are handled above so a late ERROR cannot mask them.
            $activeErrors = @()
            foreach ($errorRecord in @($summary.error_lines)) {
                if ([int]$errorRecord.index -le $summary.last_activity_index) { continue }
                $activeErrors += $errorRecord
            }
            if ($activeErrors.Count -gt 0) {
                $changed = $false
                foreach ($errorRecord in $activeErrors) {
                    $errorKey = Get-Key $errorRecord.line
                    if ($state.error_keys -contains $errorKey) { continue }
                    $errorClass = Get-ErrorClass $errorRecord.detail
                    $reason = 'error:' + $errorClass
                    $action = Get-AlertAction 'error' $errorClass $errorRecord.detail
                    $eventId = $task + '-error-' + $errorKey
                    Write-Event -EventName 'error' -Task $task -ProgressPath $file.FullName -AgeMinutes 0 -LastMtime $mtime -LastLine $lastLine -EventId $eventId -Attempt ([int]$state.attempts) -Fallback 'none' -FallbackExit $null -Target $target -Slice $slice -Reason $reason -StallClass $errorClass -Detail $errorRecord.detail -Action $action -Model $model -Worker $worker
                    Write-Alert -EventName 'error' -Task $task -Worker $worker -Model $model -Target $target -Slice $slice -Reason $reason -Action $action -Attempt ([int]$state.attempts) -Fallback 'none' -FallbackExit $null -Detail $errorRecord.detail -Severity 'high' -ProgressPath $file.FullName -EventId $eventId
                    $state.error_key = $errorKey
                    $state.error_keys += $errorKey
                    $changed = $true
                    Register-ModelFailure $model $task 'error'
                    $actions++
                }
                if ($changed) { Save-State $statePath $state }
                # A self-reported provider error is a hold while the progress file is
                # fresh. Once it is stale and ERROR is still the last line, the worker
                # died after reporting it: fall through to the stall/fallback path.
                $errorAgeMinutes = ($now - $mtime).TotalMinutes
                $lastLineIsError = ([string]$summary.last_line -match '^ERROR(\s|$)')
                if ($changed -or -not $lastLineIsError -or $errorAgeMinutes -lt $StaleMinutes) {
                    continue
                }
            }

            if ([bool]$state.terminal) {
                $state.terminal = $false
                $state.stalled = $false
                $state.last_stall_ticks = [long]0
                Save-State $statePath $state
            }

            $ageMinutes = ($now - $mtime).TotalMinutes
            if ($ageMinutes -lt 0) {
                if (-not [bool]$state.clock_back) {
                    Write-Log ("CLOCK_BACK task=" + $task + " mtime=" + $mtime.ToString('o', $invariant))
                    $state.clock_back = $true
                    Save-State $statePath $state
                }
                continue
            }
            if ([bool]$state.clock_back) {
                $state.clock_back = $false
                Save-State $statePath $state
            }

            # Anti-loop: a worker repeating an identical command keeps the
            # .progress mtime fresh, so the stale-clock path never fires.
            # Three consecutive identical STEP commands is a loop: send one
            # corrective resume per signature, then close the slice.
            if ([int]$summary.repeat_steps -ge 3) {
                $repeatKey = Get-Key ([string]$summary.last_command)
                if ([string]$state.repeat_key -ne $repeatKey) {
                    $state.repeat_key = $repeatKey
                    $loopId = $task + '-loop-' + $repeatKey
                    $loopDetail = 'repeat_steps=' + $summary.repeat_steps + ' last_step=' + $summary.last_step + ' command="' + $summary.last_command + '"'
                    if ($AutoResume -and $FallbackCommand -and [int]$state.attempts -lt $MaxFallbacks) {
                        $state.attempts = [int]$state.attempts + 1
                        $result = Invoke-Fallback -task $task -progress $file.FullName -meta $metaPath -attempt $state.attempts -eventId $loopId
                        $fallback = $result.Status
                        $fallbackExit = $result.ExitCode
                        $loopAction = 'corrective resume sent: worker repeated the same command; the new worker must change one flag, tool, or path and never repeat a recorded STEP command.'
                        Write-Event -EventName 'stalled' -Task $task -ProgressPath $file.FullName -AgeMinutes $ageMinutes -LastMtime $mtime -LastLine $lastLine -EventId $loopId -Attempt $state.attempts -Fallback $fallback -FallbackExit $fallbackExit -Target $target -Slice $slice -Reason 'repeat-command' -StallClass 'repeat-command' -Detail $loopDetail -Action $loopAction -Model $model -Worker $worker
                        Write-Alert -EventName 'stalled' -Task $task -Worker $worker -Model $model -Target $target -Slice $slice -Reason 'repeat-command' -Action $loopAction -Attempt $state.attempts -Fallback $fallback -FallbackExit $fallbackExit -Detail $loopDetail -Severity 'high' -ProgressPath $file.FullName -EventId $loopId
                        Set-StalledMarker $markerPath $task $file.FullName $mtime $state.attempts $fallback 'repeat-command'
                        $state.stalled = $true
                        $state.last_stall_ticks = $mtime.Ticks
                        Save-State $statePath $state
                        $actions++
                    } else {
                        $loopAction = 'worker is looping on an identical command and no distinct-model fallback is available; slice closed.'
                        Write-Event -EventName 'blocked' -Task $task -ProgressPath $file.FullName -AgeMinutes $ageMinutes -LastMtime $mtime -LastLine $lastLine -EventId $loopId -Attempt ([int]$state.attempts) -Fallback 'none' -FallbackExit $null -Target $target -Slice $slice -Reason 'repeat-command' -StallClass 'repeat-command' -Detail $loopDetail -Action $loopAction -Model $model -Worker $worker
                        Write-Alert -EventName 'blocked' -Task $task -Worker $worker -Model $model -Target $target -Slice $slice -Reason 'repeat-command' -Action $loopAction -Attempt ([int]$state.attempts) -Fallback 'none' -FallbackExit $null -Detail $loopDetail -Severity 'high' -ProgressPath $file.FullName -EventId $loopId
                        $state.blocked = $true
                        $state.stalled = $true
                        $state.last_stall_ticks = $mtime.Ticks
                        Save-State $statePath $state
                        $actions++
                    }
                }
                continue
            }

            if ($ageMinutes -lt $StaleMinutes) {
                if ([bool]$state.stalled) {
                    Write-Event -EventName 'resumed' -Task $task -ProgressPath $file.FullName -AgeMinutes $ageMinutes -LastMtime $mtime -LastLine $lastLine -EventId ($task + '-' + $mtime.Ticks) -Attempt ([int]$state.attempts) -Fallback 'none' -FallbackExit $null -Target $target -Slice $slice -Reason 'activity' -StallClass '' -Detail '' -Action '' -Model $model -Worker $worker
                    Remove-StalledMarker $markerPath
                    $state.stalled = $false
                    $state.last_stall_ticks = [long]0
                    Save-State $statePath $state
                    $actions++
                }
                continue
            }

            $ticks = $mtime.Ticks
            if ([bool]$state.stalled -and [long]$state.last_stall_ticks -eq $ticks) {
                continue
            }

            # Provider quota window: hold the fallback launch. Sending another
            # model into an exhausted free pool burns the pool and produces the
            # false "model-suspect" cascade. Retry when the window expires.
            if ($script:QuotaActive -and (Test-QuotaHoldFallback)) {
                if (-not [bool]$state.quota_hold) {
                    $holdDetail = 'fallback held; quota until=' + (Get-QuotaExpiresText) + '; last_step=' + $summary.last_step + ' steps=' + $summary.step_count
                    $holdAction = 'provider quota active: fallback held, job left stalled. Do not cool this model; resume after the quota window expires or the key/IP is rotated.'
                    $holdId = $task + '-quota-hold-' + (Get-Key ([string]$ticks + '|' + (Get-QuotaExpiresText)))
                    Write-Event -EventName 'provider-quota' -Task $task -ProgressPath $file.FullName -AgeMinutes $ageMinutes -LastMtime $mtime -LastLine $lastLine -EventId $holdId -Attempt ([int]$state.attempts) -Fallback 'quota-hold' -FallbackExit $null -Target $target -Slice $slice -Reason 'provider-quota' -StallClass 'provider-quota' -Detail $holdDetail -Action $holdAction -Model $model -Worker $worker
                    Write-Alert -EventName 'provider-quota' -Task $task -Worker $worker -Model $model -Target $target -Slice $slice -Reason 'provider-quota' -Action $holdAction -Attempt ([int]$state.attempts) -Fallback 'quota-hold' -FallbackExit $null -Detail $holdDetail -Severity 'high' -ProgressPath $file.FullName -EventId $holdId
                    $state.quota_hold = $true
                    Save-State $statePath $state
                    $actions++
                }
                continue
            }

            $eventId = $task + '-' + $ticks
            $attempt = [int]$state.attempts
            $stallClass = if (-not $summary.started) { 'no-start' } elseif ($summary.step_count -eq 0) { 'no-progress' } else { 'silent-exit' }
            $detail = 'last_step=' + $summary.last_step + ' steps=' + $summary.step_count
            if ($summary.last_line) { $detail += ' last="' + $summary.last_line + '"' }

            if ($attempt -ge $MaxFallbacks) {
                if (-not [bool]$state.blocked) {
                    $blockedAction = Get-AlertAction 'blocked' $stallClass $detail
                    Write-Event -EventName 'blocked' -Task $task -ProgressPath $file.FullName -AgeMinutes $ageMinutes -LastMtime $mtime -LastLine $lastLine -EventId $eventId -Attempt $attempt -Fallback 'none' -FallbackExit $null -Target $target -Slice $slice -Reason 'models exhausted' -StallClass $stallClass -Detail $detail -Action $blockedAction -Model $model -Worker $worker
                    Write-Alert -EventName 'blocked' -Task $task -Worker $worker -Model $model -Target $target -Slice $slice -Reason 'models exhausted' -Action $blockedAction -Attempt $attempt -Fallback 'none' -FallbackExit $null -Detail $detail -Severity 'high' -ProgressPath $file.FullName -EventId $eventId
                    $state.blocked = $true
                    Set-StalledMarker $markerPath $task $file.FullName $mtime $attempt 'blocked' 'models exhausted'
                    Register-ModelFailure $model $task 'blocked'
                    $actions++
                }
            } else {
                $state.attempts = $attempt + 1
                $fallback = 'none'
                $fallbackExit = $null
                if ($FallbackCommand) {
                    $result = Invoke-Fallback -task $task -progress $file.FullName -meta $metaPath -attempt $state.attempts -eventId $eventId
                    $fallback = $result.Status
                    $fallbackExit = $result.ExitCode
                    $fallbackData = (@{ attempt = $state.attempts; fallback = $fallback; exit_code = $fallbackExit } | ConvertTo-Json -Compress)
                    Write-ConsumerEvent -EventName 'watchdog.fallback' -EventId ($eventId + '-fallback') -JobId $task -Status $fallback -Detail $detail -Target $target -Slice $slice -Model $model -Worker $worker -DataJson $fallbackData
                    if ($fallback -eq 'quota-blocked') {
                        $holdAction = 'provider quota active: fallback launcher refused. Attempt rolled back; resume after the quota window expires.'
                        $holdDetail = $detail + ' quota_until=' + (Get-QuotaExpiresText)
                        Write-Event -EventName 'provider-quota' -Task $task -ProgressPath $file.FullName -AgeMinutes $ageMinutes -LastMtime $mtime -LastLine $lastLine -EventId ($eventId + '-quota-race') -Attempt $attempt -Fallback 'quota-hold' -FallbackExit 3 -Target $target -Slice $slice -Reason 'provider-quota' -StallClass 'provider-quota' -Detail $holdDetail -Action $holdAction -Model $model -Worker $worker
                        Write-Alert -EventName 'provider-quota' -Task $task -Worker $worker -Model $model -Target $target -Slice $slice -Reason 'provider-quota' -Action $holdAction -Attempt $attempt -Fallback 'quota-hold' -FallbackExit 3 -Detail $holdDetail -Severity 'high' -ProgressPath $file.FullName -EventId ($eventId + '-quota-race')
                        $state.attempts = $attempt
                        $state.quota_hold = $true
                        $state.stalled = $false
                        Save-State $statePath $state
                        $actions++
                        continue
                    }
                    if ($fallback -eq 'skipped-done') {
                        # Progress gained a DONE report between the scan and the launcher.
                        $state.attempts = $attempt
                        $state.terminal = $true
                        $state.stalled = $false
                        $state.last_stall_ticks = [long]0
                        Remove-StalledMarker $markerPath
                        Save-State $statePath $state
                        Write-Log ("STALL_SKIP_DONE task=" + $task)
                        $actions++
                        continue
                    }
                }
                $action = Get-AlertAction 'stalled' $stallClass $detail
                Write-Event -EventName 'stalled' -Task $task -ProgressPath $file.FullName -AgeMinutes $ageMinutes -LastMtime $mtime -LastLine $lastLine -EventId $eventId -Attempt $state.attempts -Fallback $fallback -FallbackExit $fallbackExit -Target $target -Slice $slice -Reason $stallClass -StallClass $stallClass -Detail $detail -Action $action -Model $model -Worker $worker
                Write-Alert -EventName 'stalled' -Task $task -Worker $worker -Model $model -Target $target -Slice $slice -Reason $stallClass -Action $action -Attempt $state.attempts -Fallback $fallback -FallbackExit $fallbackExit -Detail $detail -Severity 'high' -ProgressPath $file.FullName -EventId $eventId
                Set-StalledMarker $markerPath $task $file.FullName $mtime $state.attempts $fallback $stallClass
                Register-ModelFailure $model $task 'stalled'
                $actions++
            }

            $state.stalled = $true
            if ($fallback -eq 'error' -or $fallback -eq 'timeout') {
                # A failed launcher must not freeze the job: next scan retries the next hop.
                $state.last_stall_ticks = [long]0
            } else {
                $state.last_stall_ticks = $ticks
            }
            Save-State $statePath $state
        } catch {
            Write-Log ("ERROR file=" + $file.Name + " error=" + $_.Exception.Message)
        }
    }

    $actions += Test-ModelSuspects
    $scanFiles = @($files).Count
    $scanData = [ordered]@{
        files = $scanFiles
        actions = $actions
        persona = $script:Persona
        boss = $script:Boss
        stale_minutes = $StaleMinutes
        interval_seconds = $IntervalSeconds
    } | ConvertTo-Json -Compress
    Write-ConsumerEvent -EventName 'watchdog.scan' -EventId ('watchdog-scan-' + [DateTime]::UtcNow.Ticks) -Status 'scan' -Detail ('files=' + $scanFiles + ' actions=' + $actions) -DataJson $scanData
    Save-ModelHealth
    Write-BossInbox
    Write-Health $actions
    return $actions
}

if (Test-Path -LiteralPath $AlertFile) {
    try {
        $script:AlertTotal = @(Get-Content -LiteralPath $AlertFile -ErrorAction SilentlyContinue | Where-Object { ([string]$_).Trim() }).Count
    } catch { }
}
$script:ModelHealth = Read-ModelHealth

Acquire-WatchdogLock
Write-Health 0
Acquire-ScanLease
if ($script:ScanLeaseStatus -eq 'held') {
    Write-Health 0
    Release-WatchdogLock
    exit 0
}
try {
    if ($Once) {
        try {
            $actions = Invoke-Scan
            if ($actions -gt 0) { exit 0 } else { exit 2 }
        } finally {
            Release-ScanLease
        }
    }

    $started = [DateTime]::UtcNow
    Write-Log ("WATCHDOG start dir=" + $Dir + " persona=" + $Persona + " boss=" + $Boss + " stale=" + $StaleMinutes + "min interval=" + $IntervalSeconds + "s maxFallbacks=" + $MaxFallbacks + " autoResume=" + [bool]$AutoResume + " plan=" + $script:PlanId + " since=" + $(if ($script:AllScope) { 'ALL' } else { $script:SinceUtc.ToString('o', $invariant) }))
    while ($true) {
        Renew-ScanLease
        Invoke-Scan | Out-Null
        if ($MaxMinutes -gt 0 -and ([DateTime]::UtcNow - $started).TotalMinutes -ge $MaxMinutes) {
            break
        }
        Start-Sleep -Seconds $IntervalSeconds
    }
} finally {
    Release-ScanLease
    Write-Log 'WATCHDOG stopped'
    Release-WatchdogLock
}
exit 0
