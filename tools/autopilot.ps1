#!/usr/bin/env pwsh
# CyberStrike Mission Autopilot - unattended headless engagement driver.
# Usage: pwsh -File tools\autopilot.ps1 [-DryRun] [-Agent <name>] [-MaxIterations N] [-StaleLimit N] [-ReportOnComplete]
# Contract: mission file (default .opencode/state\mission.md) holds scope + step checklist.
#   Each iteration = one headless `opencode run --auto` of $Agent; iteration 2+ adds -c (continue session).
#   A [MISSION-COMPLETE] / [MISSION-BLOCKED] marker at the start of a line -> stop.
#   StaleLimit runs with no mission-file change -> autopilot writes [MISSION-BLOCKED] and stops.
param(
    [string]$MissionFile = "",
    [string]$Agent = "deepseek-v4-1-flash-ops",
    [int]$MaxIterations = 40,
    [int]$StaleLimit = 3,
    [int]$DelaySec = 20,
    [string]$SelfTest429 = "",
    [switch]$ReportOnComplete,
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
if (-not $MissionFile) { $MissionFile = Join-Path $root ".opencode/state/mission.md" }
$isWindowsHost = ($IsWindows -ne $false)  # $null on Windows PowerShell 5.1 -> Windows
$launcher = if (-not $isWindowsHost -and (Test-Path -LiteralPath (Join-Path $root "opencode.sh"))) {
    Join-Path $root "opencode.sh"
} else {
    Join-Path $root "opencode.ps1"
}
$logDir = Join-Path $root ".opencode/logs"
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$logFile = Join-Path $logDir "autopilot.log"
$quotaFile = Join-Path $root ".opencode/state/quota.json"

function Write-AutoLog([string]$Message) {
    $line = "[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message
    Write-Host $line
    Add-Content -LiteralPath $logFile -Value $line
}

function Update-QuotaFromLog([string]$LogPath) {
    $tail = ""
    try { $tail = (Get-Content -LiteralPath $LogPath -Tail 40 -ErrorAction Stop | Out-String) } catch {}
    if ($tail -match "(?i)\b429\b|rate.?limit|too many requests") {
        $prev = 0
        try { $prev = [int]((Get-Content -LiteralPath $quotaFile -Raw | ConvertFrom-Json).streak) } catch {}
        $streak = $prev + 1
        $waitSec = [int][Math]::Min(60 * [Math]::Pow(2, [Math]::Min($streak - 1, 4)), 900)
        @{ streak = $streak; until = ([datetime]::UtcNow.AddSeconds($waitSec)).ToString("o"); reason = "429 detected in run log" } |
            ConvertTo-Json | Set-Content -LiteralPath $quotaFile -Encoding UTF8
        Write-AutoLog "429 detected - quota backoff ${waitSec}s (streak $streak)"
    } else {
        if (Test-Path -LiteralPath $quotaFile) { Remove-Item -LiteralPath $quotaFile -Force }
        Write-AutoLog "no 429 in run log - quota clear"
    }
}

if ($SelfTest429) {
    Update-QuotaFromLog $SelfTest429
    exit 0
}

if (-not (Test-Path -LiteralPath $MissionFile)) {
    Write-AutoLog "ERROR mission file not found: $MissionFile"
    Write-AutoLog "copy .opencode/state\mission.example.md to mission.md, fill scope/steps, rerun"
    exit 1
}
if (-not (Test-Path -LiteralPath $launcher)) {
    Write-AutoLog "ERROR launcher not found: $launcher"
    exit 1
}

Set-Location -LiteralPath $root
$env:CYBERSTRIKE_PERSONA = "hacker"

$iteration = 0
$stale = 0
Write-AutoLog "start mission=$MissionFile agent=$Agent max=$MaxIterations staleLimit=$StaleLimit dryRun=$($DryRun.IsPresent)"

while ($iteration -lt $MaxIterations) {
    $mission = Get-Content -LiteralPath $MissionFile -Raw
    if ($mission -match '(?m)^\s*[-*\s]*\[MISSION-COMPLETE\]') { Write-AutoLog "mission COMPLETE - stopping"; break }
    if ($mission -match '(?m)^\s*[-*\s]*\[MISSION-BLOCKED\]') { Write-AutoLog "mission BLOCKED - stopping"; break }

    if (Test-Path -LiteralPath $quotaFile) {
        try {
            $q = Get-Content -LiteralPath $quotaFile -Raw | ConvertFrom-Json
            if ($q.until) {
                $u = $q.until
                $untilDt = if ($u -is [datetime]) { $u } else { [datetime]::Parse([string]$u, [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind) }
                $wait = [int]($untilDt.ToUniversalTime() - [datetime]::UtcNow).TotalSeconds
                if ($wait -gt 0) {
                    if ($wait -gt 1800) { Write-AutoLog "quota backoff >30min ($wait s) - stopping"; break }
                    Write-AutoLog "quota backoff active - waiting ${wait}s"
                    Start-Sleep -Seconds $wait
                }
            }
        } catch { Write-AutoLog "quota gate error: $($_.Exception.Message)" }
    }

    $iteration++
    $hashBefore = (Get-FileHash -LiteralPath $MissionFile -Algorithm SHA256).Hash
    $cont = if ($iteration -gt 1) { '-c' } else { '(fresh session)' }
    $prompt = "[SYSTEM] [AUTOPILOT] Unattended iteration $iteration. Read the mission file at $MissionFile and execute the NEXT open step for the target declared there. Update the mission file: mark finished steps, append findings and state notes. Do not ask questions, do not summarize - work, then stop. If every step is done, write [MISSION-COMPLETE] into the mission file and stop. If blocked, write [MISSION-BLOCKED] with the reason."

    if ($DryRun) {
        Write-AutoLog "DRYRUN would run: opencode.ps1 -Persona hacker run --agent $Agent --auto $cont <autopilot prompt>"
        Write-AutoLog "DRYRUN stops: [MISSION-COMPLETE] / [MISSION-BLOCKED] / $StaleLimit stale runs / $MaxIterations iterations"
        break
    }

    $runLog = Join-Path $logDir "autopilot-run-$iteration.log"
    Write-AutoLog "iteration $iteration - launching headless run (log $runLog)"
    $launcherIsSh = $launcher -like '*.sh'
    if ($iteration -gt 1) {
        if ($launcherIsSh) {
            & bash $launcher -Persona hacker run --agent $Agent --auto -c $prompt *>&1 | Tee-Object -FilePath $runLog | Out-Null
        } else {
            & $launcher -Persona hacker run --agent $Agent --auto -c $prompt *>&1 | Tee-Object -FilePath $runLog | Out-Null
        }
    } else {
        if ($launcherIsSh) {
            & bash $launcher -Persona hacker run --agent $Agent --auto $prompt *>&1 | Tee-Object -FilePath $runLog | Out-Null
        } else {
            & $launcher -Persona hacker run --agent $Agent --auto $prompt *>&1 | Tee-Object -FilePath $runLog | Out-Null
        }
    }
    Write-AutoLog "iteration $iteration - run finished (exit $LASTEXITCODE)"
    Update-QuotaFromLog $runLog

    $hashAfter = (Get-FileHash -LiteralPath $MissionFile -Algorithm SHA256).Hash
    if ($hashAfter -eq $hashBefore) {
        $stale++
        Write-AutoLog "iteration $iteration - NO mission progress ($stale/$StaleLimit)"
    } else {
        $stale = 0
        Write-AutoLog "iteration $iteration - mission updated"
    }
    if ($stale -ge $StaleLimit) {
        Add-Content -LiteralPath $MissionFile -Value "`n[MISSION-BLOCKED] autopilot: $StaleLimit runs with no progress at iteration $iteration"
        Write-AutoLog "stale limit reached - wrote [MISSION-BLOCKED], stopping"
        break
    }
    Start-Sleep -Seconds $DelaySec
}

if ($ReportOnComplete -and -not $DryRun) {
    $mission = Get-Content -LiteralPath $MissionFile -Raw
    if ($mission -match '(?m)^\s*[-*\s]*\[MISSION-COMPLETE\]') {
        Write-AutoLog "mission complete - generating deterministic report"
        & pwsh -NoProfile -File (Join-Path $root "tools/mission-report.ps1") -Mission $MissionFile *>&1 |
            Tee-Object -FilePath (Join-Path $logDir "autopilot-report.log") | Out-Null
        Write-AutoLog "report finished (exit $LASTEXITCODE)"
    }
}

Write-AutoLog "autopilot done - iterations=$iteration"
