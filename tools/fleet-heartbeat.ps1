[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$TaskId,

    [Parameter(Mandatory = $true)]
    [ValidateSet('START', 'STEP', 'DONE', 'LIMIT', 'ERROR', 'CANCELLED')]
    [string]$Event,

    [string]$Command,

    [int]$Step = 0,

    [string]$Detail,

    [string]$Model,

    [string]$Objective,

    [string]$Dir = '',

    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

if (-not $Dir) { $Dir = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet' }
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

$Dir = [IO.Path]::GetFullPath($Dir)
if (-not (Test-Path -LiteralPath $Dir)) {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
}

function Get-SafeId([string]$value) {
    $safe = ($value -replace '[^A-Za-z0-9._-]', '_')
    if ($safe.Length -gt 80) { $safe = $safe.Substring(0, 80) }
    if (-not $safe -or $safe -match '^\.+$') { $safe = 'job_' + $safe }
    return $safe
}

function ConvertTo-OneLine([string]$value, [int]$max = 300) {
    if ($null -eq $value) { return '' }
    $v = ($value -replace '\s+', ' ').Trim()
    if ($v.Length -gt $max) { $v = $v.Substring(0, $max) + '...' }
    return $v
}

function Write-ProgressLine([string]$path, [string]$line) {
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

function Renew-JobLease([string]$metaPath) {
    if (-not (Test-Path -LiteralPath $metaPath)) { return }
    try {
        $meta = Get-Content -LiteralPath $metaPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if (-not $meta -or -not $meta.lease) { return }
        $owner = [string]$meta.lease.owner
        $epoch = [int]$meta.lease.epoch
        if (-not $owner -or $epoch -le 0) { return }
        $leaseScript = Join-Path $PSScriptRoot 'fleet-lease.ps1'
        if (-not (Test-Path -LiteralPath $leaseScript)) { return }
        $leaseArgs = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $leaseScript,
            '-Dir', $Dir, '-JobId', $TaskId, '-Owner', $owner,
            '-Epoch', [string]$epoch, '-TtlSeconds', '900', '-Renew', '-Json'
        )
        & powershell @leaseArgs 2>&1 | Out-Null
    } catch {
        # Best-effort lease renewal: heartbeat durability must not depend on it.
    }
}

$TaskId = ([string]$TaskId).Trim()
if (-not $TaskId) { throw 'fleet-heartbeat: TaskId is empty' }
if ($TaskId.Length -gt 80) { throw ("fleet-heartbeat: TaskId is too long (max 80): " + $TaskId) }
if ($TaskId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
    throw ("fleet-heartbeat: invalid TaskId '" + $TaskId + "': use letters, digits, dot, underscore, or hyphen; start alphanumeric")
}
if ($TaskId -match '\.$') {
    throw ("fleet-heartbeat: invalid TaskId '" + $TaskId + "': trailing dot is not allowed (it creates a separate progress key)")
}

$safeId = Get-SafeId $TaskId
$progressPath = Join-Path $Dir ($safeId + '.progress')
$timestamp = [DateTime]::UtcNow.ToString('o', $invariant)

$stepNumber = $Step
if ($Event -eq 'STEP' -and $stepNumber -le 0) {
    $existing = @(Get-Content -LiteralPath $progressPath -ErrorAction SilentlyContinue | Where-Object { $_ -match '^STEP\s+\d+\s' })
    $stepNumber = $existing.Count + 1
}
if ($Event -eq 'STEP' -and $stepNumber -le 0) { $stepNumber = 1 }

switch ($Event) {
    'START' {
        $parts = @('START', $timestamp, (ConvertTo-OneLine $TaskId 80))
        if ($Model) { $parts += ('model=' + (ConvertTo-OneLine $Model 80)) }
        if ($Objective) {
            $objectiveText = (ConvertTo-OneLine $Objective 200) -replace '"', "'"
            $parts += ('objective="' + $objectiveText + '"')
        }
        $line = $parts -join ' '
    }
    'STEP' {
        $line = 'STEP ' + $stepNumber + ' ' + $timestamp + ' ' + (ConvertTo-OneLine $Command 300)
    }
    'DONE' {
        $line = 'DONE ' + $timestamp
    }
    'LIMIT' {
        $line = 'LIMIT ' + $timestamp + ' ' + (ConvertTo-OneLine $Detail 300)
    }
    'ERROR' {
        $line = ('ERROR ' + $timestamp + ' ' + (ConvertTo-OneLine $Detail 300)).TrimEnd()
    }
    'CANCELLED' {
        $line = ('CANCELLED ' + $timestamp + ' ' + (ConvertTo-OneLine $Detail 300)).TrimEnd()
    }
}

try {
    Write-ProgressLine -path $progressPath -line $line
    Renew-JobLease -metaPath (Join-Path $Dir ($safeId + '.meta.json'))
    # Best-effort canonical event append. Never affects stdout or exit code.
    try {
        $eventsScript = Join-Path $PSScriptRoot 'fleet-events.ps1'
        if (Test-Path -LiteralPath $eventsScript) {
            $metaPath = Join-Path $Dir ($safeId + '.meta.json')
            $planId = ''
            $taskId = ''
            $worker = ''
            $modelVal = $Model
            $target = ''
            $slice = ''
            if (Test-Path -LiteralPath $metaPath) {
                try {
                    $metaObj = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
                    if ($metaObj) {
                        if ($metaObj.plan_id) { $planId = [string]$metaObj.plan_id }
                        if ($metaObj.task_id) { $taskId = [string]$metaObj.task_id }
                        if ($metaObj.worker) { $worker = [string]$metaObj.worker }
                        if ($metaObj.model) { $modelVal = [string]$metaObj.model }
                        if ($metaObj.target) { $target = [string]$metaObj.target }
                        if ($metaObj.slice) { $slice = [string]$metaObj.slice }
                    }
                } catch { }
            }
            $suffixMap = @{ 'START' = 'started'; 'STEP' = 'step'; 'DONE' = 'done'; 'LIMIT' = 'limit'; 'ERROR' = 'error'; 'CANCELLED' = 'cancelled' }
            $suffix = $suffixMap[$Event]
            $eventName = 'job.' + $suffix
            $stepVal = $stepNumber
            if ($Event -ne 'STEP') { $stepVal = $Step }
            $eventId = $TaskId + '-' + $suffix + '-' + $stepVal + '-' + [DateTime]::UtcNow.Ticks
            $statusVal = $suffix
            $detailVal = if ($Detail) { $Detail } else { $Command }
            $dataObj = [ordered]@{ command = $Command; progress_file = $progressPath }
            $dataJson = ($dataObj | ConvertTo-Json -Compress -Depth 6)
            function Sq([string]$s) { return "'" + ($s -replace "'", "''") + "'" }
            $parts = @("& $(Sq $eventsScript)")
            $parts += '-Append'
            $parts += ('-Dir ' + (Sq $Dir))
            $parts += ('-Event ' + (Sq $eventName))
            $parts += ('-EventId ' + (Sq $eventId))
            $parts += ('-JobId ' + (Sq $TaskId))
            $parts += ('-Status ' + (Sq $statusVal))
            if ($planId) { $parts += ('-PlanId ' + (Sq $planId)) }
            if ($taskId) { $parts += ('-TaskId ' + (Sq $taskId)) }
            if ($worker) { $parts += ('-Worker ' + (Sq $worker)) }
            if ($modelVal) { $parts += ('-Model ' + (Sq $modelVal)) }
            if ($target) { $parts += ('-Target ' + (Sq $target)) }
            if ($slice) { $parts += ('-Slice ' + (Sq $slice)) }
            if ($stepVal -ge 0) { $parts += ('-Step ' + $stepVal) }
            if ($null -ne $detailVal) { $parts += ('-Detail ' + (Sq $detailVal)) }
            $parts += ('-DataJson ' + (Sq $dataJson))
            $sb = $parts -join ' '
            $bytes = [System.Text.Encoding]::Unicode.GetBytes($sb)
            $enc = [Convert]::ToBase64String($bytes)
            & powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand $enc 2>&1 | Out-Null
        }
    } catch {
        # best-effort: ignore
    }
    if (-not $Quiet) { Write-Output $line }
    exit 0
} catch {
    Write-Error ("fleet-heartbeat: append failed path=" + $progressPath + " error=" + $_.Exception.Message)
    exit 1
}
