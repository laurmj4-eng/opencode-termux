#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Ensure the agy pool dashboard is running, then open it.
.DESCRIPTION
    Idempotent and fast: returns in well under a second when the listener
    already answers, so it can be called on every interactive agy launch.
    If the port is dead it starts agy-dash.ps1 hidden, polls /api/accounts
    until it answers, then opens the URL. A blind Sleep is intentionally
    avoided - the old launchers slept 3s and opened the browser whether or
    not the server had bound the port yet.
.PARAMETER Port
    Dashboard port. Default 4100.
.PARAMETER TimeoutSec
    Max seconds to wait for a freshly started server. Default 10.
.PARAMETER NoBrowser
    Start/verify the server but do not open a window.
.PARAMETER Quiet
    Suppress status lines.
.EXAMPLE
    .\agy-dash-open.ps1
.EXAMPLE
    .\agy-dash-open.ps1 -NoBrowser -Quiet
#>
param(
    [int]$Port = 4100,
    [int]$TimeoutSec = 10,
    [switch]$NoBrowser,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

$base  = "http://127.0.0.1:$Port/"
$probe = "${base}api/accounts"

function Test-Dash {
    try {
        $r = Invoke-WebRequest -Uri $probe -TimeoutSec 1 -UseBasicParsing
        return ($r.StatusCode -eq 200)
    } catch {
        return $false
    }
}

function Write-DashTag([string]$Text, [string]$Color = 'DarkGray') {
    if (-not $Quiet) { Write-Host $Text -ForegroundColor $Color }
}

$up = Test-Dash

if (-not $up) {
    $dash = Join-Path $PSScriptRoot 'agy-dash.ps1'
    if (-not (Test-Path -LiteralPath $dash)) {
        Write-DashTag "[::DASH] agy-dash.ps1 not found next to this script" 'DarkYellow'
        return
    }

    # powershell.exe (5.1) keeps the listener alive independently of the
    # caller's pwsh process, which may exit moments later.
    Start-Process -FilePath 'powershell' `
        -ArgumentList @('-NoProfile', '-WindowStyle', 'Hidden', '-File', $dash) `
        -WindowStyle Hidden | Out-Null

    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 250
        if (Test-Dash) { $up = $true; break }
    }
}

if (-not $up) {
    Write-DashTag "[::DASH] no answer on $base within ${TimeoutSec}s" 'DarkYellow'
    return
}

if ($NoBrowser) {
    Write-DashTag "[::DASH] $base (server up, browser suppressed)"
    return
}

$brave = 'C:\Program Files\BraveSoftware\Brave-Browser\Application\brave.exe'
try {
    if (Test-Path -LiteralPath $brave) {
        Start-Process -FilePath $brave -ArgumentList $base | Out-Null
    } else {
        Start-Process $base | Out-Null
    }
    Write-DashTag "[::DASH] $base"
} catch {
    Write-DashTag "[::DASH] open failed: $($_.Exception.Message)" 'DarkYellow'
}
