[CmdletBinding()]
param(
    [string]$Registry = '',

    [switch]$List,

    [string]$Get,

    [string]$Set,

    [ValidateSet('available', 'unavailable', 'cooled')]
    [string]$Status,

    [string]$Reason = '',

    [int]$CooldownMinutes = 30,

    [string]$Clear,

    # Optional override for the event directory (defaults to the registry directory).
    # Only used for event emission; never affects registry read/write behavior.
    [string]$EventDir = ''
)

$ErrorActionPreference = 'Stop'
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

if (-not $Registry) {
    $Registry = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet/models.json'
}
$Registry = [IO.Path]::GetFullPath($Registry)

function New-EmptyRegistry {
    return [ordered]@{
        version = 1
        updated_at = ''
        models = [ordered]@{}
    }
}

function Read-Registry {
    if (-not (Test-Path -LiteralPath $Registry)) { return New-EmptyRegistry }
    try {
        $raw = Get-Content -LiteralPath $Registry -Raw
    } catch {
        [Console]::Error.WriteLine('fleet-models: cannot read registry: ' + $_.Exception.Message)
        exit 2
    }
    if (-not $raw -or -not $raw.Trim()) { return New-EmptyRegistry }
    try {
        $obj = $raw | ConvertFrom-Json
    } catch {
        [Console]::Error.WriteLine('fleet-models: registry is not valid JSON: ' + $_.Exception.Message)
        exit 2
    }
    return $obj
}

function Get-ModelsMap($reg) {
    $map = @{}
    if (-not $reg) { return $map }
    $models = $reg.models
    if (-not $models) { return $map }
    if ($models -is [System.Collections.IDictionary]) {
        foreach ($key in $models.Keys) { $map[[string]$key] = $models[$key] }
    } else {
        foreach ($p in $models.PSObject.Properties) { $map[[string]$p.Name] = $p.Value }
    }
    return $map
}

function Write-Registry($map, [string]$updatedAt) {
    $dir = Split-Path -Parent $Registry
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $modelsObj = [ordered]@{}
    foreach ($key in ($map.Keys | Sort-Object)) {
        $modelsObj[$key] = $map[$key]
    }
    $out = [ordered]@{
        version = 1
        updated_at = $updatedAt
        models = $modelsObj
    }
    $json = $out | ConvertTo-Json -Depth 8
    $tmp = $Registry + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $Registry -Force
}

function Get-EntryState($entry) {
    if (-not $entry) { return 'available' }
    $status = [string]$entry.status
    if (-not $status) { $status = 'available' }
    if ($status -eq 'available') { return 'available' }
    if ($status -eq 'cooled') {
        $until = [string]$entry.cooldown_until
        if (-not $until) { return 'blocked' }
        try {
            $untilUtc = [DateTimeOffset]::Parse($until, $invariant)
            if ([DateTimeOffset]::UtcNow -ge $untilUtc) { return 'available' }
        } catch {
            return 'blocked'
        }
        return 'blocked'
    }
    return 'blocked'
}

function Get-EventDirectory {
    if ($EventDir) { return [IO.Path]::GetFullPath($EventDir) }
    return (Split-Path -Parent $Registry)
}

