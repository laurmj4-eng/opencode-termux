[CmdletBinding()]
param(
    [string]$Dir = '',

    [switch]$Append,
    [string]$AppendJson,
    [string]$AppendFile,

    [string]$Event,
    [string]$EventId,
    [string]$JobId,
    [string]$PlanId,
    [string]$TaskId,
    [string]$Worker,
    [string]$Model,
    [string]$Target,
    [string]$Slice,
    [int]$Step = -1,
    [string]$Status,
    [string]$Detail,
    [string]$DataJson,

    [switch]$Validate,
    [int]$Tail = 0,
    [string]$Since,
    [string]$EventFilter,
    [string]$JobIdFilter,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

if (-not $Dir) {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $Dir = Join-Path $repoRoot 'piso-evidence/fleet'
}
$Dir = [IO.Path]::GetFullPath($Dir)
$logPath = Join-Path $Dir 'events.jsonl'

$ALLOWED_EVENTS = @(
    'job.created', 'job.assigned', 'job.started', 'job.step', 'job.done',
    'job.limit', 'job.error', 'job.cancelled', 'job.blocked',
    'fallback.ran', 'model.cooled', 'model.cleared', 'model.status',
    'watchdog.scan', 'watchdog.alert', 'watchdog.fallback', 'boss.state',
    'telemetry.event'
)
$OPTIONAL_FIELDS = @('job_id', 'plan_id', 'task_id', 'worker', 'model', 'target', 'slice', 'step', 'status', 'detail', 'data')

function Emit([string]$message) {
    if (-not $Quiet) { Write-Output $message }
}

function Read-LogLines([string]$path) {
    $result = New-Object 'System.Collections.Generic.List[string]'
    if (-not [IO.File]::Exists($path)) { return $result.ToArray() }
    $fs = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $sr = New-Object IO.StreamReader($fs, (New-Object System.Text.UTF8Encoding($false)))
        try {
            while (($line = $sr.ReadLine()) -ne $null) { $result.Add($line) }
        } finally { $sr.Dispose() }
    } finally { $fs.Dispose() }
    return $result.ToArray()
}

