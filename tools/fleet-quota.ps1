[CmdletBinding()]
param(
    [string]$Dir = '',

    [switch]$Set,

    [switch]$Clear,

    [switch]$Get,

    [string]$Source = 'unknown',

    [string]$Detail = '',

    [string[]]$Model = @(),

    # Comma-separated alias for callers that build a native command line
    # (fleet-quota-watch.ps1 passes the observed model set this way). The
    # backing variable cannot be named $Models: PowerShell variables are
    # case-insensitive, so it would collide with the local $models array and
    # the [string] constraint would flatten it.
    [Alias('Models')]
    [string]$ModelCsv = '',

    [int]$TtlMinutes = 15,

    # When set, fleet-fallback.ps1 and the watchdog hold fallback launches while
    # this quota window is active. Log/preflight detections set this; a worker's
    # own LIMIT line does not (existing AutoResume contract stays intact).
    [switch]$HoldFallback,

    [switch]$Json,

    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

if (-not $Dir) { $Dir = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet' }
$Dir = [IO.Path]::GetFullPath($Dir)
if (-not (Test-Path -LiteralPath $Dir)) {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
}
$QuotaPath = Join-Path $Dir 'provider-quota.json'

function Get-UtcNowText {
    return [DateTime]::UtcNow.ToString('o', $invariant)
}

function Write-AtomicText([string]$path, [string]$text) {
    $tmpPath = $path + '.tmp'
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($tmpPath, $text, $encoding)
    Move-Item -LiteralPath $tmpPath -Destination $path -Force
}

function Read-QuotaRecord {
    if (-not (Test-Path -LiteralPath $QuotaPath)) { return $null }
    try {
        return Get-Content -LiteralPath $QuotaPath -Raw | ConvertFrom-Json
    } catch {
        return $null
    }
}

function Parse-Utc([string]$value) {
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

function Get-ActiveState($record) {
    # Returns $null when inactive/expired, otherwise a normalized active record.
    if ($null -eq $record) { return $null }
    if (-not [bool]$record.active) { return $null }
    $expires = Parse-Utc ([string]$record.expires_at)
    if ($expires -eq [DateTime]::MinValue) { return $null }
    if ([DateTime]::UtcNow -ge $expires) { return $null }
    $models = @()
    foreach ($item in @($record.models)) {
        $text = [string]$item
        if ($text -and $models -notcontains $text) { $models += $text }
    }
    return [pscustomobject]@{
        active = $true
        source = [string]$record.source
        detail = [string]$record.detail
        models = $models
        set_at = [string]$record.set_at
        updated_at = [string]$record.updated_at
        expires_at = [string]$record.expires_at
        hits = [int]$record.hits
        hold_fallback = [bool]$record.hold_fallback
    }
}

function Write-Record($record) {
    Write-AtomicText -path $QuotaPath -text ($record | ConvertTo-Json -Compress -Depth 8)
}

function Write-Result($state) {
    if ($Json) {
        if ($null -eq $state) {
            $payload = [ordered]@{ active = $false; quota_file = $QuotaPath }
        } else {
            $payload = [ordered]@{
                active = $true
                source = $state.source
                detail = $state.detail
                models = @($state.models)
                set_at = $state.set_at
                updated_at = $state.updated_at
                expires_at = $state.expires_at
                hits = $state.hits
                hold_fallback = $state.hold_fallback
                quota_file = $QuotaPath
            }
        }
        Write-Output ($payload | ConvertTo-Json -Compress -Depth 8)
        return
    }
    if ($null -eq $state) { return }
    Write-Output ('PROVIDER_QUOTA_ACTIVE source=' + $state.source + ' expires_at=' + $state.expires_at + ' models=' + @($state.models).Count + ' hold_fallback=' + $state.hold_fallback)
}

$mode = 'Get'
if ($Set) { $mode = 'Set' }
if ($Clear) { $mode = 'Clear' }
if ($Get) { $mode = 'Get' }

if ($mode -eq 'Set') {
    $now = [DateTime]::UtcNow
    $existing = Read-QuotaRecord
    $existingActive = Get-ActiveState $existing

    $setAt = $now
    $hits = 1
    $models = @()
    $hold = [bool]$HoldFallback
    $detail = [string]$Detail
    $sourceValue = [string]$Source

    if ($null -ne $existingActive) {
        $setAt = Parse-Utc $existingActive.set_at
        if ($setAt -eq [DateTime]::MinValue) { $setAt = $now }
        $hits = [int]$existingActive.hits + 1
        foreach ($item in @($existingActive.models)) {
            if ($item -and $models -notcontains [string]$item) { $models += [string]$item }
        }
        $hold = $hold -or [bool]$existingActive.hold_fallback
        if (-not $detail) { $detail = [string]$existingActive.detail }
        if ($sourceValue -eq 'unknown' -and $existingActive.source) { $sourceValue = [string]$existingActive.source }
    }

    foreach ($item in @($Model)) {
        $text = ([string]$item).Trim()
        if ($text -and $models -notcontains $text) { $models += $text }
    }
    foreach ($item in @(([string]$ModelCsv) -split ',')) {
        $text = ([string]$item).Trim()
        if ($text -and $models -notcontains $text) { $models += $text }
    }

    # Every new hit keeps the window open for a full TTL from now.
    $expires = $now.AddMinutes([Math]::Max(1, $TtlMinutes))
    if ($null -ne $existingActive) {
        $existingExpires = Parse-Utc $existingActive.expires_at
        if ($existingExpires -gt $expires) { $expires = $existingExpires }
    }

    $record = [ordered]@{
        active = $true
        source = $sourceValue
        detail = $detail
        models = @($models)
        set_at = $setAt.ToString('o', $invariant)
        updated_at = $now.ToString('o', $invariant)
        expires_at = $expires.ToString('o', $invariant)
        hits = $hits
        hold_fallback = [bool]$hold
    }
    Write-Record $record

    if (-not $Quiet) {
        Write-Output ('PROVIDER_QUOTA_SET source=' + $record.source + ' expires_at=' + $record.expires_at + ' hits=' + $record.hits + ' models=' + @($models).Count + ' hold_fallback=' + $record.hold_fallback)
    }
    if ($Json) { Write-Result (Get-ActiveState $record) }
    exit 0
}

if ($mode -eq 'Clear') {
    $record = [ordered]@{
        active = $false
        source = [string]$Source
        detail = [string]$Detail
        models = @()
        set_at = ''
        updated_at = (Get-UtcNowText)
        expires_at = ''
        hits = 0
        hold_fallback = $false
        cleared_at = (Get-UtcNowText)
    }
    Write-Record $record
    if (-not $Quiet) { Write-Output 'PROVIDER_QUOTA_CLEARED' }
    if ($Json) { Write-Result $null }
    exit 0
}

# -Get / default
$record = Read-QuotaRecord
$state = Get-ActiveState $record
if ($null -eq $state) {
    if ($Json) {
        Write-Result $null
    } elseif (-not $Quiet) {
        $reason = 'missing'
        if ($record) {
            if (-not [bool]$record.active) { $reason = 'cleared' } else { $reason = 'expired' }
        }
        Write-Output ('PROVIDER_QUOTA_INACTIVE reason=' + $reason)
    }
    exit 1
}
if ($Json) {
    Write-Result $state
} elseif (-not $Quiet) {
    Write-Output ($state | ConvertTo-Json -Compress -Depth 8)
}
exit 0
