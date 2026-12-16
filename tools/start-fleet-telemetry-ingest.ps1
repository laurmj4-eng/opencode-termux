[CmdletBinding()]
param(
    [string]$Dir = '',
    [int]$MaxBytes = 10485760,
    [switch]$Once,
    [switch]$Quiet,
    [switch]$Wait
)

$ErrorActionPreference = 'Stop'

function Get-PSHostPath {
    $c = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($c -and $c.Source) { return $c.Source }
    $c = Get-Command powershell -ErrorAction SilentlyContinue
    if ($c -and $c.Source) { return $c.Source }
    return 'powershell.exe'
}
$psHost = Get-PSHostPath
$ingest = Join-Path $PSScriptRoot 'fleet-telemetry-ingest.ps1'
if (-not $Dir) {
    $Dir = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet'
}
$Dir = [IO.Path]::GetFullPath($Dir)
if (-not (Test-Path -LiteralPath $Dir)) {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
}

$argList = @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass',
    '-File', $ingest,
    '-Dir', $Dir,
    '-MaxBytes', [string]$MaxBytes
)
if ($Once) { $argList += '-Once' }
if ($Quiet) { $argList += '-Quiet' }
$quoted = @($argList | ForEach-Object {
    $s = [string]$_
    if ($s -match '\s') { '"' + $s + '"' } else { $s }
})
$argString = $quoted -join ' '

$startArgs = @{ FilePath = $psHost; ArgumentList = $argString; PassThru = $true }
if ($PSVersionTable.PSEdition -ne 'Core' -or $IsWindows) { $startArgs['WindowStyle'] = 'Hidden' }

if ($Wait) {
    $startArgs['Wait'] = $true
    $p = Start-Process @startArgs
    Write-Output ('TELEMETRY_INGEST_EXIT code=' + $p.ExitCode)
    exit $p.ExitCode
}

$p = Start-Process @startArgs
$pidPath = Join-Path $Dir '.ingest.pid'
[IO.File]::WriteAllText($pidPath, [string]$p.Id, (New-Object System.Text.UTF8Encoding($false)))
Write-Output ('TELEMETRY_INGEST_STARTED pid=' + $p.Id + ' dir=' + $Dir)
