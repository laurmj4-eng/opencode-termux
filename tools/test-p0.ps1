# P0 aggregate gate: watchdog safety, boss-report, report v2 audit, model health.
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
Push-Location -LiteralPath $root
try {
    $tests = @(
        @{ Name = 'watchdog-safety'; Path = 'tools\test-watchdog-safety.ps1' },
        @{ Name = 'boss-report';     Path = 'tools\test-boss-report.ps1' },
        @{ Name = 'audit-v2';        Path = 'tools\test-audit-v2.ps1' },
        @{ Name = 'model-health';    Path = 'tools\test-model-health.ps1' }
    )
    $fail = 0
    $ran = 0
    foreach ($t in $tests) {
        if (-not (Test-Path -LiteralPath $t.Path)) {
            Write-Output "SKIP $($t.Name) missing $($t.Path)"
            continue
        }
        $ran++
        & powershell -NoProfile -ExecutionPolicy Bypass -File $t.Path
        $code = $LASTEXITCODE
        if ($code -ne 0) {
            $fail++
            Write-Output "FAIL $($t.Name) exit=$code"
        } else {
            Write-Output "PASS $($t.Name)"
        }
    }
    Write-Output "P0_RESULT ran=$ran failures=$fail"
    if ($fail -gt 0) { exit 1 }
    exit 0
} finally {
    Pop-Location
}
