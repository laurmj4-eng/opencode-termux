#Requires -Version 5.1
<#
.SYNOPSIS
    Egress IP rotation for the Cloudflare WARP tunnel.

.DESCRIPTION
    Safe rotation only: disconnect -> connect -> verify. It never touches the
    tunnel protocol or an endpoint override, because forcing those is what
    leaves WARP unable to perform happy-eyeballs (CF_HAPPY_EYEBALLS_MITM_FAILURE).

    Tracks both address families: WARP frequently egresses over IPv6
    (2a09:bac5:...), so a v4-only comparison would report "unchanged" on a real
    rotation.

    Every path ends with a best-effort reconnect and an explicit warning if the
    tunnel is not Connected, so the dashboard surfaces a real failure instead of
    pretending success.

    Status file: %TEMP%\agy-ip-rotate.status.json
    History:     %USERPROFILE%\.config\opencode\ip-history.jsonl

.OUTPUTS
    exit 0 = new egress IP verified
    exit 2 = tunnel healthy but IP unchanged
    exit 1 = tunnel not connected at the end
    exit 3 = another rotation is already running
#>
[CmdletBinding()]
param(
    [int]$Attempts = 3,
    [int]$ConnectTimeoutSec = 30,
    [string]$StatusPath = (Join-Path $env:TEMP 'agy-ip-rotate.status.json'),
    [string]$HistoryPath = (Join-Path $env:USERPROFILE '.config\opencode\ip-history.jsonl'),
    [switch]$Quiet
)

$ErrorActionPreference = 'Continue'

$warp = 'C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe'
if (-not (Test-Path -LiteralPath $warp)) {
    $c = Get-Command warp-cli -ErrorAction SilentlyContinue
    if ($c) { $warp = $c.Source } else { Write-Error 'warp-cli not found'; exit 1 }
}

function Write-Status {
    param([hashtable]$Data)
    try {
        $json = $Data | ConvertTo-Json -Depth 8 -Compress
        $tmp = "$StatusPath.$PID.tmp"
        [System.IO.File]::WriteAllText($tmp, $json)
        Move-Item -LiteralPath $tmp -Destination $StatusPath -Force
    } catch {}
}

function Get-WarpStatus { (& $warp status 2>&1 | Out-String).Trim() }

function Test-Connected { (Get-WarpStatus) -match 'Status update:\s*Connected' }

function Get-Egress {
    param([int]$Tries = 4)
    foreach ($u in @('https://api.ipify.org?format=json', 'https://api64.ipify.org?format=json')) {
        for ($i = 0; $i -lt $Tries; $i++) {
            try {
                $v = (Invoke-RestMethod -Uri $u -TimeoutSec 6).ip
                if ($v) { return [string]$v }
            } catch { }
            Start-Sleep -Milliseconds 700
        }
    }
    return $null
}

function Get-Egress6 {
    param([int]$Tries = 3)
    for ($i = 0; $i -lt $Tries; $i++) {
        try {
            $v = (Invoke-RestMethod -Uri 'https://api64.ipify.org?format=json' -TimeoutSec 6).ip
            if ($v -and ([string]$v).Contains(':')) { return [string]$v }
        } catch { }
        Start-Sleep -Milliseconds 700
    }
    return $null
}

function Set-Connected {
    & $warp --accept-tos connect 2>&1 | Out-Null
    for ($i = 0; $i -lt $ConnectTimeoutSec; $i++) {
        if (Test-Connected) { return $true }
        Start-Sleep -Seconds 1
    }
    return (Test-Connected)
}

# --- single-flight guard -------------------------------------------------
if (Test-Path -LiteralPath $StatusPath) {
    try {
        $prev = Get-Content -LiteralPath $StatusPath -Raw | ConvertFrom-Json
        if ($prev.state -eq 'running' -and $prev.pid) {
            $alive = Get-Process -Id ([int]$prev.pid) -ErrorAction SilentlyContinue
            $ageSec = ((Get-Date).ToUniversalTime() - [DateTime]$prev.startedAt.ToUniversalTime()).TotalSeconds
            if ($alive -and $ageSec -lt 150) {
                if (-not $Quiet) { Write-Output 'another rotation is already running' }
                exit 3
            }
        }
    } catch { }
}

$startedAt = (Get-Date).ToUniversalTime()
$state = @{
    state      = 'running'
    pid        = $PID
    startedAt  = $startedAt.ToString('o')
    finishedAt = $null
    before     = $null
    before6    = $null
    after      = $null
    after6     = $null
    changed    = $false
    attempts   = 0
    warp       = (Get-WarpStatus)
    error      = $null
}
Write-Status $state

$before = Get-Egress
$before6 = Get-Egress6
$state.before = $before
$state.before6 = $before6
Write-Status $state

$changed = $false
for ($try = 1; $try -le $Attempts; $try++) {
    $state.attempts = $try
    Write-Status $state

    & $warp --accept-tos disconnect 2>&1 | Out-Null
    Start-Sleep -Milliseconds 1500
    [void](Set-Connected)

    $ip = Get-Egress -Tries 3
    $ip6 = Get-Egress6 -Tries 2

    $v4Moved = [bool]($ip -and $before -and $ip -ne $before)
    $v6Moved = [bool]($ip6 -and $before6 -and $ip6 -ne $before6)

    if ($v4Moved -or $v6Moved) {
        $state.after = $ip
        $state.after6 = $ip6
        $changed = $true
        break
    }
    if ($ip -and -not $before) {
        # No baseline (tunnel was down): any reachable address is progress.
        $state.after = $ip
        $state.after6 = $ip6
        $changed = $true
        break
    }
}

# --- never leave the tunnel down ----------------------------------------
$connected = Test-Connected
if (-not $connected) { $connected = Set-Connected }

$finalIp = if ($state.after) { $state.after } else { Get-Egress -Tries 3 }
$finalIp6 = if ($state.after6) { $state.after6 } else { Get-Egress6 -Tries 2 }

if ($finalIp -and $state.before -and $finalIp -ne $state.before) { $changed = $true }
if ($finalIp6 -and $state.before6 -and $finalIp6 -ne $state.before6) { $changed = $true }

$state.after = $finalIp
$state.after6 = $finalIp6
$state.changed = [bool]$changed
$state.warp = (Get-WarpStatus)
$state.finishedAt = (Get-Date).ToUniversalTime().ToString('o')

if (-not $connected) {
    $state.state = 'error'
    $state.error = 'tunnel not connected after rotation'
    Write-Status $state
    if (-not $Quiet) { Write-Output ('ip-rotate: FAILED - ' + $state.error) }
    exit 1
}

$state.state = 'done'
Write-Status $state

try {
    $line = @{
        ts       = $state.finishedAt
        before   = $state.before
        before6  = $state.before6
        after    = $state.after
        after6   = $state.after6
        changed  = $state.changed
        attempts = $state.attempts
    } | ConvertTo-Json -Compress
    $dir = Split-Path -Parent $HistoryPath
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Add-Content -LiteralPath $HistoryPath -Value $line -Encoding UTF8
} catch { }

if (-not $Quiet) {
    Write-Output ("ip-rotate: {0} -> {1}  changed={2}  attempts={3}" -f $state.before, $state.after, $state.changed, $state.attempts)
}

if ($changed) { exit 0 } else { exit 2 }
