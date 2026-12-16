$ErrorActionPreference = 'Continue'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$failures = 0
$temp = Join-Path $env:TEMP ('job-preflight-' + [Guid]::NewGuid().ToString('N'))

function Assert([bool]$cond, [string]$msg) {
    if ($cond) {
        Write-Output ('PASS ' + $msg)
    } else {
        Write-Output ('FAIL ' + $msg)
        $script:failures++
    }
}

function Reset-Registry([string]$path) {
    [System.IO.File]::WriteAllText(
        $path,
        '{"version":1,"updated_at":"2026-01-01T00:00:00Z","models":{}}',
        (New-Object System.Text.UTF8Encoding($false))
    )
}

function Invoke-Job([string]$taskId, [string]$model, [string]$probeText, [switch]$Preflight) {
    $registry = Join-Path $temp 'models.json'
    Reset-Registry $registry
    # Each Invoke-Job simulates an independent pool state. A quota stamp left by
    # the previous case would (correctly) block the next dispatch with exit 4.
    $quotaFile = Join-Path $temp 'provider-quota.json'
    if (Test-Path -LiteralPath $quotaFile) { Remove-Item -LiteralPath $quotaFile -Force }

    $psArgs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $root 'tools\fleet-job.ps1'),
        '-TaskId', $taskId,
        '-Target', 'repo:test',
        '-Slice', 'test',
        '-Worker', 'mimo',
        '-Model', $model,
        '-Dir', $temp,
        '-Registry', $registry
    )
    if ($Preflight) {
        $psArgs += '-Preflight'
        if ($probeText) { $psArgs += @('-PreflightProbeText', $probeText) }
    }

    $out = & powershell @psArgs 2>&1 | Out-String
    $code = $LASTEXITCODE
    return [pscustomobject]@{
        Code   = $code
        Output = $out
        Meta   = Join-Path $temp ($taskId + '.meta.json')
    }
}

try {
    New-Item -ItemType Directory -Path $temp -Force | Out-Null

    $r1 = Invoke-Job -taskId 'test-preflight-cooled' -model 'opencode/test-cooled' -probeText 'free usage limit' -Preflight
    Assert ($r1.Code -eq 1) ('test1 preflight cooled exit 1 (got ' + $r1.Code + ')')
    Assert (-not (Test-Path -LiteralPath $r1.Meta)) 'test1 no meta written'
    Assert ($r1.Output -match 'MODEL_COOLED model=opencode/test-cooled') 'test1 MODEL_COOLED printed'
    $quotaFile = Join-Path $temp 'provider-quota.json'
    Assert (Test-Path -LiteralPath $quotaFile) 'test1 provider quota recorded'
    $quotaStamp = Get-Content -LiteralPath $quotaFile -Raw | ConvertFrom-Json
    Assert ($quotaStamp.active -eq $true -and $quotaStamp.hold_fallback -eq $true) 'test1 quota holds fallback'

    $r2 = Invoke-Job -taskId 'test-preflight-ok' -model 'opencode/test-ok' -probeText 'OK' -Preflight
    Assert ($r2.Code -eq 0) ('test2 preflight OK exit 0 (got ' + $r2.Code + ')')
    Assert (Test-Path -LiteralPath $r2.Meta) 'test2 meta exists'

    $r3 = Invoke-Job -taskId 'test-preflight-off' -model 'opencode/test-off'
    Assert ($r3.Code -eq 0) ('test3 no preflight exit 0 (got ' + $r3.Code + ')')
    Assert (Test-Path -LiteralPath $r3.Meta) 'test3 meta exists'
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
