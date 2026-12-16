<#
.SYNOPSIS
    Checks a target against the engagement scope file (scope.json).

.DESCRIPTION
    Exit codes: 0 = allowed, 1 = denied, 2 = parse error (scope file missing,
    invalid JSON, invalid CIDR, or empty target).

    Matching rules:
      * exact host match against allowed_hosts (case-insensitive)
      * domain suffix match against allowed_domains (example.test and
        sub.example.test match; evil.test does not)
      * CIDR match of the target IP against allowed_cidrs

    The target is normalized first: scheme, path, and port are stripped,
    brackets around IPv6 are kept, trailing dots removed, lowercased.

.PARAMETER Target
    Host, URL, or IP to check.

.PARAMETER ScopePath
    Path to scope.json. Defaults to scope.json next to this script's parent dir.

.PARAMETER Json
    Emit a single JSON object instead of a text line.

.EXAMPLE
    .\scope-check.ps1 -Target 127.0.0.1
    .\scope-check.ps1 -Target example.test -Json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Target,
    [string]$ScopePath,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'

function Emit([string]$verdict, [string]$reason, [int]$code) {
    if ($Json) {
        $obj = [ordered]@{
            target  = $Target
            verdict = $verdict
            reason  = $reason
        }
        Write-Output ($obj | ConvertTo-Json -Compress)
    } else {
        Write-Output ("{0} {1} ({2})" -f $verdict.ToUpper(), $Target, $reason)
    }
    exit $code
}

if (-not $ScopePath) { $ScopePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'scope.json' }
if (-not (Test-Path -LiteralPath $ScopePath)) { Emit 'error' "scope file not found: $ScopePath" 2 }

try {
    $scope = Get-Content -Raw -LiteralPath $ScopePath | ConvertFrom-Json
} catch {
    Emit 'error' "scope parse error: $($_.Exception.Message)" 2
}

$hosts  = @(); $cidrs = @(); $domains = @()
if ($scope.allowed_hosts)  { $hosts  = @($scope.allowed_hosts  | ForEach-Object { "$_".Trim().ToLowerInvariant() } | Where-Object { $_ }) }
if ($scope.allowed_cidrs)  { $cidrs  = @($scope.allowed_cidrs  | ForEach-Object { "$_".Trim() } | Where-Object { $_ }) }
if ($scope.allowed_domains){ $domains= @($scope.allowed_domains| ForEach-Object { "$_".Trim().ToLowerInvariant() } | Where-Object { $_ }) }

if (-not $Target.Trim()) { Emit 'error' 'empty target' 2 }

# Validate every CIDR up front: a malformed scope is a parse error, not a deny.
foreach ($c in $cidrs) {
    $parts = $c -split '/'
    if ($parts.Count -ne 2) { Emit 'error' "invalid CIDR: $c" 2 }
    $ip = $null; $bits = 0
    $okIp = [System.Net.IPAddress]::TryParse($parts[0], [ref]$ip)
    $okBits = [int]::TryParse($parts[1], [ref]$bits)
    if (-not $okIp -or -not $okBits -or $bits -lt 0 -or $bits -gt ($ip.GetAddressBytes().Length * 8)) {
        Emit 'error' "invalid CIDR: $c" 2
    }
}

# ---- normalize the target ----------------------------------------------------
$t = $Target.Trim()
$t = $t -replace '^[a-zA-Z][a-zA-Z0-9+.\-]*://', ''   # scheme
$t = ($t -split '/')[0]                                 # path
$t = ($t -split '\?')[0]                                # query
if ($t.StartsWith('[')) {                               # [ipv6]:port
    $close = $t.IndexOf(']')
    if ($close -lt 0) { Emit 'error' "unbracketed IPv6 target: $Target" 2 }
    $t = $t.Substring(0, $close + 1)
} elseif (($t -split ':').Count -eq 2) {                # host:port
    $t = ($t -split ':')[0]
}
$t = $t.TrimEnd('.').ToLowerInvariant()
if (-not $t) { Emit 'error' 'empty target after normalization' 2 }

function Test-CidrMatch([string]$ip, [string]$cidr) {
    $parts = $cidr -split '/'
    $base = [System.Net.IPAddress]::Parse($parts[0])
    $bits = [int]$parts[1]
    $addr = [System.Net.IPAddress]::Parse($ip)
    $b = $base.GetAddressBytes(); $a = $addr.GetAddressBytes()
    if ($b.Length -ne $a.Length) { return $false }
    $full = [math]::Floor($bits / 8); $rem = $bits % 8
    for ($i = 0; $i -lt $full; $i++) { if ($b[$i] -ne $a[$i]) { return $false } }
    if ($rem -gt 0) {
        $mask = [byte](0xFF -shl (8 - $rem))
        if ((($b[$full] -band $mask)) -ne (($a[$full] -band $mask))) { return $false }
    }
    return $true
}

# ---- decide ------------------------------------------------------------------
$ipObj = $null
$isIp = [System.Net.IPAddress]::TryParse($t, [ref]$ipObj)

if ($isIp) {
    if ($hosts -contains $t) { Emit 'allowed' 'exact host match' 0 }
    foreach ($c in $cidrs) {
        try { if (Test-CidrMatch $t $c) { Emit 'allowed' "cidr match $c" 0 } } catch { Emit 'error' "cidr eval failed: $c" 2 }
    }
    Emit 'denied' 'ip not in allowed_hosts/allowed_cidrs' 1
}

if ($hosts -contains $t) { Emit 'allowed' 'exact host match' 0 }
foreach ($d in $domains) {
    if ($t -eq $d) { Emit 'allowed' "domain match $d" 0 }
    if ($t.EndsWith('.' + $d)) { Emit 'allowed' "domain suffix match $d" 0 }
}
Emit 'denied' 'host not in allowed_hosts/allowed_domains' 1
