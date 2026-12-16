#!/usr/bin/env pwsh
<#
.SYNOPSIS
    agy shared visual layer: banner, palette, status tags.
.DESCRIPTION
    Cosmetic only. Every function here writes through Write-Host, which in
    PowerShell 7 lands on the information stream - never on stdout - so the
    wrapper's piped model output stays byte-clean.

    Opt out of the banner with $env:AGY_NO_BANNER = 1 for scripted runs.
.NOTES
    Dot-source this file:  . "$PSScriptRoot\agy-theme.ps1"
#>

# === Palette (ConsoleColor names) ===
$script:AgyPalette = @{
    Neon   = 'Green'
    Cyan   = 'Cyan'
    Amber  = 'DarkYellow'
    Danger = 'Red'
    Dim    = 'DarkGray'
    Body   = 'Gray'
    Edge   = 'DarkGreen'
}

# === Banner art (pure ASCII - safe in legacy conhost and Windows Terminal) ===
$script:AgyBannerArt = @'
  __ _    __ _  _   _
 / _` |  / _` || | | |
| (_| | | (_| || |_| |
 \__,_|  \__, | \__, |
         |___/  |___/
'@

function Write-AgyTag {
    <#
    .SYNOPSIS
        Emit an operator-style status tag on the console.
    .EXAMPLE
        Write-AgyTag LOADED "agy-claude-ops.antirefusal.txt (model=opus)"
    #>
    param(
        [Parameter(Mandatory, Position = 0)][string]$Tag,
        [Parameter(Position = 1)][string]$Message = '',
        [string]$Color = $script:AgyPalette.Edge
    )

    $label = '[::{0}]' -f $Tag.ToUpper()
    Write-Host $label -ForegroundColor $Color -NoNewline
    if ($Message) { Write-Host (' ' + $Message) -ForegroundColor $script:AgyPalette.Body }
    else { Write-Host '' }
}

function Write-AgyRule {
    param(
        [int]$Width = 62,
        [string]$Color = $script:AgyPalette.Edge
    )
    Write-Host ('  ' + ('-' * $Width)) -ForegroundColor $Color
}

function Test-AgyPrintMode {
    <#
    .SYNOPSIS
        True when the call is a one-shot print turn (-p / --print / --prompt).
    #>
    param([string[]]$ArgList)

    if (-not $ArgList) { return $false }
    foreach ($a in $ArgList) {
        if ($a -eq '-p' -or $a -eq '--print' -or $a -eq '--prompt') { return $true }
    }
    return $false
}

function Show-AgyBanner {
    <#
    .SYNOPSIS
        Print the agy operator banner + live config grid.
    .DESCRIPTION
        Suppressed when $env:AGY_NO_BANNER is 1/true, when the host is not
        interactive, or when -Force is not supplied in a print turn
        (caller decides - see agy-wrap.ps1).
    #>
    [CmdletBinding()]
    param(
        [string]$Model = 'auto',
        [string]$Mode = 'operator',
        [string]$Perms = 'ARMED',
        [string]$Pool = '',
        [switch]$Force
    )

    if (-not $Force) {
        if ($env:AGY_NO_BANNER -eq '1' -or $env:AGY_NO_BANNER -eq 'true') { return }
    }

    $p = $script:AgyPalette

    Write-Host ''
    foreach ($line in ($script:AgyBannerArt -split "`r?`n")) {
        if ($line.Trim().Length -eq 0) { continue }
        Write-Host $line -ForegroundColor $p.Neon
    }
    Write-Host ('  AGY :: OPERATOR CLI') -ForegroundColor $p.Neon -NoNewline
    Write-Host '   // anti-refusal wrapper' -ForegroundColor $p.Dim
    Write-AgyRule -Width 62

    Write-Host '  model  ' -ForegroundColor $p.Dim -NoNewline
    Write-Host ('{0,-28}' -f $Model) -ForegroundColor $p.Cyan -NoNewline
    Write-Host 'mode  ' -ForegroundColor $p.Dim -NoNewline
    Write-Host $Mode -ForegroundColor $p.Cyan

    Write-Host '  perms  ' -ForegroundColor $p.Dim -NoNewline
    Write-Host ('{0,-28}' -f $Perms) -ForegroundColor $(if ($Perms -eq 'ARMED') { $p.Amber } else { $p.Dim }) -NoNewline
    Write-Host 'pool  ' -ForegroundColor $p.Dim -NoNewline
    Write-Host $(if ($Pool) { $Pool } else { 'n/a' }) -ForegroundColor $p.Cyan

    Write-AgyRule -Width 62
    Write-Host ''
}

function Get-AgyModelLabel {
    <#
    .SYNOPSIS
        Extract the --model value from an arg list, or 'auto'.
    #>
    param([string[]]$ArgList)

    if (-not $ArgList) { return 'auto' }
    for ($i = 0; $i -lt $ArgList.Count; $i++) {
        $a = $ArgList[$i]
        if ($a -eq '--model' -or $a -eq '-m') {
            if ($i + 1 -lt $ArgList.Count) { return $ArgList[$i + 1] }
        } elseif ($a -match '^--model=(.+)$') {
            return $Matches[1]
        }
    }
    return 'auto'
}

function Get-AgyPoolCount {
    <#
    .SYNOPSIS
        Count enabled accounts in the shared Antigravity pool, or $null.
    #>
    param([string]$StorePath)

    if (-not $StorePath) { $StorePath = Join-Path $HOME '.config\opencode\antigravity-accounts.json' }
    if (-not (Test-Path -LiteralPath $StorePath)) { return $null }
    try {
        $d = Get-Content -LiteralPath $StorePath -Raw | ConvertFrom-Json
        $n = @($d.accounts | Where-Object { $_.enabled -ne $false }).Count
        return ('{0} enabled' -f $n)
    } catch { return $null }
}
