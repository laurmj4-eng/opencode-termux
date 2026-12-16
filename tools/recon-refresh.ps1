#!/usr/bin/env pwsh
# CyberStrike recon refresher - periodic recon -> .opencode/recon/<host>.md cache.
# Usage: pwsh -File tools\recon-refresh.ps1 -Target <host> [-Tool enum|nmap] [-Ports top1000|80,443|-] [-Register|-Unregister] [-DryRun]
# Cache rotation: previous run is kept as <host>.prev.md; autopilot/target-memory reads <host>.md.
param(
    [Parameter(Mandatory=$true)][string]$Target,
    [ValidateSet("enum", "nmap")][string]$Tool = "enum",
    [string]$Ports = "top1000",
    [string]$OutDir = "C:\xampp\htdocs\opencode-cli\.opencode\recon",
    [switch]$Register,
    [switch]$Unregister,
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$safe = ($Target -replace "[^a-zA-Z0-9.-]", "_").ToLower()
$taskName = "CyberStrikeReconRefresh-$safe"
$self = "C:\xampp\htdocs\opencode-cli\tools\recon-refresh.ps1"

if ($Unregister) {
    schtasks /Delete /TN $taskName /F 2>&1 | Out-Host
    "UNREGISTERED: $taskName (exit $LASTEXITCODE)"
    exit 0
}

if ($Register) {
    $tr = "pwsh -NoProfile -File `"$self`" -Target $Target -Tool $Tool -Ports `"$Ports`""
    schtasks /Create /TN $taskName /SC DAILY /ST 06:00 /TR $tr /F 2>&1 | Out-Host
    "REGISTERED: $taskName daily 06:00 (exit $LASTEXITCODE)"
    exit 0
}

if ($Tool -eq "enum") {
    $cmdLine = "cmd /c C:\cyberstrike\tools\enum.cmd $Target"
} else {
    $portArg = if ($Ports -eq "top1000") { "--top-ports 1000" } elseif ($Ports -eq "-") { "-p-" } else { "-p $Ports" }
    $cmdLine = "nmap -sT -Pn -sV $portArg $Target"
}

$outFile = Join-Path $OutDir "$safe.md"
$prevFile = Join-Path $OutDir "$safe.prev.md"

if ($DryRun) {
    "DRYRUN would run: $cmdLine"
    "DRYRUN would write: $outFile (previous -> $prevFile)"
    "DRYRUN schedule: -Register creates daily 06:00 task '$taskName'"
    exit 0
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
if (Test-Path -LiteralPath $outFile) { Copy-Item -LiteralPath $outFile -Destination $prevFile -Force }

$header = "# RECON CACHE - $Target`nRun: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') | Tool: $Tool | Ports: $Ports`nCommand: $cmdLine`n"
$body = & pwsh -NoProfile -Command $cmdLine 2>&1 | Out-String
[IO.File]::WriteAllText($outFile, $header + "`n" + $body)
"RECON WRITTEN: $outFile ($($body.Length) chars, exit $LASTEXITCODE)"
