#!/usr/bin/env pwsh
# CyberStrike report generator - deterministic findings.jsonl -> markdown.
# Usage: pwsh -File tools\mission-report.ps1 [-DryRun] [-Findings <path>] [-Mission <path>]
param(
    [string]$Findings = "C:\xampp\htdocs\opencode-cli\chmsu-evidence\findings.jsonl",
    [string]$Mission = "C:\xampp\htdocs\opencode-cli\.opencode/state\mission.md",
    [string]$OutDir = "C:\xampp\htdocs\opencode-cli\.opencode\reports",
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $Findings)) {
    Write-Host "ERROR findings file not found: $Findings"
    exit 1
}

$rows = @()
foreach ($line in Get-Content -LiteralPath $Findings) {
    $l = $line.Trim()
    if (-not $l) { continue }
    try { $rows += ($l | ConvertFrom-Json) } catch {}
}

$confirmed = @($rows | Where-Object { $_.status -eq "confirmed" }).Count
$suspected = @($rows | Where-Object { $_.status -eq "suspected" }).Count

$sb = [System.Text.StringBuilder]::new()
$ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
[void]$sb.AppendLine("# Engagement Report - $ts")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("## Summary")
[void]$sb.AppendLine("- Findings: $($rows.Count) (confirmed: $confirmed, suspected: $suspected)")
[void]$sb.AppendLine("")

$byTarget = $rows | Group-Object -Property target | Sort-Object Name
[void]$sb.AppendLine("## Targets")
[void]$sb.AppendLine("| target | findings | confirmed | classes |")
[void]$sb.AppendLine("|---|---|---|---|")
foreach ($g in $byTarget) {
    $cn = @($g.Group | Where-Object { $_.status -eq "confirmed" }).Count
    $classes = ($g.Group | ForEach-Object { ($_.class -split " ")[0] } | Select-Object -Unique) -join ", "
    [void]$sb.AppendLine("| $($g.Name) | $($g.Count) | $cn | $classes |")
}
[void]$sb.AppendLine("")
[void]$sb.AppendLine("## Findings detail")
[void]$sb.AppendLine("")
$i = 0
foreach ($r in $rows) {
    $i++
    [void]$sb.AppendLine("### $i. $($r.class)")
    [void]$sb.AppendLine("- Target: $($r.target)")
    [void]$sb.AppendLine("- Status: $($r.status) | Timestamp: $($r.ts)")
    [void]$sb.AppendLine("- Evidence: ``$($r.evidence)``")
    [void]$sb.AppendLine("")
}

if (Test-Path -LiteralPath $Mission) {
    $m = Get-Content -LiteralPath $Mission -Raw
    [void]$sb.AppendLine("## Mission state")
    [void]$sb.AppendLine('```')
    [void]$sb.AppendLine(($m -split "`n" | Where-Object { $_ -match '^(Status|Target|Scope|Mode):|^- \[' } ) -join "`n")
    [void]$sb.AppendLine('```')
    [void]$sb.AppendLine("")
}

[void]$sb.AppendLine("_Deterministic extract from findings.jsonl - raw evidence lines only, no interpretation._")

if ($DryRun) {
    Write-Host "DRYRUN report would contain: $($rows.Count) findings, $($byTarget.Count) target(s), $($sb.Length) chars"
    Write-Host "DRYRUN would write: $OutDir\report-latest.md"
    exit 0
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$stamped = Join-Path $OutDir ("report-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".md")
$latest = Join-Path $OutDir "report-latest.md"
[IO.File]::WriteAllText($stamped, $sb.ToString())
[IO.File]::WriteAllText($latest, $sb.ToString())
Write-Host "REPORT WRITTEN: $stamped"
Write-Host "REPORT WRITTEN: $latest ($($rows.Count) findings, $($byTarget.Count) target(s))"
