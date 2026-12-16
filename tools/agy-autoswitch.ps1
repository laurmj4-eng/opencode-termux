#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Automatic agy account rotation across the Antigravity pool.
.DESCRIPTION
    Picks the healthiest enabled account and points agy at it, with no manual
    Gmail switching. All credential work is delegated to the local dashboard,
    which already owns the safe handoff:
        GET  /api/accounts   - pool + remaining quota
        GET  /api/agy-current- which pool account agy is serving (hash match)
        POST /api/agy-use    - back up the live blob, then rewrite it
    This script never touches the Credential Manager directly, so there is one
    code path for rotation whether it is triggered here or from the UI.
.PARAMETER Family
    gemini | claude | auto. auto resolves to claude when the forwarded args
    mention claude, otherwise gemini.
.PARAMETER IfBelow
    Rotate when the current account's remaining fraction is at or below this
    value. Default 0 = only when actually exhausted.
.PARAMETER Force
    Rotate even if the current account is healthy.
.PARAMETER Validate
    After switching, run one tiny agy turn; roll back on auth failure.
.PARAMETER DryRun
    Report the decision without touching the credential.
.EXAMPLE
    .\agy-autoswitch.ps1 -DryRun
.EXAMPLE
    .\agy-autoswitch.ps1 -IfBelow 0.1