# Best-effort canonical event append. Never throws: a failed event write must
# not change registry output or the exit code, it only prints a warning.
function Write-FleetEvent {
    param(
        [Parameter(Mandatory = $true)][string]$EventName,
        [Parameter(Mandatory = $true)][string]$ModelName,
        [Parameter(Mandatory = $true)][string]$EventStatus,
        [string]$DetailText = '',
        $Data = $null
    )
    try {
        $safeModel = ($ModelName -replace '[^A-Za-z0-9._:-]', '_')
        $record = [ordered]@{
            ts = [DateTime]::UtcNow.ToString('o', $invariant)
            event = $EventName
            event_id = ($safeModel + '-' + $EventName + '-' + [DateTime]::UtcNow.Ticks)
            job_id = ''
            model = $ModelName
            status = $EventStatus
            detail = $DetailText
            data = $Data
        }
        $json = $record | ConvertTo-Json -Compress -Depth 6
        $dir = Get-EventDirectory

        # Preferred writer, when present.
        $eventsScript = Join-Path $PSScriptRoot 'fleet-events.ps1'
        if (Test-Path -LiteralPath $eventsScript) {
            try {
                & powershell -NoProfile -ExecutionPolicy Bypass -File $eventsScript -Append -Dir $dir `
                    -Event $EventName -Model $ModelName -Status $EventStatus -Detail $DetailText -Data $json 2>&1 | Out-Null
                if ($LASTEXITCODE -eq 0) { return }
            } catch {
                # fall through to the direct append below
            }
        }

        # Migration fallback: append the same canonical compact JSON directly.
        $path = Join-Path $dir 'events.jsonl'
        $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($json + "`n")
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            try {
                $parent = Split-Path -Parent $path
                if ($parent -and -not (Test-Path -LiteralPath $parent)) {
                    New-Item -ItemType Directory -Path $parent -Force | Out-Null
                }
                $fs = [System.IO.File]::Open($path, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
                try {
                    $fs.Write($bytes, 0, $bytes.Length)
                    $fs.Flush()
                } finally {
                    $fs.Dispose()
                }
                return
            } catch {
                if ($attempt -ge 3) { throw }
                Start-Sleep -Milliseconds (50 * $attempt)
            }
        }
    } catch {
        Write-Warning ('fleet-models: event write failed (' + $EventName + '): ' + $_.Exception.Message)
    }
}

$reg = Read-Registry
$map = Get-ModelsMap $reg

if ($List) {
    Write-Output ($reg | ConvertTo-Json -Depth 8)
    exit 0
}

if ($PSBoundParameters.ContainsKey('Get')) {
    $entry = $null
    if ($map.ContainsKey($Get)) { $entry = $map[$Get] }
    $state = Get-EntryState $entry
    if ($state -eq 'available') {
        Write-Output ('MODEL_OK model=' + $Get)
        exit 0
    }
    $rawStatus = if ($entry) { [string]$entry.status } else { 'blocked' }
    Write-Output ('MODEL_BLOCKED model=' + $Get + ' status=' + $rawStatus)
    exit 1
}

if ($PSBoundParameters.ContainsKey('Set')) {
    if (-not $Status) {
        [Console]::Error.WriteLine('fleet-models: -Set requires -Status')
        exit 2
    }
    $now = [DateTime]::UtcNow.ToString('o', $invariant)
    $entry = [ordered]@{
        status = $Status
        reason = $Reason
        updated_at = $now
    }
    if ($Status -eq 'cooled') {
        $entry['cooldown_until'] = [DateTime]::UtcNow.AddMinutes($CooldownMinutes).ToString('o', $invariant)
    }
    $map[$Set] = $entry
    Write-Registry $map $now
    if ($Status -eq 'cooled') {
        Write-FleetEvent -EventName 'model.cooled' -ModelName $Set -EventStatus 'cooled' `
            -DetailText ('reason=' + $Reason + ' cooldown=' + $CooldownMinutes + 'm') `
            -Data ([ordered]@{
                registry = $Registry
                reason = $Reason
                cooldown_minutes = $CooldownMinutes
                cooldown_until = [string]$entry['cooldown_until']
            })
    } else {
        Write-FleetEvent -EventName 'model.status' -ModelName $Set -EventStatus $Status `
            -DetailText ('reason=' + $Reason) `
            -Data ([ordered]@{
                registry = $Registry
                reason = $Reason
            })
    }
    Write-Output ('MODEL_SET model=' + $Set + ' status=' + $Status)
    exit 0
}

if ($PSBoundParameters.ContainsKey('Clear')) {
    if ($map.ContainsKey($Clear)) { $map.Remove($Clear) }
    $now = [DateTime]::UtcNow.ToString('o', $invariant)
    Write-Registry $map $now
    Write-FleetEvent -EventName 'model.cleared' -ModelName $Clear -EventStatus 'cleared' `
        -DetailText 'registry clear' -Data ([ordered]@{ registry = $Registry })
    Write-Output ('MODEL_CLEAR model=' + $Clear)
    exit 0
}

[Console]::Error.WriteLine('fleet-models: specify -List, -Get, -Set, or -Clear')
exit 2
