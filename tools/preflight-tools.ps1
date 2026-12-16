# preflight-tools.ps1 - read-only preflight check for host + WSL Ubuntu toolchain.
# Checks: host (node, npm, bun, opencode, rg, git, nuclei, subfinder, httpx),
# WSL Ubuntu (python3, nmap, ffuf, gobuster, sqlmap, nikto, whatweb, john),
# and the 7 hacker MCP entry points referenced in persona/opencode.hacker.jsonc.
# Exit 0 if critical tools (node, opencode, rg, python3) are present; exit 1 otherwise.

$ErrorActionPreference = 'Continue'
$TimeoutMs = 15000
$results = New-Object System.Collections.Generic.List[object]

function Add-Result([string]$Scope, [string]$Tool, [string]$Status, [string]$Detail) {
    $results.Add([pscustomobject]@{ Scope = $Scope; Tool = $Tool; Status = $Status; Detail = $Detail })
}

function Test-HostTool([string]$Tool) {
    $cmd = Get-Command $Tool -ErrorAction SilentlyContinue
    if ($cmd) { Add-Result 'host' $Tool 'OK' $cmd.Source } else { Add-Result 'host' $Tool 'MISSING' '' }
}

function Test-WslTool([string]$Tool) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'wsl.exe'
    $psi.Arguments = '-d Ubuntu -e bash -lc "command -v ' + $Tool + '"'
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    try {
        $p = [System.Diagnostics.Process]::Start($psi)
        if (-not $p.WaitForExit($TimeoutMs)) {
            try { $p.Kill() } catch {}
            Add-Result 'wsl' $Tool 'MISSING' 'timeout>15s'
            return
        }
        $out = $p.StandardOutput.ReadToEnd().Trim()
        if ($p.ExitCode -eq 0 -and $out) { Add-Result 'wsl' $Tool 'OK' $out } else { Add-Result 'wsl' $Tool 'MISSING' '' }
    } catch {
        Add-Result 'wsl' $Tool 'MISSING' ('error: ' + $_.Exception.Message)
    }
}

function Test-McpEntry([string]$Name, [string]$Path) {
    if (Test-Path -LiteralPath $Path) { Add-Result 'mcp' $Name 'OK' $Path } else { Add-Result 'mcp' $Name 'MISSING' $Path }
}

# Warm up WSL so the first per-check call does not pay the boot cost (not a check)
try { wsl.exe -d Ubuntu -e bash -lc "true" | Out-Null } catch {}

# Host tools
foreach ($t in 'node','npm','bun','opencode','rg','git','nuclei','subfinder','httpx') { Test-HostTool $t }

# WSL Ubuntu tools
foreach ($t in 'python3','nmap','ffuf','gobuster','sqlmap','nikto','whatweb','john') { Test-WslTool $t }

# Hacker MCP command binaries (entry points from persona/opencode.hacker.jsonc)
$mcpRoot = 'C:\Users\emili\AppData\Roaming\npm\node_modules'
$mcp = @{
    'cve-mcp'                = "$mcpRoot\cve-mcp\dist\index.js"
    'darknet-mcp-server'     = "$mcpRoot\darknet-mcp-server\dist\index.js"
    'dns-security-mcp'       = "$mcpRoot\dns-security-mcp\dist\index.js"
    'osint-mcp-server'       = "$mcpRoot\osint-mcp-server\dist\index.js"
    'supply-chain-mcp-server'= "$mcpRoot\supply-chain-mcp-server\dist\index.js"
    'operant-mcp'            = "$mcpRoot\operant-mcp\dist\index.js"
    'hackbrowser'            = "$mcpRoot\@iflow-mcp\badchars-hackbrowser-mcp\dist\src\index.js"
}
foreach ($k in $mcp.Keys) { Test-McpEntry $k $mcp[$k] }

# Table
$fmt = '{0,-6} {1,-24} {2,-8} {3}'
Write-Output ($fmt -f 'SCOPE','TOOL','STATUS','DETAIL')
Write-Output ($fmt -f '-----','----','------','------')
foreach ($r in $results) { Write-Output ($fmt -f $r.Scope, $r.Tool, $r.Status, $r.Detail) }

$ok = ($results | Where-Object Status -eq 'OK').Count
$missing = ($results | Where-Object Status -eq 'MISSING').Count
Write-Output ''
Write-Output ("SUMMARY: total={0} ok={1} missing={2}" -f $results.Count, $ok, $missing)
$missingList = ($results | Where-Object Status -eq 'MISSING' | ForEach-Object { $_.Tool }) -join ', '
if ($missingList) { Write-Output ("MISSING: {0}" -f $missingList) }

# Critical: node, opencode, rg (host) + python3 (wsl)
$critical = 'node','opencode','rg','python3'
$critMissing = @()
foreach ($c in $critical) {
    $r = $results | Where-Object Tool -eq $c | Select-Object -First 1
    if (-not $r -or $r.Status -ne 'OK') { $critMissing += $c }
}
if ($critMissing.Count -gt 0) {
    Write-Output ("CRITICAL MISSING: {0}" -f ($critMissing -join ', '))
    exit 1
}
Write-Output 'CRITICAL: all present (node, opencode, rg, python3)'
exit 0