#>
param(
    [int]$Port = 4100,
    [ValidateSet('auto', 'gemini', 'claude')][string]$Family = 'auto',
    [double]$IfBelow = 0,
    [switch]$Force,
    [switch]$Validate,
    [switch]$DryRun,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$base = "http://127.0.0.1:$Port"

function Write-SwitchTag([string]$Text, [string]$Color = 'DarkGray') {
    if (-not $Quiet) { Write-Host $Text -ForegroundColor $Color }
}

function Get-Json([string]$Path) {
    # Local dashboard requests can take longer than 3s while the pool/quota
    # store is being updated; allow a more realistic window before failing.
    (Invoke-WebRequest -Uri ($base + $Path) -TimeoutSec 10 -UseBasicParsing).Content | ConvertFrom-Json
}

function Post-Json([string]$Path, $Payload) {
    $body = $Payload | ConvertTo-Json -Compress
    (Invoke-WebRequest -Uri ($base + $Path) -Method Post -Body $body `
        -ContentType 'application/json' -TimeoutSec 10 -UseBasicParsing).Content | ConvertFrom-Json
}

function Format-Remain($Value) {
    if ($null -eq $Value) { return 'unknown' }
    return ([math]::Round([double]$Value * 100, 1)).ToString() + '%'
}

# --- dashboard must be up; start it silently if not -------------------------
$up = $false
try { $null = Get-Json '/api/accounts'; $up = $true } catch { $up = $false }
if (-not $up) {
    $open = Join-Path $PSScriptRoot 'agy-dash-open.ps1'
    if (Test-Path -LiteralPath $open) { & $open -Port $Port -NoBrowser -Quiet }
    $deadline = (Get-Date).AddSeconds(10)
    while (-not $up -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 300
        try { $null = Get-Json '/api/accounts'; $up = $true } catch {}
    }
}
if (-not $up) {
    Write-SwitchTag '[::SWITCH] dashboard unreachable - keeping current account' 'DarkYellow'
    return
}

# --- pool state -------------------------------------------------------------
$data = Get-Json '/api/accounts'
$accs = @($data.accounts)

$serving = $null
try {
    $cur = Get-Json '/api/agy-current'
    if ($cur.ok -and $cur.serving) { $serving = [int]$cur.serving.index }
} catch {}

$fam = $Family
if ($fam -eq 'auto') {
    $fam = 'gemini'
    foreach ($a in $args) { if ([string]$a -match '(?i)claude') { $fam = 'claude'; break } }
}

$remainOf = {
    param($Account)
    if ($fam -eq 'claude') { return $Account.clRemain }
    return $Account.gemRemain
}

$currentAcc = $null
$currentRemain = $null
if ($null -ne $serving) {
    $currentAcc = $accs | Where-Object { $_.index -eq $serving } | Select-Object -First 1
    if ($currentAcc) { $currentRemain = & $remainOf $currentAcc }
}

# --- live quota for the account that actually matters -----------------------
# The pool's cachedQuota used to be frozen for days. If the serving account's
# numbers are stale, pull just that one (two HTTP calls, ~1s) before deciding.
$StaleMinutes = 15
if ($null -ne $currentAcc) {
    $upd = [long]$currentAcc.quotaUpdated
    $ageMin = if ($upd -gt 0) { ((Get-Date).ToUniversalTime() - [DateTimeOffset]::FromUnixTimeMilliseconds($upd).UtcDateTime).TotalMinutes } else { 9999 }
    if ($ageMin -gt $StaleMinutes) {
        $qs = Join-Path $PSScriptRoot 'agy-quota-refresh.ps1'
        if (Test-Path -LiteralPath $qs) {
            # A refresh is an optimization, never a precondition: with
            # $ErrorActionPreference = 'Stop' an unhandled throw here (no client
            # secret, pwsh missing, network) used to abort the whole rotation
            # with a red error block on every agy launch. Fall back to the
            # cached quota and let the decision below run.
            try {
                & $qs -Index @([int]$currentAcc.index) -Quiet | Out-Null
                $data = Get-Json '/api/accounts'
                $accs = @($data.accounts)
                $currentAcc = $accs | Where-Object { $_.index -eq $serving } | Select-Object -First 1
                $currentRemain = if ($currentAcc) { & $remainOf $currentAcc } else { $null }
            } catch {
                Write-SwitchTag ('[::SWITCH] live quota refresh skipped: ' + $_.Exception.Message) 'DarkYellow'
            }
        }
    }
}

# --- rotation decision ------------------------------------------------------
$reason = $null
if ($Force) { $reason = 'forced' }
elseif ($null -eq $serving) { $reason = 'agy is not on a pool account' }
elseif ($null -eq $currentAcc) { $reason = 'serving account is not in the pool' }
elseif (-not $currentAcc.enabled) { $reason = 'current account disabled' }
elseif ($null -ne $currentRemain -and [double]$currentRemain -le $IfBelow) {
    $reason = ('remaining {0} <= {1}' -f (Format-Remain $currentRemain), (Format-Remain $IfBelow))
}

if (-not $reason) {
    Write-SwitchTag ("[::SWITCH] keep {0} ({1} left)" -f $currentAcc.email, (Format-Remain $currentRemain))
    return
}

# --- pick the healthiest eligible account -----------------------------------
# Rank is precomputed: a closure inside Sort-Object does not bind reliably, and
# a stub entry with no email (seen at idx 35) must never be selected.
$cands = @(
    $accs |
        Where-Object {
            $r = & $remainOf $_
            $_.enabled -and $_.email -and $_.index -ne $serving -and
                ($null -eq $r -or [double]$r -gt $IfBelow)
        } |
        ForEach-Object {
            $r = & $remainOf $_
            [PSCustomObject]@{
                index = [int]$_.index
                email = [string]$_.email
                known = ($null -ne $r)
                rank  = $(if ($null -eq $r) { 0.99 } else { [double]$r })
            }
        }
)

if ($cands.Count -eq 0) {
    Write-SwitchTag '[::SWITCH] pool has no eligible account left' 'Red'
    return
}

# Unknown quota ranks just under a full account; fresh entries are usually
# untouched. Ties break on index for determinism.
$best = $cands |
    Sort-Object -Property @{ Expression = 'rank'; Descending = $true },
                            @{ Expression = 'index'; Descending = $false } |
    Select-Object -First 1

$from = if ($currentAcc) { $currentAcc.email } else { '(none)' }
$bestRemain = if ($best.known) { Format-Remain $best.rank } else { 'unknown' }
$line = '[::SWITCH] {0} -> {1} (idx {2}, {3} left) :: {4}' -f `
    $from, $best.email, $best.index, $bestRemain, $reason

if ($DryRun) {
    Write-SwitchTag ($line + '  [dry-run]') 'Cyan'
    return
}

try {
    $null = Post-Json '/api/agy-use' @{ index = [int]$best.index }
} catch {
    Write-SwitchTag ('[::SWITCH] handoff failed: ' + $_.Exception.Message) 'DarkYellow'
    return
}

Write-SwitchTag $line 'Green'

# --- optional proof that the new token actually authenticates --------------
if ($Validate) {
    $exe = 'C:\Users\emili\AppData\Local\agy\bin\agy.exe'
    $out = & $exe -p 'reply with the single word: ok' 2>&1 | Out-String
    $code = $LASTEXITCODE
    $bad = ($code -ne 0) -or ($out -match '(?i)invalid_grant|unauthor|permission_denied|\b401\b|token has been expired')
    if ($bad) {
        Write-SwitchTag '[::SWITCH] new token failed validation - rolling back' 'Red'
        if ($null -ne $serving) {
            try { $null = Post-Json '/api/agy-use' @{ index = $serving }; Write-SwitchTag ('[::SWITCH] restored idx ' + $serving) 'DarkYellow' }
            catch { Write-SwitchTag '[::SWITCH] rollback failed - use the dashboard restore button' 'Red' }
        } else {
            # No pool account was serving: the dashboard's pre-write backup is the
            # only copy of the original credential, so restore that instead.
            try { $null = Post-Json '/api/agy-restore' @{}; Write-SwitchTag '[::SWITCH] restored pre-switch credential from backup' 'DarkYellow' }
            catch { Write-SwitchTag '[::SWITCH] rollback failed - use the dashboard restore button' 'Red' }
        }
        exit 2
    }
    Write-SwitchTag '[::SWITCH] new token validated' 'Green'
}
