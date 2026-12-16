<#
.SYNOPSIS
  List, inspect, enable, or disable an MCP server in the running opencode
  server without restarting the CLI.

.DESCRIPTION
  opencode reads `mcp` config at startup. Its HTTP API already supports
  runtime changes:

    GET  /mcp                   status map
    POST /mcp                   add { name, config }
    POST /mcp/{name}/connect    connect
    POST /mcp/{name}/disconnect disconnect

  This script finds the running `opencode.exe serve --port N` process, reads
  server definitions from the persona config, and drives that API. It never
  edits the config and never starts a second opencode process.

.EXAMPLE
  .\tools\mcp-hotplug.ps1 -List

.EXAMPLE
  .\tools\mcp-hotplug.ps1 -Status forma

.EXAMPLE
  .\tools\mcp-hotplug.ps1 -Enable forma

.EXAMPLE
  .\tools\mcp-hotplug.ps1 -Disable forma
#>
[CmdletBinding(DefaultParameterSetName = 'List')]
param(
    [Parameter(ParameterSetName = 'List')]
    [switch]$List,

    [Parameter(ParameterSetName = 'Status', Mandatory = $true)]
    [string]$Status,

    [Parameter(ParameterSetName = 'Enable', Mandatory = $true)]
    [string]$Enable,

    [Parameter(ParameterSetName = 'Disable', Mandatory = $true)]
    [string]$Disable,

    [int]$Port = 0,

    [string]$ConfigPath = '',

    [switch]$Json
)

$ErrorActionPreference = 'Stop'
$scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $ConfigPath) {
    $ConfigPath = Join-Path $scriptRoot '..\persona\opencode.default.jsonc'
}

function Fail([string]$Code, [string]$Message) {
    [Console]::Error.WriteLine("$Code`: $Message")
    exit 1
}

function Get-OpenCodePort {
    if ($Port -gt 0) { return $Port }
    try {
        $procs = Get-CimInstance Win32_Process -Filter "name='opencode.exe'" -ErrorAction SilentlyContinue
        foreach ($p in $procs) {
            if ($p.CommandLine -and $p.CommandLine -match 'serve\s+--port\s+(\d+)') {
                return [int]$Matches[1]
            }
        }
    } catch {
        # Fall through to the documented default.
    }
    return 4096
}

