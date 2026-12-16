#Requires -Version 5.1
<#
.SYNOPSIS
    Per-turn agy driver: every turn runs on the healthiest account, while the
    conversation is kept alive with --continue.

.DESCRIPTION
    A long-lived agy process reads the credential once at startup, so a live TUI
    cannot switch accounts. This driver sidesteps that: one short process per
    turn, --continue carries the conversation, and the launcher rotates accounts
    (plus refreshes stale quota) before it starts.

    No "restart" is ever visible - you keep typing, the context survives.

.EXAMPLE
    agy-chat.ps1
    you> summarise this repo
    you> /new
    you> different question
#>
[CmdletBinding()]
param(
    [string]$Model,
    [switch]$NoBanner
)

$ErrorActionPreference = 'Stop'

$safe = Join-Path $PSScriptRoot 'agy-safe.ps1'
if (-not (Test-Path -LiteralPath $safe)) {
    $safe = 'C:\Users\emili\AppData\Local\agy\bin\agy-safe.ps1'
}
if (-not (Test-Path -LiteralPath $safe)) {
    Write-Error "agy-safe.ps1 not found (looked next to this script and in %LOCALAPPDATA%\agy\bin)"
    exit 1
}

$Api = 'http://127.0.0.1:4100'

function Get-Serving {
    try {
        $j = (Invoke-WebRequest "$Api/api/agy-current" -UseBasicParsing -TimeoutSec 5).Content | ConvertFrom-Json
        return $j.serving
    } catch {
        return $null
    }
}

if (-not $NoBanner) {
    Write-Host 'agy-chat - one turn per account, conversation kept via --continue'
    Write-Host 'commands: /new  /who  /quota  /exit'
}

$continue = $false

:main while ($true) {
    Write-Host -NoNewline 'you> '
    $line = [Console]::In.ReadLine()
    if ($null -eq $line) { break }
    $line = $line.Trim()
    if (-not $line) { continue main }

    switch -Regex ($line) {
        '^/(exit|quit|q)$' {
            return
        }
        '^/new$' {
            $continue = $false
            Write-Host '  next turn starts a new conversation'
            continue main
        }
        '^/who$' {
            $s = Get-Serving
            if ($s) { Write-Host ("  serving idx {0}  {1}" -f $s.index, $s.email) }
            else { Write-Host '  dashboard not reachable (rotation still applies at launch)' }
            continue main
        }
        '^/quota$' {
            $s = Get-Serving
            if ($s) { Write-Host ("  idx {0}  gemini {1:P1}  claude/gpt {2:P1}" -f $s.index, $s.gemRemain, $s.clRemain) }
            else { Write-Host '  dashboard not reachable' }
            continue main
        }
        '^/help$' {
            Write-Host '  /new  start a fresh conversation   /who  serving account'
            Write-Host '  /quota live quota for serving acct /exit quit'
            continue main
        }
    }

    $agyArgs = @('-p', $line)
    if ($continue) { $agyArgs += '--continue' }
    if ($Model) { $agyArgs += @('--model', $Model) }

    $sw = [Diagnostics.Stopwatch]::StartNew()
    $out = & $safe @agyArgs
    $code = $LASTEXITCODE
    $sw.Stop()

    # --continue fails if the previous conversation was pruned: retry fresh.
    if ($continue -and $code -ne 0 -and -not ($out | Out-String).Trim()) {
        $out = & $safe -p $line
        $code = $LASTEXITCODE
    }

    $out | ForEach-Object { "$_" }
    $continue = $true

    $s = Get-Serving
    $who = if ($s) { 'idx ' + $s.index } else { '?' }
    $status = if ($code -eq 0) { 'ok' } else { "exit $code" }
    Write-Host ("  [{0}] {1:N1}s  acct {2}" -f $status, $sw.Elapsed.TotalSeconds, $who)
}
