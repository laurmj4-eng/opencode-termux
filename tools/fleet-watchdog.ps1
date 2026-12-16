[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)]
    [string]$StatePath,

    [int]$TimeoutSeconds = 120,

    [string]$FleetMapPath,

    [string]$HeartbeatPath,

    [switch]$Json
)

$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
if (-not $FleetMapPath) {
    $FleetMapPath = Join-Path $repo '.opencode/state/fleet-map.json'
}
if (-not $HeartbeatPath) {
    $HeartbeatPath = Join-Path $repo '.opencode/state/fleet-heartbeat.json'
}

# Read and parse the JSON state file
try {
    $data = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json
} catch {
    Write-Error -ErrorAction Continue -Message "Parse error: $($_.Exception.Message)"
    exit 1
}

# State is normally {"workers": {id: {...}}}. Accept a flat array too.
$entries = @()
if ($null -ne $data.PSObject.Properties['workers']) {
    $workers = $data.workers
    if ($workers -is [System.Array]) {
        $entries = @($workers)
    } else {
        $entries = @($workers.PSObject.Properties.Value)
    }
} else {
    $entries = @($data)
}

# Resolve model from fleet-map.json because live state stores agent names, not models.
$modelByAgent = @{}
if (Test-Path -LiteralPath $FleetMapPath) {
    try {
        $fleetMap = Get-Content -LiteralPath $FleetMapPath -Raw | ConvertFrom-Json
        foreach ($agent in @($fleetMap.agents)) {
            if ($agent.name -and $agent.model) {
                $modelByAgent[[string]$agent.name] = [string]$agent.model
            }
        }
    } catch {
        Write-Warning "fleet-watchdog.ps1: fleet map parse failed: $($_.Exception.Message)"
    }
}

$now = [DateTimeOffset]::UtcNow
$staleFound = $false
$stale = New-Object System.Collections.Generic.List[object]

foreach ($entry in $entries) {
    if ($null -eq $entry) { continue }

    $status = [string]$entry.status
    if ($status -ne 'running' -and $status -ne 'dispatched') { continue }

    $taskId =
        if ($entry.task_id) { [string]$entry.task_id }
        elseif ($entry.taskId) { [string]$entry.taskId }
        elseif ($entry.id) { [string]$entry.id }
        elseif ($entry.sessionId) { [string]$entry.sessionId }
        else { '' }

    $worker =
        if ($entry.worker) { [string]$entry.worker }
        elseif ($entry.agent) { [string]$entry.agent }
        else { '' }

    $model =
        if ($entry.model) { [string]$entry.model }
        elseif ($worker -and $modelByAgent.ContainsKey($worker)) { $modelByAgent[$worker] }
        else { 'unresolved' }

    $startedText =
        if ($entry.startedAt) { [string]$entry.startedAt }
        elseif ($entry.started_at) { [string]$entry.started_at }
        else { '' }

    $missing = New-Object System.Collections.Generic.List[string]
    if (-not $taskId) { $missing.Add('taskId') }
    if (-not $worker) { $missing.Add('agent') }
    if (-not $entry.model -and -not ($worker -and $modelByAgent.ContainsKey($worker))) { $missing.Add('model') }
    if (-not $startedText) { $missing.Add('startedAt') }

    $ageSeconds = $null
    if ($startedText) {
        try {
            $started = [DateTimeOffset]::Parse($startedText, [System.Globalization.CultureInfo]::InvariantCulture)
            $ageSeconds = [int][math]::Round(($now - $started).TotalSeconds, 0)
        } catch {
            $missing.Add('startedAt')
        }
    }

    $isStale = $ageSeconds -ne $null -and $ageSeconds -gt $TimeoutSeconds
    if (-not $isStale -and $missing.Count -eq 0) { continue }

    $reason = if ($missing.Count -gt 0) { "schema:$($missing -join ',')" } else { 'stale' }
    $row = [ordered]@{
        task_id = $taskId
        worker = $worker
        model = $model
        age = $ageSeconds
        reason = $reason
    }
    $stale.Add($row)
    if (-not $Json) {
        Write-Output "[BLOCKED] task=$taskId worker=$worker model=$model age=$(if ($null -eq $ageSeconds) { 'unknown' } else { "$ageSeconds" })s reason=$reason"
    }
    $staleFound = $true
}

# Durable heartbeat consumed by operators and retention checks.
try {
    $heartbeatDir = Split-Path -Parent $HeartbeatPath
    if ($heartbeatDir -and -not (Test-Path -LiteralPath $heartbeatDir)) {
        New-Item -ItemType Directory -Force -Path $heartbeatDir | Out-Null
    }
    $heartbeat = [ordered]@{
        ts = [DateTimeOffset]::UtcNow.ToString('o')
        state = $StatePath
        workerCount = $entries.Count
        staleCount = $stale.Count
        stale = $stale
    }
    $heartbeatJson = $heartbeat | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($HeartbeatPath, $heartbeatJson, (New-Object System.Text.UTF8Encoding($false)))
} catch {
    Write-Warning "fleet-watchdog.ps1: heartbeat write failed at line $($_.InvocationInfo.ScriptLineNumber): $($_.Exception.Message)"
}

if ($Json) { ConvertTo-Json -InputObject ([object[]]$stale.ToArray()) -Compress }
if ($staleFound) { exit 0 } else { exit 2 }
