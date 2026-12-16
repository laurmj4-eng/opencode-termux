[CmdletBinding()]
param(
    [switch]$Acquire,
    [switch]$Renew,
    [switch]$Release,
    [switch]$Takeover,
    [switch]$Check,
    [switch]$Scan,
    [switch]$List,
    [switch]$Stale,

    [string]$JobId = '',
    [string]$Owner = '',
    [int]$TtlSeconds = 900,
    [int]$Epoch = 0,
    [string]$Dir = '',
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

if (-not $Dir) { $Dir = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet' }
$Dir = [IO.Path]::GetFullPath($Dir)
if (-not (Test-Path -LiteralPath $Dir)) {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
}
$leasesDir = Join-Path $Dir 'leases'
if (-not (Test-Path -LiteralPath $leasesDir)) {
    New-Item -ItemType Directory -Path $leasesDir -Force | Out-Null
}

function Fail-Usage([string]$message) {
    [Console]::Error.WriteLine('fleet-lease: ' + $message)
    exit 2
}

function Parse-IsoUtc([string]$value) {
    if (-not $value) { return $null }
    try { return [DateTime]::Parse($value, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() } catch { }
    try { return [DateTime]::Parse($value, $invariant, [System.Globalization.DateTimeStyles]::AssumeUniversal).ToUniversalTime() } catch { }
    return $null
}

function Read-Lease([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if (-not $raw -or -not $raw.job_id -or -not $raw.owner) { return $null }
        return [pscustomobject]@{
            job_id      = [string]$raw.job_id
            owner       = [string]$raw.owner
            epoch       = [int]$raw.epoch
            acquired_at = [string]$raw.acquired_at
            renewed_at  = [string]$raw.renewed_at
            expires_at  = [string]$raw.expires_at
        }
    } catch {
        return $null
    }
}

function Write-Lease([string]$path, $lease) {
    $record = [ordered]@{
        job_id      = [string]$lease.job_id
        owner       = [string]$lease.owner
        epoch       = [int]$lease.epoch
        acquired_at = [string]$lease.acquired_at
        renewed_at  = [string]$lease.renewed_at
        expires_at  = [string]$lease.expires_at
    }
    $tmpPath = $path + '.tmp.' + $PID + '.' + [guid]::NewGuid().ToString('N')
    $encoding = New-Object System.Text.UTF8Encoding($false)
    try {
        [System.IO.File]::WriteAllText($tmpPath, ($record | ConvertTo-Json -Compress), $encoding)
        Move-Item -LiteralPath $tmpPath -Destination $path -Force
    } catch {
        try { if (Test-Path -LiteralPath $tmpPath) { Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue } } catch { }
        throw
    }
}

function New-Lease([string]$jobId, [string]$owner, [int]$epoch) {
    $now = [DateTime]::UtcNow
    $nowText = $now.ToString('o', $invariant)
    return [pscustomobject]@{
        job_id      = $jobId
        owner       = $owner
        epoch       = $epoch
        acquired_at = $nowText
        renewed_at  = $nowText
        expires_at  = $now.AddSeconds($TtlSeconds).ToString('o', $invariant)
    }
}

function Test-LeaseExpired($lease) {
    $expires = Parse-IsoUtc ([string]$lease.expires_at)
    if ($null -eq $expires) { return $true }
    return ([DateTime]::UtcNow -ge $expires)
}

function Emit-Lease($lease) {
    if ($Json) {
        Write-Output ($lease | ConvertTo-Json -Compress)
    } else {
        Write-Output ('LEASE_OK job_id=' + $lease.job_id + ' owner=' + $lease.owner + ' epoch=' + $lease.epoch + ' expires_at=' + $lease.expires_at)
    }
    exit 0
}

function Emit-Held($lease) {
    Write-Output ('LEASE_HELD owner=' + $lease.owner + ' expires_at=' + $lease.expires_at)
    exit 1
}

function Emit-Stale($lease) {
    Write-Output ('LEASE_STALE owner=' + $lease.owner + ' epoch=' + $lease.epoch)
    exit 1
}

function Emit-Expired() {
    Write-Output 'LEASE_EXPIRED'
    exit 1
}

# -Scan is a modifier, not a mode; default JobId for scan leases
if ($Scan -and -not $JobId) { $JobId = 'watchdog-scan' }

# -List mode: list all leases
if ($List) {
    $leases = @()
    if (Test-Path -LiteralPath $leasesDir) {
        foreach ($f in (Get-ChildItem -LiteralPath $leasesDir -Filter '*.json' -ErrorAction SilentlyContinue)) {
            $l = Read-Lease $f.FullName
            if ($l) { $leases += $l }
        }
    }
    Write-Output ($leases | ConvertTo-Json -Compress -Depth 6)
    exit 0
}

$modeCount = 0
foreach ($switch in @($Acquire, $Renew, $Release, $Takeover, $Check)) { if ($switch) { $modeCount++ } }
if ($Scan -and $modeCount -eq 0) { $Check = [switch]$true; $modeCount = 1 }
if ($modeCount -ne 1) {
    Fail-Usage 'specify exactly one of -Acquire, -Renew, -Release, -Takeover, -Check (or use -Scan)'
}

$JobId = ([string]$JobId).Trim()
if (-not $JobId) { Fail-Usage '-JobId is required' }
if ($JobId.Length -gt 80) { Fail-Usage '-JobId is too long (max 80)' }
if ($JobId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
    Fail-Usage "invalid -JobId '$JobId': use letters, digits, dot, underscore, or hyphen; start alphanumeric"
}
if ($JobId -match '\.$') { Fail-Usage "invalid -JobId '$JobId': trailing dot is not allowed" }
if ($TtlSeconds -le 0) { Fail-Usage '-TtlSeconds must be greater than zero' }
if ($Epoch -lt 0) { Fail-Usage '-Epoch must be zero or greater' }
if (-not $Check) {
    $Owner = ([string]$Owner).Trim()
    if (-not $Owner) { Fail-Usage '-Owner is required' }
    if ($Owner -match '[\r\n]') { Fail-Usage '-Owner must not contain newlines' }
}

$leasePath = Join-Path $leasesDir ($JobId + '.json')
$lockPath = $leasePath + '.lock'
$lockStream = $null
for ($attempt = 0; $attempt -lt 50; $attempt++) {
    try {
        $lockStream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        break
    } catch [System.IO.IOException] {
        Start-Sleep -Milliseconds 20
    }
}
if ($null -eq $lockStream) {
    Write-Output 'LEASE_HELD owner=unknown expires_at=unknown'
    exit 1
}

try {
    $lease = Read-Lease $leasePath

    if ($Check) {
        if ($null -eq $lease) {
            if ($Json) {
                Write-Output (@{ status = 'free'; job_id = $JobId } | ConvertTo-Json -Compress)
            } else {
                Write-Output 'LEASE_FREE'
            }
            exit 0
        }
        if (Test-LeaseExpired $lease) {
            if ($Json) {
                $view = [ordered]@{ status = 'expired'; job_id = $lease.job_id; owner = $lease.owner; epoch = $lease.epoch; acquired_at = $lease.acquired_at; renewed_at = $lease.renewed_at; expires_at = $lease.expires_at }
                Write-Output ($view | ConvertTo-Json -Compress)
            } else {
                Write-Output 'LEASE_EXPIRED'
            }
            exit 1
        }
        if ($Json) {
            $view = [ordered]@{ status = 'held'; job_id = $lease.job_id; owner = $lease.owner; epoch = $lease.epoch; acquired_at = $lease.acquired_at; renewed_at = $lease.renewed_at; expires_at = $lease.expires_at }
            Write-Output ($view | ConvertTo-Json -Compress)
        } else {
            Write-Output ('LEASE_HELD owner=' + $lease.owner + ' expires_at=' + $lease.expires_at)
        }
        exit 1
    }

    if ($Acquire) {
        if ($null -ne $lease) {
            if (Test-LeaseExpired $lease) { Emit-Expired }
            Emit-Held $lease
        }
        $newLease = New-Lease $JobId $Owner 1
        Write-Lease $leasePath $newLease
        Emit-Lease $newLease
    }

    if ($Renew) {
        if ($null -eq $lease) { Emit-Expired }
        if (Test-LeaseExpired $lease) { Emit-Expired }
        if ([string]$lease.owner -ne $Owner) { Emit-Stale $lease }
        if ($Epoch -gt 0 -and [int]$lease.epoch -ne $Epoch) { Emit-Stale $lease }
        $nowText = [DateTime]::UtcNow.ToString('o', $invariant)
        $lease.renewed_at = $nowText
        $lease.expires_at = [DateTime]::UtcNow.AddSeconds($TtlSeconds).ToString('o', $invariant)
        Write-Lease $leasePath $lease
        Emit-Lease $lease
    }

    if ($Release) {
        if ($null -eq $lease) {
            if ($Json) {
                Write-Output (@{ status = 'released'; job_id = $JobId } | ConvertTo-Json -Compress)
            } else {
                Write-Output ('LEASE_RELEASED job_id=' + $JobId)
            }
            exit 0
        }
        if ([string]$lease.owner -ne $Owner) { Emit-Stale $lease }
        if ($Epoch -gt 0 -and [int]$lease.epoch -ne $Epoch) { Emit-Stale $lease }
        Remove-Item -LiteralPath $leasePath -Force -ErrorAction Stop
        if ($Json) {
            Write-Output (@{ status = 'released'; job_id = $JobId; epoch = [int]$lease.epoch } | ConvertTo-Json -Compress)
        } else {
            Write-Output ('LEASE_RELEASED job_id=' + $JobId + ' epoch=' + $lease.epoch)
        }
        exit 0
    }

    if ($Takeover) {
        if ($null -eq $lease) { Emit-Expired }
        $expired = Test-LeaseExpired $lease
        $stale = $false
        if ($Stale) { $stale = $true }
        # stale takeover: allow if expired or explicitly stale, or owner matches (self)
        if (-not $expired -and -not $stale -and [string]$lease.owner -ne $Owner) { Emit-Held $lease }
        $newLease = New-Lease $JobId $Owner ([int]$lease.epoch + 1)
        Write-Lease $leasePath $newLease
        Emit-Lease $newLease
    }
} finally {
    try { $lockStream.Dispose() } catch { }
}
