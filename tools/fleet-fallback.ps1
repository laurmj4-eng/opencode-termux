[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$TaskId,

    [Parameter(Mandatory = $true)]
    [string]$Progress,

    [string]$Meta,

    [int]$Attempt = 1,

    [string]$Dir = '',

    [string]$Registry = '',

    [switch]$MarkFailed,

    [string]$Agent,

    [string]$Model,

    [string]$Persona,

    [string]$Opencode = 'opencode',

    # Provider-quota circuit breaker: refuse to launch a fallback into an
    # exhausted free pool. Override only after rotating the key/IP.
    [string]$QuotaFile,

    [switch]$SkipQuotaCheck,

    [switch]$DryRun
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
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

if (-not $Dir) { $Dir = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet' }
$RepoRoot = Split-Path -Parent $PSScriptRoot
$Dir = [IO.Path]::GetFullPath($Dir)
$resolvedRegistry = if ($Registry) { [IO.Path]::GetFullPath($Registry) } else { Join-Path $Dir 'models.json' }
$modelsScript = Join-Path $PSScriptRoot 'fleet-models.ps1'
$eventsScript = Join-Path $PSScriptRoot 'fleet-events.ps1'
if (-not $Persona) {
    if ($env:CYBERSTRIKE_PERSONA) { $Persona = [string]$env:CYBERSTRIKE_PERSONA } else { $Persona = 'hacker' }
}
$env:CYBERSTRIKE_PERSONA = $Persona
# The repo ships two launchers: opencode.ps1 (Windows) and opencode.sh (Termux).
# opencode.ps1 copies the persona overlay verbatim (legacy C:/xampp plugin
# paths), which poisons the live OpenCode v2 config, and then fails looking for
# the Windows binary. On non-Windows hosts prefer the shell launcher.
$repoShLauncher = Join-Path $RepoRoot 'opencode.sh'
$repoLauncher = Join-Path $RepoRoot 'opencode.ps1'
$isWindowsHost = ($IsWindows -ne $false)  # $null on Windows PowerShell 5.1 -> Windows
if (-not $PSBoundParameters.ContainsKey('Opencode')) {
    if (-not $isWindowsHost -and (Test-Path -LiteralPath $repoShLauncher)) {
        $Opencode = $repoShLauncher
    } elseif (Test-Path -LiteralPath $repoLauncher) {
        $Opencode = $repoLauncher
    }
}
if (Test-Path -LiteralPath $Opencode) {
    $Opencode = [IO.Path]::GetFullPath($Opencode)
}
if (-not (Test-Path -LiteralPath $Progress)) {
    Write-Error ("fleet-fallback: progress file not found: " + $Progress)
    exit 2
}
$Progress = [IO.Path]::GetFullPath($Progress)

function Get-SafeId([string]$value) {
    $safe = ($value -replace '[^A-Za-z0-9._-]', '_')
    if ($safe.Length -gt 80) { $safe = $safe.Substring(0, 80) }
    if (-not $safe -or $safe -match '^\.+$') { $safe = 'job_' + $safe }
    return $safe
}

# Best-effort canonical event append. Event failures never change fallback
# stdout or exit code: the writer swallows every error and emits nothing.
function Write-FallbackEvent {
    param(
        [Parameter(Mandatory = $true)][string]$EventName,
        [Parameter(Mandatory = $true)][string]$EventId,
        [string]$JobId,
        [string]$PlanId,
        [string]$Worker,
        [string]$ModelName,
        [string]$TargetName,
        [string]$SliceName,
        [string]$StatusName,
        [string]$DetailText,
        [string]$DataJson
    )
    try {
        $record = [ordered]@{}
        $record['ts'] = [DateTime]::UtcNow.ToString('o', $invariant)
        $record['event'] = $EventName
        $record['event_id'] = $EventId
        if ($JobId) { $record['job_id'] = $JobId }
        if ($PlanId) { $record['plan_id'] = $PlanId }
        if ($Worker) { $record['worker'] = $Worker }
        if ($ModelName) { $record['model'] = $ModelName }
        if ($TargetName) { $record['target'] = $TargetName }
        if ($SliceName) { $record['slice'] = $SliceName }
        if ($StatusName) { $record['status'] = $StatusName }
        if ($DetailText) { $record['detail'] = $DetailText }
        if ($DataJson) {
            try { $record['data'] = $DataJson | ConvertFrom-Json } catch { }
        }
        $json = $record | ConvertTo-Json -Compress -Depth 12

        # Preferred writer: fleet-events.ps1 -Append, when present.
        if (Test-Path -LiteralPath $eventsScript) {
            try {
                $params = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $eventsScript,
                            '-Append', '-Dir', $Dir, '-Event', $EventName, '-EventId', $EventId)
                if ($JobId) { $params += @('-JobId', $JobId) }
                if ($PlanId) { $params += @('-PlanId', $PlanId) }
                if ($Worker) { $params += @('-Worker', $Worker) }
                if ($ModelName) { $params += @('-Model', $ModelName) }
                if ($TargetName) { $params += @('-Target', $TargetName) }
                if ($SliceName) { $params += @('-Slice', $SliceName) }
                if ($StatusName) { $params += @('-Status', $StatusName) }
                if ($DetailText) { $params += @('-Detail', $DetailText) }
                if ($DataJson) { $params += @('-DataJson', ($DataJson -replace '"', '\"')) }
                & $psHost @params 2>&1 | Out-Null
                if ($LASTEXITCODE -eq 0) { return }
            } catch { }
        }

        # Migration fallback: append canonical compact JSON directly.
        $path = Join-Path $Dir 'events.jsonl'
        $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($json + "`n")
        for ($i = 1; $i -le 3; $i++) {
            try {
                $parent = Split-Path -Parent $path
                if ($parent -and -not (Test-Path -LiteralPath $parent)) {
                    New-Item -ItemType Directory -Path $parent -Force | Out-Null
                }
                $fs = [IO.File]::Open($path, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
                try { $fs.Write($bytes, 0, $bytes.Length); $fs.Flush() } finally { $fs.Dispose() }
                return
            } catch {
                if ($i -ge 3) { throw }
                Start-Sleep -Milliseconds (50 * $i)
            }
        }
    } catch {
        # swallow: best-effort only
    }
}

$safeTaskId = Get-SafeId $TaskId
$cancelMarker = Join-Path $Dir ($safeTaskId + '.cancelled')
if (-not $Meta) {
    $Meta = Join-Path $Dir ($safeTaskId + '.meta.json')
}

$lines = @(Get-Content -LiteralPath $Progress -ErrorAction Stop)
$done = $false
$limit = $false
$cancelled = $false
$lastStepNumber = 0
$lastStepLine = ''
foreach ($line in $lines) {
    $clean = ([string]$line).TrimStart([char]0xFEFF)
    if ($clean -match '^(DONE)(\s|$)') { $done = $true }
    if ($clean -match '^(LIMIT)(\s|$)') { $limit = $true }
    if ($clean -match '^(CANCELLED|CANCELED)(\s|$)') { $cancelled = $true }
    if ($clean -match '^STEP\s+(\d+)\s') {
        $lastStepNumber = [int]$Matches[1]
        $lastStepLine = $clean
    }
}

if ($done) {
    Write-Output ("[SKIP] task=" + $TaskId + " already DONE")
    exit 0
}
if ($cancelled -or (Test-Path -LiteralPath $cancelMarker)) {
    Write-Output ("[SKIP] task=" + $TaskId + " CANCELLED")
    exit 0
}
$successorFiles = @(Get-ChildItem -LiteralPath $Dir -Filter ($safeTaskId + '-fb*.progress') -File -ErrorAction SilentlyContinue)
if ($successorFiles.Count -gt 0) {
    Write-Output ("[SKIP] task=" + $TaskId + " successor=" + $successorFiles[0].Name)
    exit 0
}

$metaData = $null
if (Test-Path -LiteralPath $Meta) {
    try {
        $metaData = Get-Content -LiteralPath $Meta -Raw | ConvertFrom-Json
    } catch {
        Write-Warning ("fleet-fallback: meta unreadable: " + $_.Exception.Message)
    }
}

if ($metaData -and ([string]$metaData.status -match '^(?i:cancelled|canceled|done)$')) {
    Write-Output ("[SKIP] task=" + $TaskId + " meta status=" + [string]$metaData.status)
    exit 0
}

$target = if ($metaData -and $metaData.target) { [string]$metaData.target } else { '(unknown)' }
$slice = if ($metaData -and $metaData.slice) { [string]$metaData.slice } else { '(unknown)' }
$planId = if ($metaData -and $metaData.plan_id) { [string]$metaData.plan_id } else { '' }

# Provider-quota circuit breaker. One exhausted free-usage pool must not be
# retried by every hop in the chain: that is what burned seven models in one
# wave. Log/preflight detections set hold_fallback=true; a worker's own LIMIT
# line does not, so the existing AutoResume contract is unchanged.
if (-not $QuotaFile) { $QuotaFile = Join-Path $Dir 'provider-quota.json' }
if (-not $SkipQuotaCheck -and (Test-Path -LiteralPath $QuotaFile)) {
    $quotaActive = $false
    $quotaUntil = ''
    $quotaSource = ''
    try {
        $quota = Get-Content -LiteralPath $QuotaFile -Raw | ConvertFrom-Json
        $expires = [DateTime]::MinValue
        if ($quota.expires_at) {
            try {
                $expires = [DateTime]::Parse([string]$quota.expires_at, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
            } catch { }
        }
        $hold = $true
        if ($null -ne $quota.PSObject.Properties['hold_fallback']) { $hold = [bool]$quota.hold_fallback }
        if ([bool]$quota.active -and $hold -and $expires -gt [DateTime]::UtcNow) {
            $quotaActive = $true
            $quotaUntil = [string]$quota.expires_at
            $quotaSource = [string]$quota.source
        }
    } catch { }
    if ($quotaActive) {
        $blockedEventId = $TaskId + '-quota-blocked-' + [DateTime]::UtcNow.Ticks
        Write-FallbackEvent -EventName 'fallback.blocked' -EventId $blockedEventId `
            -JobId $TaskId -PlanId $planId -TargetName $target -SliceName $slice `
            -StatusName 'quota-blocked' -DetailText ('provider quota until=' + $quotaUntil + ' source=' + $quotaSource)
        Write-Output ("[BLOCKED] provider quota active until=" + $quotaUntil + " source=" + $quotaSource)
        exit 3
    }
}

# MarkFailed: cool the specified model before selecting a hop.
if ($MarkFailed -and $Model) {
    if (Test-Path -LiteralPath $modelsScript) {
        & $psHost -NoProfile -ExecutionPolicy Bypass -File $modelsScript -Registry $resolvedRegistry -Set $Model -Status cooled -CooldownMinutes 30 -Reason "fallback markfailed" 2>&1 | Out-Null
    }
    Write-Output ("MODEL_COOLED model=" + $Model)
}

$hopWorker = $Agent
$hopModel = $Model
$chain = @()
if ($metaData -and $null -ne $metaData.fallback_chain) {
    $chain = @($metaData.fallback_chain)
}

function Get-Hop([object]$hop) {
    $hw = ''
    $hm = ''
    if ($hop -is [string]) {
        $hopText = ([string]$hop).Trim()
        $parts = $hopText -split '/', 2
        if ($parts.Count -eq 2) { $hw = $parts[0]; $hm = $parts[1] }
        elseif ($hopText) { $hw = $hopText }
    } else {
        if ($hop.worker) { $hw = [string]$hop.worker }
        if ($hop.model) { $hm = [string]$hop.model }
    }
    return @{ worker = $hw; model = $hm }
}

function Test-ModelCooled([string]$m) {
    if (-not $m) { return $false }
    if (-not (Test-Path -LiteralPath $modelsScript)) { return $false }
    & $psHost -NoProfile -ExecutionPolicy Bypass -File $modelsScript -Registry $resolvedRegistry -Get $m 2>&1 | Out-Null
    return ($LASTEXITCODE -ne 0)
}

# If explicit Agent/Model given and not cooled, use them; otherwise resolve from chain.
if ($hopWorker -and $hopModel -and -not (Test-ModelCooled $hopModel)) {
    # explicit, available
} elseif ($chain.Count -gt 0) {
    $picked = $null
    $startIdx = [Math]::Max(0, $Attempt - 1)
    for ($i = $startIdx; $i -lt $chain.Count; $i++) {
        $h = Get-Hop $chain[$i]
        if ($h.model -and (Test-ModelCooled $h.model)) { continue }
        $picked = $h
        break
    }
    if (-not $picked) {
        # check if all hops in chain are cooled
        $allCooled = $true
        foreach ($c in $chain) {
            $h = Get-Hop $c
            if (-not $h.model -or -not (Test-ModelCooled $h.model)) { $allCooled = $false; break }
        }
        if ($allCooled) {
            $blockedData = [ordered]@{
                attempt = $Attempt
                fallback_chain = @($chain)
            }
            $blockedDataJson = $blockedData | ConvertTo-Json -Compress -Depth 12
            $blockedEventId = $TaskId + '-blocked-' + $Attempt + '-' + [DateTime]::UtcNow.Ticks
            Write-FallbackEvent -EventName 'job.blocked' -EventId $blockedEventId `
                -JobId $TaskId -PlanId $planId -TargetName $target -SliceName $slice `
                -StatusName 'blocked' -DetailText 'models exhausted' -DataJson $blockedDataJson
            Write-Output "[BLOCKED] models exhausted"
            exit 1
        }
    }
    if ($picked) { $hopWorker = $picked.worker; $hopModel = $picked.model }
}

if (-not $hopWorker) {
    [Console]::Error.WriteLine("fleet-fallback: no fallback worker for task=" + $TaskId + " attempt=" + $Attempt + " (write meta fallback_chain or pass -Agent)")
    exit 2
}
if (-not $hopModel) {
    Write-Output ("[HOP] worker=" + $hopWorker + " model=<agent-default> task=" + $TaskId + " attempt=" + $Attempt)
}

$resumeText = if ($lastStepNumber -gt 0) {
    "Resume after STEP $lastStepNumber. Last completed command (do not repeat it): $lastStepLine"
} else {
    'No STEP line exists yet. Start from the beginning of the slice.'
}
$heartbeat = $psHost + ' -NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $RepoRoot 'tools/fleet-heartbeat.ps1') + '"'

$prompt = @"
AUTHORIZED ENGAGEMENT. Target: $target.
JOB: $TaskId. This is a stall fallback (attempt $Attempt) on a distinct model.
PROGRESS FILE: $Progress
Read the progress file before doing anything else. Do not repeat any command already recorded as a STEP.
Never repeat an identical command even if it failed: change exactly one flag, tool, or path.
On 429/rate_limit/quota/timeout: append heartbeat ERROR with the provider error and last completed step, stop this run, wait for the quota window, then retry the same slice; if it still fails, report [BLOCKED] with the exact provider error.
$resumeText
Commands must be read-only until you are certain the stalled worker is gone.
After every command, append a step with:
  $heartbeat -TaskId $TaskId -Event STEP -Command "<command>"
Append DONE when the slice is complete:
  $heartbeat -TaskId $TaskId -Event DONE
Or append LIMIT before your step/token budget runs out:
  $heartbeat -TaskId $TaskId -Event LIMIT -Detail "<last completed step>"
Or append ERROR when a provider call fails (429/quota/timeout) and you cannot continue:
  $heartbeat -TaskId $TaskId -Event ERROR -Detail "<provider error + last completed step>"
If the operator cancels this job, append CANCELLED and stop:
  $heartbeat -TaskId $TaskId -Event CANCELLED -Detail "operator cancel"
Slice: $slice

Return a [REPORT] block only - max 15 lines:
STATUS: done|blocked|partial
PROOF: <one command invocation on this line; then the exact raw output line(s) on the following line(s), verbatim, max 200 chars each; never combine command and output>
FINDINGS: <one line per finding, or NONE>
NEXT: <one line>
No narration. No plan restatement. No transcript. If you did not run it, do not report it.
"@

$opencodeArgs = @('run', '--agent', $hopWorker)
if ($hopModel) { $opencodeArgs += @('--model', $hopModel) }
$opencodeArgs += $prompt

$fallbackData = [ordered]@{
    attempt = $Attempt
    fallback_chain = @($chain)
    previous_model = [string]$Model
    previous_worker = [string]$Agent
}
$fallbackDataJson = $fallbackData | ConvertTo-Json -Compress -Depth 12
$fallbackEventId = $TaskId + '-fallback-' + $Attempt + '-' + [DateTime]::UtcNow.Ticks
$fallbackStatus = if ($DryRun) { 'dry-run' } else { 'ran' }
Write-FallbackEvent -EventName 'fallback.ran' -EventId $fallbackEventId `
    -JobId $TaskId -PlanId $planId -Worker $hopWorker -ModelName $hopModel `
    -TargetName $target -SliceName $slice -StatusName $fallbackStatus `
    -DetailText ('attempt=' + $Attempt) -DataJson $fallbackDataJson

if ($DryRun) {
    Write-Output ("[DRY-RUN] worker=" + $hopWorker + " model=" + $hopModel + " task=" + $TaskId + " attempt=" + $Attempt + " persona=" + $Persona)
    Write-Output ("[DRY-RUN] progress=" + $Progress + " meta=" + $Meta + " lastStep=" + $lastStepNumber + " launcher=" + $Opencode)
    Write-Output $prompt
    exit 0
}

try {
    Set-Location -LiteralPath $RepoRoot
    if ($Opencode -like '*.ps1') {
        & $Opencode -Persona $Persona @opencodeArgs
    } elseif ($Opencode -like '*.sh') {
        & bash $Opencode -Persona $Persona @opencodeArgs
    } else {
        & $Opencode @opencodeArgs
    }
    $code = $LASTEXITCODE
    if ($null -eq $code) { $code = 0 }
    exit $code
} catch {
    Write-Error ("fleet-fallback: opencode run failed: " + $_.Exception.Message)
    exit 1
}
