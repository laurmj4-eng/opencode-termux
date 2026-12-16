[CmdletBinding()]
param(
    [string]$Dir = '',

    [int]$IntervalSeconds = 30,

    [int]$StaleMinutes = 5,

    [int]$MaxMinutes = 0,

    [string]$FallbackCommand,

    [switch]$UseFallbackScript,

    [int]$FallbackTimeoutSeconds = 600,

    [int]$MaxFallbacks = 2,

    [string]$LogFile,

    [string]$StallLog,

    [string]$AlertFile,

    [string]$InboxFile,

    [string]$HealthFile,

    [string]$Persona,

    [string]$Boss,

    [switch]$AutoResume,

    [switch]$NoAutoResume,

    [int]$ModelSuspectThreshold = 2,

    [int]$ModelSuspectWindowMinutes = 30,

    [int]$InboxLookbackMinutes = 180,

    # Provider-quota watch: on by default. The daemon tails opencode's own log
    # for free-usage errors, sets provider-quota.json, and holds fallbacks.
    [string]$QuotaFile,

    [string]$OpencodeLog,

    [switch]$QuotaWatch,

    [switch]$NoQuotaWatch,

    [int]$QuotaTtlMinutes = 15,

    [int]$QuotaLookbackMinutes = 10,

    [int]$QuotaScanBytes = 4194304,

    [string]$PlanId,

    [string]$Since,

    [int]$ScanLeaseTtlSeconds = 0,

    [switch]$All,

    [switch]$Restart,

    [switch]$DryRun,

    [switch]$Stop,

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
$psHost = Get-PSHostPath

if (-not $Dir) { $Dir = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet' }

$Dir = [IO.Path]::GetFullPath($Dir)
if (-not (Test-Path -LiteralPath $Dir)) {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
}
if (-not $LogFile) { $LogFile = Join-Path $Dir 'watchdog.log' }
if (-not $StallLog) { $StallLog = Join-Path $Dir 'stalls.jsonl' }
if (-not $AlertFile) { $AlertFile = Join-Path $Dir 'boss-alerts.jsonl' }
if (-not $InboxFile) { $InboxFile = Join-Path $Dir 'boss-inbox.md' }
if (-not $HealthFile) { $HealthFile = Join-Path $Dir 'watchdog-health.json' }
if (-not $QuotaFile) { $QuotaFile = Join-Path $Dir 'provider-quota.json' }
$effectiveQuotaWatch = -not [bool]$NoQuotaWatch

$watchdog = Join-Path $PSScriptRoot 'fleet-progress-watchdog.ps1'
$pidFile = Join-Path $Dir 'watchdog.pid'
$fallbackFile = Join-Path $Dir 'fallback-command.txt'
$lockFile = Join-Path $Dir 'watchdog.lock'

function Get-LockInfo([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try { return Get-Content -LiteralPath $path -Raw | ConvertFrom-Json } catch { return $null }
}

function Test-PidAlive([int]$procId) {
    if ($procId -le 0) { return $false }
    try { Get-Process -Id $procId -ErrorAction Stop | Out-Null; return $true } catch { return $false }
}

function Test-LockHeld([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    try {
        $fs = [System.IO.File]::Open($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $fs.Dispose()
        return $false
    } catch [System.IO.IOException] {
        return $true
    } catch {
        return $false
    }
}

function Get-LiveLockOwner([string]$path) {
    $info = Get-LockInfo $path
    $held = Test-LockHeld $path
    $pidAlive = $false
    $pidValue = 0
    if ($info -and $info.pid) {
        try { $pidValue = [int]$info.pid } catch { $pidValue = 0 }
        $pidAlive = Test-PidAlive $pidValue
    }
    if ($held -and $pidAlive) {
        return [pscustomobject]@{ Live = $true; Pid = $pidValue; Held = $true; PidAlive = $true; Info = $info }
    }
    if ($held -and -not $pidAlive) {
        # Held by unknown/live process without matching PID info - treat as live to be safe.
        return [pscustomobject]@{ Live = $true; Pid = $pidValue; Held = $true; PidAlive = $false; Info = $info }
    }
    if (-not $held -and $pidAlive -and (Test-WatchdogPid ([string]$pidValue))) {
        return [pscustomobject]@{ Live = $true; Pid = $pidValue; Held = $false; PidAlive = $true; Info = $info }
    }
    return [pscustomobject]@{ Live = $false; Pid = $pidValue; Held = $held; PidAlive = $pidAlive; Info = $info }
}

function Clear-StaleLock([string]$path) {
    $owner = Get-LiveLockOwner $path
    if ($owner.Live) { return $owner }
    if (Test-Path -LiteralPath $path) {
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    }
    return $owner
}

if (-not (Test-Path -LiteralPath $watchdog)) {
    Write-Error ("start-fleet-progress-watchdog: watchdog not found: " + $watchdog)
    exit 1
}

function Test-WatchdogPid([string]$candidate) {
    if ($candidate -notmatch '^\d+$') { return $false }
    $procId = [int]$candidate
    # Unix: cmdline lives in /proc; Get-CimInstance is Windows-only.
    if ($IsLinux -or $IsMacOS) {
        $cmdFile = '/proc/' + $procId + '/cmdline'
        if (-not (Test-Path -LiteralPath $cmdFile)) { return $false }
        try {
            $raw = [IO.File]::ReadAllText($cmdFile)
            $commandLine = ($raw -replace "`0", ' ').Trim()
            if ($commandLine) {
                return [bool]($commandLine -match '(?:^|[\s\\/])fleet-progress-watchdog\.ps1(?:\s|$)')
            }
        } catch { return $false }
        return $false
    }
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        try {
            $proc = Get-CimInstance Win32_Process -Filter ('ProcessId = ' + $procId) -ErrorAction Stop
            if ($proc) {
                $commandLine = [string]$proc.CommandLine
                if ($commandLine) {
                    return [bool]($commandLine -match '(?:^|[\s\\/])fleet-progress-watchdog\.ps1(?:\s|$)')
                }
            }
        } catch {
            return $false
        }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

function Release-ScanLease {
    # A force-killed daemon cannot release its own scan lease in finally; the
    # next watchdog then sees SCAN_LEASE_HELD and exits. Release it here so a
    # restart is not blocked for the full lease TTL.
    $leaseScript = Join-Path $PSScriptRoot 'fleet-lease.ps1'
    if (-not (Test-Path -LiteralPath $leaseScript)) { return }
    try {
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $leaseScript -Dir $Dir -JobId 'watchdog-scan' -Owner 'watchdog' -Release 2>&1
        $text = (($out | ForEach-Object { [string]$_ }) -join ' ').Trim()
        Write-Output ('SCAN_LEASE_RELEASED ' + $text)
    } catch { }
}

if ($Stop) {
    $existingPid = ''
    if (Test-Path -LiteralPath $pidFile) { $existingPid = (Get-Content -LiteralPath $pidFile -Raw).Trim() }
    $lockOwner = Get-LiveLockOwner $lockFile
    if (-not $existingPid -and $lockOwner.Pid -gt 0) { $existingPid = [string]$lockOwner.Pid }
    if (-not $existingPid) {
        Clear-StaleLock $lockFile | Out-Null
        Write-Output 'WATCHDOG_NOT_RUNNING'
        exit 0
    }
    $stopped = $false
    $isWatchdog = Test-WatchdogPid $existingPid
    if ($isWatchdog) {
        try {
            Stop-Process -Id ([int]$existingPid) -Force -ErrorAction Stop
            $stopped = $true
        } catch {
            $stopped = $false
        }
    }
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    Release-ScanLease
    Start-Sleep -Milliseconds 100
    Clear-StaleLock $lockFile | Out-Null
    if (Test-Path -LiteralPath $HealthFile) {
        try {
            $health = Get-Content -LiteralPath $HealthFile -Raw | ConvertFrom-Json
            $health | Add-Member -NotePropertyName status -NotePropertyValue 'stopped' -Force
            $health | Add-Member -NotePropertyName stopped_utc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force
            [System.IO.File]::WriteAllText($HealthFile, ($health | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
        } catch { }
    }
    if ($stopped) { Write-Output ('WATCHDOG_STOPPED PID=' + $existingPid) }
    elseif ($isWatchdog) { Write-Output ('WATCHDOG_STOP_FAILED PID=' + $existingPid) }
    else { Write-Output ('WATCHDOG_STALE_PID=' + $existingPid) }
    exit 0
}

$lockOwner = Get-LiveLockOwner $lockFile
if ($lockOwner.Live) {
    Write-Output ('WATCHDOG_ALREADY_RUNNING pid=' + $lockOwner.Pid)
    exit 0
}
if ($Restart) {
    Clear-StaleLock $lockFile | Out-Null
    Release-ScanLease
    if (Test-Path -LiteralPath $pidFile) {
        $existingPid = (Get-Content -LiteralPath $pidFile -Raw).Trim()
        if (-not (Test-WatchdogPid $existingPid)) { Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue }
    }
}
$lockOwner = Get-LiveLockOwner $lockFile
if ($lockOwner.Live) {
    Write-Output ('WATCHDOG_ALREADY_RUNNING pid=' + $lockOwner.Pid)
    exit 0
}
if (Test-Path -LiteralPath $pidFile) {
    $existingPid = (Get-Content -LiteralPath $pidFile -Raw).Trim()
    if (Test-WatchdogPid $existingPid) {
        Write-Output ('WATCHDOG_ALREADY_RUNNING pid=' + $existingPid)
        exit 0
    }
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
}
Clear-StaleLock $lockFile | Out-Null

if (-not $FallbackCommand -and $UseFallbackScript) {
    $fallbackScript = Join-Path $PSScriptRoot 'fleet-fallback.ps1'
    if (-not (Test-Path -LiteralPath $fallbackScript)) {
        Write-Error ("start-fleet-progress-watchdog: fallback script not found: " + $fallbackScript)
        exit 1
    }
    $FallbackCommand = '& "' + $fallbackScript + '" -TaskId {task} -Progress "{progress}" -Meta "{meta}" -Dir "{dir}" -Attempt {attempt} -Persona "{persona}"'
}

if ($FallbackCommand) {
    [System.IO.File]::WriteAllText($fallbackFile, $FallbackCommand.Trim() + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
}
if (-not (Test-Path -LiteralPath $fallbackFile)) {
    [System.IO.File]::WriteAllText($fallbackFile, '', (New-Object System.Text.UTF8Encoding($false)))
}

# Operator directive: a fallback script implies auto-resume on LIMIT (free-tier
# quota stop). Opt out explicitly with -NoAutoResume.
$effectiveAutoResume = [bool]$AutoResume -or ([bool]$UseFallbackScript -and -not [bool]$NoAutoResume)

$arguments = @(
    '-NoProfile',
    '-ExecutionPolicy', 'Bypass',
    '-File', $watchdog,
    '-Dir', $Dir,
    '-IntervalSeconds', [string]$IntervalSeconds,
    '-StaleMinutes', [string]$StaleMinutes,
    '-FallbackTimeoutSeconds', [string]$FallbackTimeoutSeconds,
    '-MaxFallbacks', [string]$MaxFallbacks,
    '-LogFile', $LogFile,
    '-StallLog', $StallLog,
    '-AlertFile', $AlertFile,
    '-InboxFile', $InboxFile,
    '-HealthFile', $HealthFile,
    '-ModelSuspectThreshold', [string]$ModelSuspectThreshold,
    '-ModelSuspectWindowMinutes', [string]$ModelSuspectWindowMinutes,
    '-InboxLookbackMinutes', [string]$InboxLookbackMinutes,
    '-FallbackCommandFile', $fallbackFile,
    '-LockFile', $lockFile,
    '-QuotaFile', $QuotaFile,
    '-QuotaTtlMinutes', [string]$QuotaTtlMinutes,
    '-QuotaLookbackMinutes', [string]$QuotaLookbackMinutes,
    '-QuotaScanBytes', [string]$QuotaScanBytes
)
if ($effectiveQuotaWatch) { $arguments += '-QuotaWatch' }
if ($OpencodeLog) { $arguments += @('-OpencodeLog', $OpencodeLog) }
if ($MaxMinutes -gt 0) {
    $arguments += @('-MaxMinutes', [string]$MaxMinutes)
}
if ($Persona) { $arguments += @('-Persona', $Persona) }
if ($Boss) { $arguments += @('-Boss', $Boss) }
if ($PlanId) { $arguments += @('-PlanId', $PlanId) }
if ($Since) { $arguments += @('-Since', $Since) }
if ($ScanLeaseTtlSeconds -gt 0) { $arguments += @('-ScanLeaseTtlSeconds', [string]$ScanLeaseTtlSeconds) }
if ($All) { $arguments += '-All' }
if ($effectiveAutoResume) { $arguments += '-AutoResume' }
if ($Quiet) { $arguments += '-Quiet' }

if ($DryRun) {
    Write-Output 'DRY_RUN=1'
    Write-Output ('WATCHDOG=' + $watchdog)
    Write-Output ('FLEET_DIR=' + $Dir)
    Write-Output ('LOCK=' + $lockFile)
    Write-Output ('LOG=' + $LogFile)
    Write-Output ('STALLS=' + $StallLog)
    Write-Output ('BOSS_ALERTS=' + $AlertFile)
    Write-Output ('BOSS_INBOX=' + $InboxFile)
    Write-Output ('HEALTH=' + $HealthFile)
    Write-Output ('AUTO_RESUME=' + $effectiveAutoResume)
    Write-Output ('QUOTA_WATCH=' + $effectiveQuotaWatch)
    Write-Output ('QUOTA_FILE=' + $QuotaFile)
    if ($OpencodeLog) { Write-Output ('OPENCODE_LOG=' + $OpencodeLog) }
    if ($PlanId) { Write-Output ('PLAN_ID=' + $PlanId) }
    if ($Since) { Write-Output ('SINCE=' + $Since) }
    Write-Output ('SCAN_LEASE_TTL=' + $(if ($ScanLeaseTtlSeconds -gt 0) { $ScanLeaseTtlSeconds } else { 300 }))
    Write-Output ('ALL=' + [bool]$All)
    Write-Output ('RESTART=' + [bool]$Restart)
    Write-Output ('ARGS=' + (($arguments | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '))
    exit 0
}

try {
    $psHost = Get-PSHostPath
    $startArgs = @{ FilePath = $psHost; ArgumentList = $arguments; PassThru = $true }
    if ($PSVersionTable.PSEdition -ne 'Core' -or $IsWindows) {
        $startArgs['WindowStyle'] = 'Hidden'
    } else {
        # Detach stdio on Unix: a daemon inheriting the caller's pipe makes
        # `& pwsh -File ... -Restart` wait until the watchdog exits.
        $startArgs['RedirectStandardOutput'] = (Join-Path $Dir '.watchdog.stdout.log')
        $startArgs['RedirectStandardError'] = (Join-Path $Dir '.watchdog.stderr.log')
    }
    $process = Start-Process @startArgs
    $process.Id | Set-Content -LiteralPath $pidFile -Encoding ASCII
    Write-Output ('WATCHDOG_PID=' + $process.Id)
    Write-Output ('FLEET_DIR=' + $Dir)
    Write-Output ('LOG=' + $LogFile)
    Write-Output ('STALLS=' + $StallLog)
    Write-Output ('BOSS_ALERTS=' + $AlertFile)
    Write-Output ('BOSS_INBOX=' + $InboxFile)
    Write-Output ('HEALTH=' + $HealthFile)
    Write-Output ('LOCK=' + $lockFile)
    Write-Output ('AUTO_RESUME=' + $effectiveAutoResume)
    if ($PlanId) { Write-Output ('PLAN_ID=' + $PlanId) }
    if ($Since) { Write-Output ('SINCE=' + $Since) }
    Write-Output ('SCAN_LEASE_TTL=' + $(if ($ScanLeaseTtlSeconds -gt 0) { $ScanLeaseTtlSeconds } else { 300 }))
    Write-Output ('ALL=' + [bool]$All)
    exit 0
} catch {
    Write-Error ("start-fleet-progress-watchdog: start failed: " + $_.Exception.Message)
    exit 1
}
