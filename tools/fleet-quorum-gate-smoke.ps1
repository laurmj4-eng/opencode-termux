$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot
$repo = Split-Path -Parent $root

$checks = @(
    @{ n = 1; label = 'node --check plugin/fleet-quorum-gate.js'; file = (Join-Path $repo 'plugin/fleet-quorum-gate.js'); kind = 'node-check' },
    @{ n = 2; label = 'node --check tools/test-fleet-quorum-gate.mjs'; file = (Join-Path $root 'test-fleet-quorum-gate.mjs'); kind = 'node-check' },
    @{ n = 3; label = 'node tools/test-fleet-quorum-gate.mjs'; file = (Join-Path $root 'test-fleet-quorum-gate.mjs'); kind = 'node-run' },
    @{ n = 4; label = 'npx -y json5 persona/opencode.default.jsonc'; file = (Join-Path $repo 'persona/opencode.default.jsonc'); kind = 'npx-json5' }
)

foreach ($c in $checks) {
    Write-Host "STEP $($c.n): $($c.label)"
    if (-not (Test-Path -LiteralPath $c.file)) {
        Write-Host "MISSING: $($c.file)"
        Write-Host "SMOKE_FAIL step=$($c.n)"
        exit 1
    }

    switch ($c.kind) {
        'node-check' {
            & node --check $c.file
            $code = $LASTEXITCODE
        }
        'node-run' {
            & node $c.file
            $code = $LASTEXITCODE
        }
        'npx-json5' {
            & npx -y json5 $c.file > $null
            $code = $LASTEXITCODE
        }
        default {
            $code = 1
        }
    }

    Write-Host "EXIT $($c.n): $code"
    if ($code -ne 0) {
        Write-Host "SMOKE_FAIL step=$($c.n)"
        exit 1
    }
}

Write-Host 'SMOKE_PASS'
exit 0