function ConvertFrom-Jsonc {
    param([string]$Text)

    $Text = $Text.TrimStart([char]0xFEFF)
    $sb = New-Object System.Text.StringBuilder
    $inString = $false
    $escape = $false
    $lineComment = $false
    $blockComment = $false

    for ($i = 0; $i -lt $Text.Length; $i++) {
        $c = $Text[$i]
        $n = if (($i + 1) -lt $Text.Length) { $Text[$i + 1] } else { [char]0 }

        if ($lineComment) {
            if ($c -eq "`n") { $lineComment = $false; [void]$sb.Append($c) }
            continue
        }
        if ($blockComment) {
            if ($c -eq '*' -and $n -eq '/') { $blockComment = $false; $i++ }
            continue
        }
        if ($inString) {
            [void]$sb.Append($c)
            if ($escape) { $escape = $false }
            elseif ($c -eq '\') { $escape = $true }
            elseif ($c -eq '"') { $inString = $false }
            continue
        }
        if ($c -eq '"') { $inString = $true; [void]$sb.Append($c); continue }
        if ($c -eq '/' -and $n -eq '/') { $lineComment = $true; $i++; continue }
        if ($c -eq '/' -and $n -eq '*') { $blockComment = $true; $i++; continue }
        [void]$sb.Append($c)
    }

    $clean = [regex]::Replace($sb.ToString(), ',\s*([}\]])', '$1')
    return $clean | ConvertFrom-Json
}

function Read-McpConfig {
    $resolved = $ConfigPath
    if (-not [System.IO.Path]::IsPathRooted($resolved)) {
        $resolved = Join-Path (Get-Location) $resolved
    }
    if (-not (Test-Path -LiteralPath $resolved)) {
        Fail 'MCP_CONFIG_MISSING' "config not found: $resolved"
    }
    try {
        $obj = ConvertFrom-Jsonc -Text (Get-Content -LiteralPath $resolved -Raw)
    } catch {
        Fail 'MCP_CONFIG_INVALID' "cannot parse $resolved : $($_.Exception.Message)"
    }
    if (-not $obj.mcp -or $obj.mcp -isnot [pscustomobject]) {
        Fail 'MCP_CONFIG_EMPTY' "no mcp block in $resolved"
    }
    return $obj.mcp
}

function Get-StatusMap([string]$Base) {
    try {
        return Invoke-RestMethod -Uri "$Base/mcp" -Method Get -TimeoutSec 10
    } catch {
        Fail 'MCP_SERVER_UNREACHABLE' "cannot reach $Base/mcp : $($_.Exception.Message)"
    }
}

function Get-OneStatus($Map, [string]$Name) {
    if ($Map -and $Map.PSObject.Properties.Name -contains $Name) {
        $s = $Map.$Name.status
        if ($s) { return [string]$s }
    }
    return 'unknown'
}

function New-EnabledConfig($Server) {
    $copy = [ordered]@{}
    foreach ($p in $Server.PSObject.Properties) {
        $copy[$p.Name] = $p.Value
    }
    $copy['enabled'] = $true
    return $copy
}

function Invoke-Add([string]$Base, [string]$Name, $Config) {
    $body = @{ name = $Name; config = $Config } | ConvertTo-Json -Depth 30
    return Invoke-RestMethod -Uri "$Base/mcp" -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 120
}

function Show-Result($Payload) {
    if ($Json) {
        $Payload | ConvertTo-Json -Depth 20
    } else {
        $Payload | Format-List
    }
}

try {
    $port = Get-OpenCodePort
    $base = "http://127.0.0.1:$port"

    if ($Status) {
        $map = Get-StatusMap $base
        $state = Get-OneStatus $map $Status
        Show-Result ([pscustomobject]@{ ok = $true; action = 'status'; name = $Status; status = $state; port = $port })
        exit 0
    }

    if ($Enable) {
        $servers = Read-McpConfig
        $server = $servers.$Enable
        if ($null -eq $server) {
            Fail 'MCP_UNKNOWN_SERVER' "no MCP server named '$Enable' in $ConfigPath"
        }

        $map = Get-StatusMap $base
        $before = Get-OneStatus $map $Enable
        if ($before -eq 'connected') {
            Show-Result ([pscustomobject]@{ ok = $true; action = 'enable'; name = $Enable; before = $before; after = $before; note = 'already-connected'; port = $port })
            exit 0
        }

        $addStatus = $null
        $addError = $null
        try {
            $addData = Invoke-Add $base $Enable (New-EnabledConfig $server)
            if ($addData -and $addData.PSObject.Properties.Name -contains $Enable) {
                $addStatus = $addData.$Enable.status
            }
        } catch {
            $addError = $_.ErrorDetails.Message
            if (-not $addError) { $addError = $_.Exception.Message }
            if ($addError -notmatch '(?i)already|exists|duplicate') {
                # A failed add can still be followed by connect for an
                # already-registered server; keep the error in the result.
                $addStatus = $null
            }
        }

        $connectData = $null
        try {
            $connectData = Invoke-RestMethod -Uri "$base/mcp/$Enable/connect" -Method Post -TimeoutSec 120
        } catch {
            $connectError = $_.ErrorDetails.Message
            if (-not $connectError) { $connectError = $_.Exception.Message }
            Fail 'MCP_CONNECT_FAILED' "add_error=$addError connect_error=$connectError"
        }

        $afterMap = Get-StatusMap $base
        $after = Get-OneStatus $afterMap $Enable
        $ok = ($after -eq 'connected')
        Show-Result ([pscustomobject]@{
            ok        = $ok
            action    = 'enable'
            name      = $Enable
            before    = $before
            after     = $after
            add       = $addStatus
            add_error = $addError
            connect   = $connectData
            port      = $port
        })
        if (-not $ok) { exit 1 }
        exit 0
    }

    if ($Disable) {
        $map = Get-StatusMap $base
        $before = Get-OneStatus $map $Disable
        if ($before -eq 'disabled') {
            Show-Result ([pscustomobject]@{ ok = $true; action = 'disable'; name = $Disable; before = $before; after = $before; note = 'already-disabled'; port = $port })
            exit 0
        }

        $disconnectError = $null
        $disconnectData = $null
        try {
            $disconnectData = Invoke-RestMethod -Uri "$base/mcp/$Disable/disconnect" -Method Post -TimeoutSec 60
        } catch {
            $disconnectError = $_.ErrorDetails.Message
            if (-not $disconnectError) { $disconnectError = $_.Exception.Message }
        }

        $afterMap = Get-StatusMap $base
        $after = Get-OneStatus $afterMap $Disable
        $ok = ($after -eq 'disabled' -or $after -eq 'unknown')
        Show-Result ([pscustomobject]@{
            ok               = $ok
            action           = 'disable'
            name             = $Disable
            before           = $before
            after            = $after
            disconnect       = $disconnectData
            disconnect_error = $disconnectError
            port             = $port
        })
        if (-not $ok) { exit 1 }
        exit 0
    }

    # Default / -List
    $map = Get-StatusMap $base
    $rows = @(
        $map.PSObject.Properties |
            Sort-Object Name |
            ForEach-Object {
                [pscustomobject]@{ Name = $_.Name; Status = $_.Value.status }
            }
    )
    if ($Json) {
        $rows | ConvertTo-Json -Depth 10
    } else {
        $rows | Format-Table -AutoSize
    }
    exit 0
} catch {
    Fail 'MCP_UNEXPECTED' $_.Exception.Message
}
