$ErrorActionPreference = 'Continue'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$failures = 0
$temp = Join-Path $env:TEMP ('job-planid-' + [Guid]::NewGuid().ToString('N'))

function Assert([bool]$cond, [string]$msg) {
    if ($cond) {
        Write-Output ('PASS ' + $msg)
    } else {
        Write-Output ('FAIL ' + $msg)
        $script:failures++
    }
}

try {
    New-Item -ItemType Directory -Path $temp -Force | Out-Null

    $registry = Join-Path $temp 'models.json'
    [System.IO.File]::WriteAllText($registry, '{"version":1,"updated_at":"2026-01-01T00:00:00Z","models":{}}')

    $job = Join-Path $root 'tools\fleet-job.ps1'
    $psArgs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $job,
        '-TaskId', 'test-planid',
        '-Target', 'repo:test',
        '-Slice', 'test',
        '-Worker', 'mimo',
        '-Model', 'opencode/mimo-v2.6-flash-free',
        '-FallbackChain', 'hy4-flash-ops',
        '-PlanId', 'p1',
        '-Dir', $temp,
        '-Registry', $registry
    )

    $out = & powershell @psArgs 2>&1 | Out-String
    $code = $LASTEXITCODE

    Assert ($code -eq 0) ('fleet-job exit 0 (got ' + $code + ')')
    if ($code -ne 0) {
        Write-Output ('  output: ' + $out.Trim())
    }

    $metaPath = Join-Path $temp 'test-planid.meta.json'
    $metaExists = Test-Path -LiteralPath $metaPath
    Assert $metaExists ('meta file exists: ' + $metaPath)

    if ($metaExists) {
        try {
            $meta = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
            Assert ($meta.plan_id -eq 'p1') ('plan_id is p1 (got "' + [string]$meta.plan_id + '")')
        } catch {
            Assert $false ('meta JSON parse failed: ' + $_.Exception.Message)
        }
    }
} catch {
    Assert $false ('unexpected error: ' + $_.Exception.Message)
} finally {
    if (Test-Path -LiteralPath $temp) {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($failures -eq 0) {
    Write-Output 'RESULT PASS failures=0'
    exit 0
}
Write-Output ('RESULT FAIL failures=' + $failures)
exit 1
