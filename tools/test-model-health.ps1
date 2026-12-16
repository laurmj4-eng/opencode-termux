[CmdletBinding()]
param(
    [string]$Dir = ''
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$modelsScript = Join-Path $PSScriptRoot 'fleet-models.ps1'
$jobScript = Join-Path $PSScriptRoot 'fleet-job.ps1'
$fallbackScript = Join-Path $PSScriptRoot 'fleet-fallback.ps1'

$createdTemp = $false
if (-not $Dir) {
    $Dir = Join-Path ([IO.Path]::GetTempPath()) ('model-health-' + [guid]::NewGuid().ToString('N'))
    $createdTemp = $true
}
$Dir = [IO.Path]::GetFullPath($Dir)
if (-not (Test-Path -LiteralPath $Dir)) {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
}
$registry = Join-Path $Dir 'models.json'

$script:pass = 0
$script:fail = 0

function Check([string]$name, [bool]$ok, [string]$detail) {
    if ($ok) {
        Write-Output ('PASS ' + $name)
        $script:pass++
    } else {
        Write-Output ('FAIL ' + $name + ' :: ' + $detail)
        $script:fail++
    }
}

function Run-PS([string]$script, [string[]]$params) {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $script @params 2>&1
    $code = $LASTEXITCODE
    return @{ code = $code; text = ($out -join "`n") }
}

try {
    # Unknown models are available by default.
    $r = Run-PS $modelsScript @('-Registry', $registry, '-Get', 'opencode/unknown-model')
    Check 'unknown-is-available' ($r.code -eq 0) $r.text

    # -List prints the registry.
    $r = Run-PS $modelsScript @('-Registry', $registry, '-List')
    Check 'list-registry' ($r.code -eq 0 -and $r.text -match '"models"') $r.text

    # Case 1: cool a model, -Get blocks it, fleet-job refuses with MODEL_COOLED.
    $r = Run-PS $modelsScript @('-Registry', $registry, '-Set', 'opencode/demo-model', '-Status', 'cooled', '-CooldownMinutes', '30', '-Reason', 'unit-test cooldown')
    Check 'set-cooled' ($r.code -eq 0) $r.text

    $r = Run-PS $modelsScript @('-Registry', $registry, '-Get', 'opencode/demo-model')
    Check 'cooled-get-blocks' ($r.code -eq 1) $r.text

    $r = Run-PS $jobScript @('-TaskId', 'mh-job-1', '-Target', 't', '-Slice', 's', '-Model', 'opencode/demo-model', '-Dir', $Dir, '-Registry', $registry, '-Quiet')
    Check 'job-refuses-cooled' ($r.code -eq 1 -and $r.text -match 'MODEL_COOLED') ("code=$($r.code) text=$($r.text)")

    # -Force overrides the cooled gate and still writes meta.
    $r = Run-PS $jobScript @('-TaskId', 'mh-job-1', '-Target', 't', '-Slice', 's', '-Model', 'opencode/demo-model', '-Dir', $Dir, '-Registry', $registry, '-Quiet', '-Force')
    Check 'job-force-overrides' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")

    # Case 2: fallback skips the cooled hop and picks the next available one.
    $r = Run-PS $jobScript @('-TaskId', 'mh-fb-1', '-Target', 't', '-Slice', 's', '-Model', 'opencode/ok-model', '-FallbackChain', 'wA/opencode/demo-model,wB/opencode/ok-model', '-Dir', $Dir, '-Registry', $registry, '-Quiet')
    Check 'meta-with-chain' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $progress = Join-Path $Dir 'mh-fb-1.progress'

    $r = Run-PS $fallbackScript @('-TaskId', 'mh-fb-1', '-Progress', $progress, '-Dir', $Dir, '-Registry', $registry, '-Attempt', '1', '-DryRun')
    Check 'fallback-skips-cooled' ($r.code -eq 0 -and $r.text -match 'worker=wB' -and $r.text -match 'model=opencode/ok-model' -and $r.text -notmatch 'worker=wA') ("code=$($r.code) text=$($r.text)")

    # Case 3: every hop cooled -> [BLOCKED] models exhausted.
    $r = Run-PS $modelsScript @('-Registry', $registry, '-Set', 'opencode/ok-model', '-Status', 'cooled', '-CooldownMinutes', '30', '-Reason', 'unit-test cooldown')
    Check 'set-second-cooled' ($r.code -eq 0) $r.text

    $r = Run-PS $fallbackScript @('-TaskId', 'mh-fb-1', '-Progress', $progress, '-Dir', $Dir, '-Registry', $registry, '-Attempt', '1', '-DryRun')
    Check 'all-cooled-blocked' ($r.code -eq 1 -and $r.text -match '\[BLOCKED\] models exhausted') ("code=$($r.code) text=$($r.text)")

    # Case 4: an expired cooldown restores availability.
    $r = Run-PS $modelsScript @('-Registry', $registry, '-Set', 'opencode/expired-model', '-Status', 'cooled', '-CooldownMinutes', '0', '-Reason', 'expiry test')
    Check 'set-expired' ($r.code -eq 0) $r.text

    $r = Run-PS $modelsScript @('-Registry', $registry, '-Get', 'opencode/expired-model')
    Check 'expired-get-ok' ($r.code -eq 0) $r.text

    $r = Run-PS $jobScript @('-TaskId', 'mh-exp-1', '-Target', 't', '-Slice', 's', '-Model', 'opencode/expired-model', '-Dir', $Dir, '-Registry', $registry, '-Quiet')
    Check 'job-accepts-expired' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")

    # -MarkFailed cools the failed model for 30 minutes and the next hop is used.
    $r = Run-PS $jobScript @('-TaskId', 'mh-mf-1', '-Target', 't', '-Slice', 's', '-Model', 'opencode/fallback-ok', '-FallbackChain', 'wC/opencode/markfail-model,wD/opencode/fallback-ok', '-Dir', $Dir, '-Registry', $registry, '-Quiet')
    Check 'meta-for-markfailed' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $progress2 = Join-Path $Dir 'mh-mf-1.progress'

    $r = Run-PS $fallbackScript @('-TaskId', 'mh-mf-1', '-Progress', $progress2, '-Dir', $Dir, '-Registry', $registry, '-Attempt', '1', '-DryRun', '-Model', 'opencode/markfail-model', '-MarkFailed')
    Check 'markfailed-cools-and-skips' ($r.code -eq 0 -and $r.text -match 'MODEL_COOLED' -and $r.text -match 'worker=wD') ("code=$($r.code) text=$($r.text)")

    # -Clear removes an entry and restores availability.
    $r = Run-PS $modelsScript @('-Registry', $registry, '-Clear', 'opencode/demo-model')
    Check 'clear-entry' ($r.code -eq 0) $r.text
    $r = Run-PS $modelsScript @('-Registry', $registry, '-Get', 'opencode/demo-model')
    Check 'clear-restores' ($r.code -eq 0) $r.text

    Write-Output ("RESULT pass=$($script:pass) fail=$($script:fail)")
    if ($script:fail -gt 0) { exit 1 }
    exit 0
} finally {
    if ($createdTemp -and (Test-Path -LiteralPath $Dir)) {
        Remove-Item -LiteralPath $Dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
