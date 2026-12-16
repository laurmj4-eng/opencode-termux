param(
  [int]$Port = 8099,
  [switch]$Background,
  [string]$Proxy = '',
  [switch]$Clean
)

$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot
$env:DASHBOARD_PORT = "$Port"

$bunExe = "C:\Users\emili\AppData\Roaming\npm\node_modules\bun\bin\bun.exe"
if (-not (Test-Path $bunExe)) {
  $cmdBun = Get-Command bun.exe -ErrorAction SilentlyContinue
  if ($cmdBun) { $bunExe = $cmdBun.Source } else { $bunExe = "bun" }
}

if ($Background) {
  # WMI process creation does NOT inherit this shell's environment, so proxy
  # variables (or their explicit clearing) are embedded in the cmd line itself.
  $envPart = ''
  if ($Proxy) {
    $no = 'localhost,127.0.0.1,::1,192.168.1.1'
    $envPart = 'set "HTTP_PROXY=' + $Proxy + '" && set "HTTPS_PROXY=' + $Proxy + '" && set "ALL_PROXY=' + $Proxy + '" && set "NO_PROXY=' + $no + '" && ' +
               'set "http_proxy=' + $Proxy + '" && set "https_proxy=' + $Proxy + '" && set "all_proxy=' + $Proxy + '" && set "no_proxy=' + $no + '" && '
  } elseif ($Clean) {
    $envPart = 'set "HTTP_PROXY=" && set "HTTPS_PROXY=" && set "ALL_PROXY=" && set "NO_PROXY=" && ' +
               'set "http_proxy=" && set "https_proxy=" && set "all_proxy=" && set "no_proxy=" && '
  }
  $cmdLine = "cmd.exe /c cd /d `"$PSScriptRoot`" && set DASHBOARD_PORT=$Port && $envPart`"$bunExe`" run src/server.ts >> dashboard.log 2>> dashboard-err.log"
  Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
    CommandLine = $cmdLine
    CurrentDirectory = $PSScriptRoot
  } | Out-Null
  Write-Host "Dashboard starting detached on http://localhost:$Port"
  exit 0
}

bun run src/server.ts