function Write-EventLine([string]$path, [string]$line) {
    $encoding = New-Object System.Text.UTF8Encoding($false)
    $bytes = $encoding.GetBytes($line + "`n")
    $lastError = $null
    for ($attempt = 0; $attempt -lt 6; $attempt++) {
        try {
            $stream = [IO.File]::Open($path, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
            try {
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Flush()
            } finally { $stream.Dispose() }
            return
        } catch [System.IO.IOException] {
            $lastError = $_
            Start-Sleep -Milliseconds ([int](50 * [math]::Pow(2, $attempt)))
        }
    }
    throw $lastError
}

function Test-Duplicate([string]$path, [string]$eventId) {
    foreach ($line in (Read-LogLines $path)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try {
            $obj = $line | ConvertFrom-Json
            if (($null -ne $obj) -and ([string]$obj.event_id -eq $eventId)) { return $true }
        } catch { }
    }
    return $false
}

function Get-InvalidReason($obj) {
    if ($null -eq $obj) { return 'not-an-object' }
    $names = @($obj.PSObject.Properties.Name)
    foreach ($field in @('ts', 'event', 'event_id')) {
        if ($names -notcontains $field) { return "missing-$field" }
        if ($null -eq $obj.$field) { return "empty-$field" }
        if ([string]::IsNullOrWhiteSpace([string]$obj.$field)) { return "empty-$field" }
    }

    $parsedTs = [datetime]::MinValue
    if (-not [datetime]::TryParse([string]$obj.ts, [ref]$parsedTs)) { return 'ts-not-iso8601' }

    $eventName = [string]$obj.event
    if ($ALLOWED_EVENTS -notcontains $eventName) { return "event-not-allowed:$eventName" }

    $eventId = [string]$obj.event_id
    if ($eventId.Length -gt 120) { return 'event_id-too-long' }
    if ($eventId -notmatch '^[A-Za-z0-9._:-]+$') { return 'event_id-invalid-chars' }

    if ($names -contains 'detail') {
        $detail = [string]$obj.detail
        if ($detail -match '[\r\n]') { return 'detail-multiline' }
        if ($detail.Length -gt 300) { return 'detail-too-long' }
    }

    if ($names -contains 'step') {
        $stepVal = $obj.step
        if ($null -eq $stepVal) { return 'step-not-int' }
        if ($stepVal -isnot [int] -and $stepVal -isnot [long] -and $stepVal -isnot [double] -and $stepVal -isnot [decimal]) { return 'step-not-int' }
        if ([double]$stepVal -lt 0) { return 'step-negative' }
        if ([double]$stepVal -ne [math]::Floor([double]$stepVal)) { return 'step-not-int' }
    }

    if ($names -contains 'data') {
        if ($null -ne $obj.data -and $obj.data -isnot [System.Management.Automation.PSCustomObject] -and $obj.data -isnot [System.Collections.IDictionary]) {
            return 'data-not-object'
        }
    }

    return ''
}

function New-CanonicalObject($src) {
    $canonical = [ordered]@{}
    $canonical['ts'] = [string]$src.ts
    $canonical['event'] = [string]$src.event
    $canonical['event_id'] = [string]$src.event_id
    $names = @($src.PSObject.Properties.Name)
    foreach ($field in $OPTIONAL_FIELDS) {
        if ($names -notcontains $field) { continue }
        $value = $src.$field
        if ($null -eq $value) { continue }
        if ($value -is [string] -and [string]::IsNullOrEmpty($value)) { continue }
        $canonical[$field] = $value
    }
    return $canonical
}

function ConvertTo-CompactJson($obj) {
    return (ConvertTo-Json -InputObject $obj -Compress -Depth 12)
}

function Invoke-Append($src) {
    if ($src -is [System.Collections.IDictionary]) {
        $src = [pscustomobject]$src
    }
    $reason = Get-InvalidReason $src
    if ($reason) {
        Emit "EVENT_INVALID reason=$reason"
        exit 1
    }
    $canonical = New-CanonicalObject $src
    $line = ConvertTo-CompactJson $canonical
    $eventId = [string]$canonical['event_id']

    if (-not (Test-Path -LiteralPath $Dir)) {
        New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    }

    if (Test-Duplicate $logPath $eventId) {
        Emit "EVENT_DUPLICATE event_id=$eventId"
        exit 0
    }

    try {
        Write-EventLine $logPath $line
    } catch {
        Emit "EVENT_IO_ERROR reason=append-failed"
        exit 1
    }
    Emit "EVENT_APPENDED event_id=$eventId"
    exit 0
}

# ---- Mode: -Append (build canonical object from parameters) ----
if ($Append) {
    if ([string]::IsNullOrWhiteSpace($Event)) {
        Emit 'EVENT_INVALID reason=missing-event'
        exit 1
    }
    $src = [ordered]@{}
    $src['ts'] = [DateTime]::UtcNow.ToString('o', $invariant)
    $src['event'] = $Event
    if ([string]::IsNullOrWhiteSpace($EventId)) {
        $src['event_id'] = [guid]::NewGuid().ToString()
    } else {
        $src['event_id'] = $EventId
    }
    if ($JobId) { $src['job_id'] = $JobId }
    if ($PlanId) { $src['plan_id'] = $PlanId }
    if ($TaskId) { $src['task_id'] = $TaskId }
    if ($Worker) { $src['worker'] = $Worker }
    if ($Model) { $src['model'] = $Model }
    if ($Target) { $src['target'] = $Target }
    if ($Slice) { $src['slice'] = $Slice }
    if ($Step -ge 0) { $src['step'] = $Step }
    if ($Status) { $src['status'] = $Status }
    if ($null -ne $Detail) { $src['detail'] = $Detail }
    if ($DataJson) {
        try {
            $dataObj = $DataJson | ConvertFrom-Json
        } catch {
            Emit 'EVENT_INVALID reason=data-json-parse'
            exit 1
        }
        if ($null -eq $dataObj -or ($dataObj -isnot [System.Management.Automation.PSCustomObject] -and $dataObj -isnot [System.Collections.IDictionary])) {
            Emit 'EVENT_INVALID reason=data-not-object'
            exit 1
        }
        $src['data'] = $dataObj
    }
    Invoke-Append $src
}

# ---- Mode: -AppendJson (validate + normalize exactly one line) ----
if ($AppendJson) {
    try {
        $src = $AppendJson | ConvertFrom-Json
    } catch {
        Emit 'EVENT_INVALID reason=json-parse'
        exit 1
    }
    if ($null -eq $src -or ($src -isnot [System.Management.Automation.PSCustomObject] -and $src -isnot [System.Collections.IDictionary])) {
        Emit 'EVENT_INVALID reason=not-an-object'
        exit 1
    }
    Invoke-Append $src
}

# ---- Mode: -AppendFile (validate + append a JSONL batch in one process) ----
if ($AppendFile) {
    if (-not (Test-Path -LiteralPath $AppendFile)) {
        Emit 'EVENT_INVALID reason=append-file-not-found'
        exit 1
    }
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    foreach ($line in (Read-LogLines $logPath)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try {
            $obj = $line | ConvertFrom-Json
            if ($null -ne $obj -and -not [string]::IsNullOrWhiteSpace([string]$obj.event_id)) {
                [void]$seen.Add([string]$obj.event_id)
            }
        } catch { }
    }
    $appended = 0
    $duplicate = 0
    $invalid = 0
    $lineNo = 0
    foreach ($line in [IO.File]::ReadLines($AppendFile)) {
        $lineNo++
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try {
            $src = $line | ConvertFrom-Json
        } catch {
            Emit ("EVENT_INVALID line=" + $lineNo + " reason=json-parse")
            $invalid++
            continue
        }
        $reason = Get-InvalidReason $src
        if ($reason) {
            Emit ("EVENT_INVALID line=" + $lineNo + " reason=" + $reason)
            $invalid++
            continue
        }
        $canonical = New-CanonicalObject $src
        $compact = ConvertTo-CompactJson $canonical
        $eventId = [string]$canonical['event_id']
        if ($seen.Contains($eventId)) {
            $duplicate++
            continue
        }
        try {
            Write-EventLine $logPath $compact
            [void]$seen.Add($eventId)
            $appended++
            Emit ("EVENT_APPENDED event_id=" + $eventId)
        } catch {
            Emit ("EVENT_IO_ERROR line=" + $lineNo + " reason=append-failed")
            exit 1
        }
    }
    Emit ("EVENT_BATCH_APPENDED appended=" + $appended + " duplicate=" + $duplicate + " invalid=" + $invalid)
    if ($invalid -gt 0) { exit 1 }
    exit 0
}

# ---- Mode: -Validate (scan whole log) ----
if ($Validate) {
    $count = 0
    $lineNo = 0
    foreach ($line in (Read-LogLines $logPath)) {
        $lineNo++
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try {
            $obj = $line | ConvertFrom-Json
        } catch {
            Emit "EVENT_INVALID line=$lineNo reason=json-parse"
            exit 1
        }
        $reason = Get-InvalidReason $obj
        if ($reason) {
            Emit "EVENT_INVALID line=$lineNo reason=$reason"
            exit 1
        }
        $count++
    }
    Emit "EVENT_VALID count=$count"
    exit 0
}

# ---- Read mode: -Tail / -Since / -EventFilter / -JobIdFilter (never rewrites log) ----
$sinceDto = $null
if ($Since) {
    try {
        $sinceDto = [datetimeoffset]::Parse($Since, $invariant)
    } catch {
        Emit 'EVENT_INVALID reason=since-not-iso8601'
        exit 1
    }
}

$results = New-Object 'System.Collections.Generic.List[string]'
foreach ($line in (Read-LogLines $logPath)) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    try {
        $obj = $line | ConvertFrom-Json
    } catch { continue }
    if ($null -eq $obj) { continue }

    if ($null -ne $sinceDto) {
        try {
            $eventDto = [datetimeoffset]::Parse([string]$obj.ts, $invariant)
        } catch { continue }
        if ($eventDto.UtcDateTime -lt $sinceDto.UtcDateTime) { continue }
    }
    if ($EventFilter -and ([string]$obj.event) -ne $EventFilter) { continue }
    if ($JobIdFilter -and ([string]$obj.job_id) -ne $JobIdFilter) { continue }
    if ($PlanId -and -not $Append -and -not $AppendJson -and -not $Validate) {
        $evPlan = ''
        if ($obj.PSObject.Properties.Name -contains 'plan_id') { $evPlan = [string]$obj.plan_id }
        if ($evPlan -ne $PlanId) { continue }
    }
    $results.Add($line)
}

if ($Tail -gt 0 -and $results.Count -gt $Tail) {
    $start = $results.Count - $Tail
    $tailResults = $results.GetRange($start, $Tail)
} else {
    $tailResults = $results
}
foreach ($line in $tailResults) { Write-Output $line }
exit 0
