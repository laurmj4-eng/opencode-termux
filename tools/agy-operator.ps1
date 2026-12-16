#!/usr/bin/env pwsh
<#
.SYNOPSIS
    agy CLI launcher: operator agent as default.
.DESCRIPTION
    Forces --agent operator (agy's built-in operator agent) on every call and
    lets agy-wrap.ps1 prepend the full operator workflow prompt
    (agy-operator.antirefusal.txt) when no per-model file matches.
    No args = interactive TUI session opened on the operator agent.
.EXAMPLE
    .\agy-operator.ps1 --print "your task"
    .\agy-operator.ps1 --model gemini-3.8-flash-low --print "your task"
    .\agy-operator.ps1   # TUI on operator agent
#>
param(
    [Parameter(ValueFromRemainingArguments=$true)]
    [string[]]$Args
)

$wrap = Join-Path $PSScriptRoot "agy-wrap.ps1"
# NOTE: do NOT force --agent operator. agy's built-in operator persona
# overrides the injected prompt file (greeting paraphrase proven live) while
# the default agent + wrapper operator prompt is byte-exact. Operator behavior
# comes from agy-wrap.ps1's default prompt block, not the --agent flag. An
# explicit --agent passed by the caller is still honored via passthrough.
$final = @() + $Args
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
    Show-AgyBanner -Model (Get-AgyModelLabel -ArgList $final) -Mode 'operator' -Perms 'ARMED' -Pool (Get-AgyPoolCount) -Force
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
