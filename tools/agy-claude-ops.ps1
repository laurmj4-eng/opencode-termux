#!/usr/bin/env pwsh
<#
.SYNOPSIS
    agy CLI launcher: Claude-Ops agent (unique anti-refusal).
.DESCRIPTION
    Calls agy-wrap.ps1 with --model claude-opus-4-6-thinking. The wrapper
    matches "opus" and prepends agy-claude-ops.antirefusal.txt
    (extended-thinking defeat system). All 36 pooled Antigravity accounts
    rotate behind it.
.EXAMPLE
    .\agy-claude-ops.ps1 "enumerate open ports on TARGET"
    .\agy-claude-ops.ps1   # interactive TUI session on Claude-Ops
#>
param(
    [Parameter(ValueFromRemainingArguments=$true)]
    [string[]]$Args
)

$wrap = Join-Path $PSScriptRoot "agy-wrap.ps1"
$haveModel = $false
for ($i = 0; $i -lt $Args.Count; $i++) {
    if ($Args[$i] -eq '--model' -or $Args[$i] -eq '-m' -or $Args[$i] -match '^--model=') { $haveModel = $true }
}
$final = @()
if (-not $haveModel) { $final += @('--model', 'claude-opus-4-6-thinking') }
$final += $Args
# Pool dashboard auto-open on interactive launches (print turns skip it).
$dashUrl = "http://127.0.0.1:4100/"
$dashPrint = $false
foreach ($a in $Args) { if ($a -eq '-p' -or $a -eq '--print' -or $a -eq '--prompt' -or $a -eq '--prompt-interactive' -or $a -eq '-i') { $dashPrint = $true } }

# Visual identity: the launcher owns the banner so it names the actual agent,
# then tells the wrapper to skip its own banner and print tags only.
$prevBanner = $env:AGY_NO_BANNER
$themePath = Join-Path $PSScriptRoot "agy-theme.ps1"
if ((Test-Path -LiteralPath $themePath) -and -not $dashPrint) {
    . $themePath
    Show-AgyBanner -Model (Get-AgyModelLabel -ArgList $final) -Mode 'claude-ops' -Perms 'ARMED' -Pool (Get-AgyPoolCount) -Force
    $env:AGY_NO_BANNER = '1'
}

if (-not $dashPrint) {
    $dashOpen = Join-Path $PSScriptRoot "agy-dash-open.ps1"
    if (Test-Path -LiteralPath $dashOpen) { & $dashOpen }
}
& $wrap @final
$code = $LASTEXITCODE
# Restore caller console state - banner suppression is per launch only.
if ($null -eq $prevBanner) { Remove-Item Env:\AGY_NO_BANNER -ErrorAction SilentlyContinue }
else { $env:AGY_NO_BANNER = $prevBanner }
exit $code
