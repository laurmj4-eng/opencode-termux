<#
.SYNOPSIS
  End-to-end smoke test for the MCP hotplug controller and plugin.

.DESCRIPTION
  Verifies:
    1. plugin/mcp-hotplug.js parses
    2. plugin/mcp-hotplug.js unit tests pass (mock client)
    3. tools/mcp-hotplug.ps1 -List reaches the running opencode server
    4. -Enable forma reaches connected without restarting opencode
    5. -Status forma reports connected
    6. -Disable forma restores disabled

  The live steps use `forma` because it is a small local MCP server. The
  finally block disables it if an assertion fails mid-test.
#>
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$controller = Join-Path $PSScriptRoot 'mcp-hotplug.ps1'
$plugin = Join-Path $repo 'plugin\mcp-hotplug.js'
$unit = Join-Path $PSScriptRoot 'test-mcp-hotplug.mjs'

function Run-Native([string]$Exe, [string[]]$CommandArgs) {
    $out = & $Exe @CommandArgs 2>&1
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        throw "$Exe $($CommandArgs -join ' ') failed with exit $code`n$out"
    }
    return $out
}

function Run-Controller([string[]]$ControllerArgs) {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $controller @ControllerArgs 2>&1
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        throw "mcp-hotplug.ps1 $($ControllerArgs -join ' ') failed with exit $code`n$out"
    }
    return $out
}

$enabled = $false
try {
    Write-Host 'STEP 1: node --check plugin/mcp-hotplug.js'
    Run-Native 'node' @('--check', $plugin) | Out-Null
    Write-Host 'STEP 2: node tools/test-mcp-hotplug.mjs'
    Run-Native 'node' @($unit) | Out-Null
    Write-Host 'STEP 3: tools/mcp-hotplug.ps1 -List'
    Run-Controller @('-List') | Out-Null

    Write-Host 'STEP 4: tools/mcp-hotplug.ps1 -Enable forma -Json'
    $enableRaw = Run-Controller @('-Enable', 'forma', '-Json')
    $enable = ($enableRaw -join "`n") | ConvertFrom-Json
    if (-not $enable.ok -or $enable.after -ne 'connected') {
        throw "enable did not reach connected: $enableRaw"
    }
    $enabled = $true

    # Guard against a transient connected status: the MCP process must still be
    # connected after the add/connect calls settle.
    Start-Sleep -Seconds 2

    Write-Host 'STEP 5: tools/mcp-hotplug.ps1 -Status forma -Json'
    $statusRaw = Run-Controller @('-Status', 'forma', '-Json')
    $status = ($statusRaw -join "`n") | ConvertFrom-Json
    if ($status.status -ne 'connected') {
        throw "status did not report connected: $statusRaw"
    }

    Write-Host 'STEP 6: tools/mcp-hotplug.ps1 -Disable forma -Json'
    $disableRaw = Run-Controller @('-Disable', 'forma', '-Json')
    $disable = ($disableRaw -join "`n") | ConvertFrom-Json
    if (-not $disable.ok -or $disable.after -ne 'disabled') {
        throw "disable did not reach disabled: $disableRaw"
    }
    $enabled = $false

    Write-Host 'MCP_HOTPLUG_SMOKE_PASS'
    exit 0
} finally {
    if ($enabled) {
        try {
            & powershell -NoProfile -ExecutionPolicy Bypass -File $controller -Disable forma -Json 2>&1 | Out-Null
        } catch {
            Write-Warning "cleanup failed: $($_.Exception.Message)"
        }
    }
}
