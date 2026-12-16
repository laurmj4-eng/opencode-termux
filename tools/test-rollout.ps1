$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$failures = 0
$checks = 0

function Assert-True([bool]$condition, [string]$name) {
    $script:checks++
    if ($condition) { Write-Output "PASS $name" }
    else { Write-Output "FAIL $name"; $script:failures++ }
}

function Invoke-Native([string]$name, [string]$file, [string[]]$arguments, [string]$pattern) {
    $output = & $file @arguments 2>&1
    $exit = $LASTEXITCODE
    $text = $output -join "`n"
    $ok = ($exit -eq 0) -and ($text -match $pattern)
    Assert-True $ok $name
    if (-not $ok) {
        Write-Output "  exit=$exit pattern=$pattern"
        $text -split "`n" | Select-Object -Last 12 | ForEach-Object { "  $_" }
    }
}

Invoke-Native 'fleet contract' 'node' @('tools/test-fleet.mjs') '\d+/\d+ PASSED'
Invoke-Native 'watchdog fixture' 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'tools/test-watchdog.ps1') 'RESULT PASS'
Invoke-Native 'progress watchdog fixture' 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'tools/test-fleet-progress-watchdog.ps1') 'RESULT PASS'
Invoke-Native 'audit fixture' 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'tools/test-audit-gate.ps1') 'RESULT PASS'
Invoke-Native 'prompt generator' 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'tools/build-prompts.ps1', '-Check') 'RESULT PASS'
Invoke-Native 'domain contract' 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'tools/apply-domain-contract.ps1', '-Check') 'RESULT PASS'
Invoke-Native 'routing matrix' 'node' @('tools/validate-matrix.mjs') 'RESULT PASS'
# DryRun performs the persona swap. Run default first, hacker last so the repo is
# left in the hacker state with .opencode/agent restored.
Invoke-Native 'default launcher' 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'opencode.ps1', '-Persona', 'default', '-DryRun') 'boss agent\s+:\s+web-lead'
Invoke-Native 'hacker launcher' 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'opencode.ps1', '-Persona', 'hacker', '-DryRun') 'quorum >=4\s+:\s+True'
Invoke-Native 'hacker MCP selection' 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'opencode.ps1', '-Persona', 'hacker', '-MCPOnly', 'cve-mcp', '-DryRun') 'hacker MCPs\s+:\s+selected for next launch: cve-mcp'

$hackerConfig = Get-Content -LiteralPath (Join-Path $root 'persona\opencode.hacker.jsonc') -Raw
$defaultConfig = Get-Content -LiteralPath (Join-Path $root 'persona\opencode.default.jsonc') -Raw
$hackerRefs = ([regex]::Matches($hackerConfig, 'persona/hacker-agents/')).Count
$defaultRefs = ([regex]::Matches($defaultConfig, 'persona/default-agents/')).Count
Assert-True ($hackerRefs -ge 14) "hacker overlay prompt refs=$hackerRefs"
Assert-True ($defaultRefs -ge 14) "default overlay prompt refs=$defaultRefs"
Assert-True (-not ($hackerConfig -match 'persona/default-agents/')) 'hacker overlay has no default prompt refs'
Assert-True (-not ($defaultConfig -match 'persona/hacker-agents/')) 'default overlay has no hacker prompt refs'

$promptNames = @(
    'big-pickle-ops', 'beam-ops', 'hy4-flash-ops', 'flint-40b-ops', 'mimo-v2-6-flash-ops',
    'nemotron-3-5-super-vl-ops', 'nemotron-3-5-lightning-ops',
    'iceman-ops', 'inkling-2-small-ops', 'muse-ember-1-1-ops', 'network-recon', 'web-app',
    'ad-kerberos', 'cloud-aws', 'seaglass-ops', 'tinsel-alpha-ops', 'subq-savant-1-4-ops'
)
foreach ($name in $promptNames) {
    $hackerPrompt = Join-Path $root "persona\hacker-agents\$name.md"
    $defaultPrompt = Join-Path $root "persona\default-agents\$name.md"
    Assert-True ((Test-Path -LiteralPath $hackerPrompt) -and (Test-Path -LiteralPath $defaultPrompt)) "prompt pair $name"
}

if ($failures -gt 0) {
    Write-Output "RESULT FAIL failures=$failures checks=$checks"
    exit 1
}
Write-Output "RESULT PASS failures=0 checks=$checks"
exit 0
