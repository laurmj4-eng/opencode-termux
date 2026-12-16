[CmdletBinding()]
param()

# P2 lease-compat contract test: a legacy meta without a lease must acquire,
# not fail with LEASE_EXPIRED. Temp dir only.

$ErrorActionPreference = 'Stop'
$job = Join-Path $PSScriptRoot 'fleet-job.ps1'
$lease = Join-Path $PSScriptRoot 'fleet-lease.ps1'
$failures = 0
$enc = New-Object System.Text.UTF8Encoding($false)
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

function Report([string]$name, [bool]$ok) {
    if ($ok) { Write-Output "PASS $name" }
    else { Write-Output "FAIL $name"; $script:failures++ }
}

function Invoke-Script([string]$script, [string[]]$Params) {
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script) + $Params
    $out = & powershell @all 2>&1
    return [pscustomobject]@{ Out = @($out); Code = $LASTEXITCODE; Text = ((@($out) | ForEach-Object { [string]$_ }) -join "`n") }
}

$d = Join-Path $env:TEMP ('fleet-leasecompat-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $d -Force | Out-Null
try {
    $taskId = 'legacy-job-1'
    $sessionId = 'ses_legacy_1'
    $meta = [ordered]@{
        ts = [DateTime]::UtcNow.ToString('o', $invariant)
        job_id = $taskId
        task_id = $sessionId
        target = 'temp'
        slice = 'legacy-slice'
        worker = 'legacy-worker'
        model = 'opencode/test-model'
        progress_file = (Join-Path $d ($taskId + '.progress'))
        commands_readonly = $true
    }
    $metaPath = Join-Path $d ($taskId + '.meta.json')
    [IO.File]::WriteAllText($metaPath, ($meta | ConvertTo-Json -Depth 6), $enc)

    $r = Invoke-Script $job @('-TaskId', $taskId, '-TaskSessionId', $sessionId, '-Target', 'temp', '-Slice', 'legacy-slice', '-Dir', $d, '-Worker', 'legacy-worker', '-Model', 'opencode/test-model')
    Report 'legacy-acquire-exit-0' ($r.Code -eq 0)
    Report 'legacy-no-lease-expired' ($r.Text -notmatch 'LEASE_EXPIRED')

    $leasePath = Join-Path $d ('leases\' + $taskId + '.json')
    Report 'legacy-lease-file-created' (Test-Path -LiteralPath $leasePath)
    $updated = if (Test-Path -LiteralPath $metaPath) { Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json } else { $null }
    Report 'legacy-meta-has-lease' ($updated -and $updated.lease -and [int]$updated.lease.epoch -eq 1)
    Report 'legacy-meta-owner' ($updated -and [string]$updated.lease.owner -eq 'legacy-worker')

    $check = Invoke-Script $lease @('-Dir', $d, '-JobId', $taskId, '-Check', '-Json')
    Report 'legacy-lease-held' (($check.Code -eq 1) -and ($check.Text -match '"status":"held"'))

    $r2 = Invoke-Script $job @('-TaskId', $taskId, '-TaskSessionId', $sessionId, '-Target', 'temp', '-Slice', 'legacy-slice', '-Dir', $d, '-Worker', 'legacy-worker', '-Model', 'opencode/test-model')
    $renewed = if (Test-Path -LiteralPath $metaPath) { Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json } else { $null }
    Report 'legacy-renew-exit-0' ($r2.Code -eq 0)
    Report 'legacy-renew-keeps-epoch' ($renewed -and [int]$renewed.lease.epoch -eq 1)
} catch {
    Write-Output ('FAIL unexpected: ' + $_.Exception.Message)
    $script:failures++
} finally {
    if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($script:failures -eq 0) {
    Write-Output 'RESULT PASS failures=0'
    exit 0
}
Write-Output ('RESULT FAIL failures=' + $script:failures)
exit 1
