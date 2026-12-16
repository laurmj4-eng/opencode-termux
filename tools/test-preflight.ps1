param()

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$preflightScript = Join-Path $PSScriptRoot 'fleet-preflight.ps1'

$createdTemp = $false
$Dir = Join-Path ([IO.Path]::GetTempPath()) ('preflight-' + [guid]::NewGuid().ToString('N'))
$createdTemp = $true
New-Item -ItemType Directory -Path $Dir -Force | Out-Null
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

$initial = '{"version":1,"updated_at":"2026-01-01T00:00:00Z","models":{}}'

try {
    [System.IO.File]::WriteAllText($registry, $initial, (New-Object System.Text.UTF8Encoding($false)))

    # Case 1: usage limit -> cooled, exit 1
    $r = Run-PS $preflightScript @('-Model', 'opencode/test-model', '-Registry', $registry, '-ProbeText', 'free usage limit')
    $reg = (Get-Content -LiteralPath $registry -Raw) | ConvertFrom-Json
    $entryStatus = $null
    $modelsMap = $reg.models
    if ($modelsMap -is [System.Collections.IDictionary]) {
        if ($modelsMap.Contains('opencode/test-model')) { $entryStatus = [string]$modelsMap['opencode/test-model'].status }
    } else {
        $p = $modelsMap.PSObject.Properties['opencode/test-model']
        if ($p) { $entryStatus = [string]$p.Value.status }
    }
    Check 'cooled-on-limit' ($r.code -eq 1 -and $entryStatus -eq 'cooled') ("code=$($r.code) status=$entryStatus text=$($r.text)")

    # Case 2: OK -> exit 0 on fresh registry
    [System.IO.File]::WriteAllText($registry, $initial, (New-Object System.Text.UTF8Encoding($false)))
    $r = Run-PS $preflightScript @('-Model', 'opencode/test-model', '-Registry', $registry, '-ProbeText', 'OK')
    Check 'ok-on-ok' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")

    # Case 3: DryRun -> exit 0, no registry write
    $before = Get-Content -LiteralPath $registry -Raw
    $r = Run-PS $preflightScript @('-Model', 'opencode/test-model', '-Registry', $registry, '-ProbeText', 'free usage limit', '-DryRun')
    $after = Get-Content -LiteralPath $registry -Raw
    Check 'dryrun-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    Check 'dryrun-no-write' ($before -eq $after) 'registry changed'

    if ($script:fail -gt 0) {
        Write-Output ("RESULT FAIL failures=$($script:fail)")
        exit 1
    }
    Write-Output 'RESULT PASS failures=0'
    exit 0
} finally {
    if ($createdTemp -and (Test-Path -LiteralPath $Dir)) {
        Remove-Item -LiteralPath $Dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
