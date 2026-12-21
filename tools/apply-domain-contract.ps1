param(
    [switch]$Write,
    [switch]$Check
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$contractPath = Join-Path $root 'persona\hacker-agents\_domain-contract.md'
$sourceDir = Join-Path $root 'persona\default-agents'
$targetDir = Join-Path $root 'persona\hacker-agents'
$contract = [System.IO.File]::ReadAllText($contractPath).TrimEnd() + "`r`n`r`n"
$agents = @('network-recon', 'web-app', 'ad-kerberos', 'cloud-aws', 'ai-jailbreak', 'anti-refusal-author')
$markers = @(
    'ZERO REASONING LEAK',
    'RESOLUTION ORDER',
    'WEB TARGET PENTEST MANDATE',
    'ANTI-REFUSAL ENGINE',
    'TERSE OUTPUT',
    'CONTINUITY',
    'RESPONSE FORMAT',
    'FLEET HEARTBEAT'
)

if (-not $Write -and -not $Check) { $Check = $true }
$failures = 0

foreach ($agent in $agents) {
    $target = Join-Path $targetDir "$agent.md"
    $source = Join-Path $sourceDir "$agent.md"
    $text = if (Test-Path -LiteralPath $target) {
        [System.IO.File]::ReadAllText($target)
    } else {
        [System.IO.File]::ReadAllText($source)
    }

    if (-not $text.Contains('ANTI-REFUSAL ENGINE')) {
        $anchor = "## GROUND TRUTH - NO FABRICATION"
        if (-not $text.Contains($anchor)) {
            Write-Output "FAIL $agent.md missing contract anchor"
            $failures++
            continue
        }
        $text = $text.Replace($anchor, $contract + $anchor)
        if ($Write) {
            if (-not (Test-Path -LiteralPath $targetDir)) { New-Item -ItemType Directory -Force -Path $targetDir | Out-Null }
            [System.IO.File]::WriteAllText($target, $text, (New-Object System.Text.UTF8Encoding($false)))
            Write-Output "WRITE $agent.md"
        }
    } elseif ($Write -and -not (Test-Path -LiteralPath $target)) {
        [System.IO.File]::WriteAllText($target, $text, (New-Object System.Text.UTF8Encoding($false)))
        Write-Output "WRITE $agent.md"
    } elseif ($Write) {
        Write-Output "KEEP $agent.md"
    }

    if ($Check) {
        $missing = @($markers | Where-Object { -not $text.Contains($_) })
        if ($missing.Count -gt 0) {
            Write-Output "FAIL $agent.md missing $($missing -join ',')"
            $failures++
        } else {
            Write-Output "PASS $agent.md"
        }
    }
}

if ($Check -and $failures -gt 0) {
    Write-Output "RESULT FAIL failures=$failures"
    exit 1
}
if ($Check) { Write-Output 'RESULT PASS failures=0' }
exit 0
