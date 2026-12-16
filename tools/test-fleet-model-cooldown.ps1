[CmdletBinding()]
param()

# P2 model-cooldown contract test. Temp dir only; live piso-evidence/fleet untouched.

$ErrorActionPreference = 'Stop'
$watchdog = Join-Path $PSScriptRoot 'fleet-progress-watchdog.ps1'
$models = Join-Path $PSScriptRoot 'fleet-models.ps1'
$job = Join-Path $PSScriptRoot 'fleet-job.ps1'
$fallback = Join-Path $PSScriptRoot 'fleet-fallback.ps1'
$preflight = Join-Path $PSScriptRoot 'fleet-preflight.ps1'
$failures = 0
$enc = New-Object System.Text.UTF8Encoding($false)

function Report([string]$name, [bool]$ok) {
    if ($ok) { Write-Output "PASS $name" }
    else { Write-Output "FAIL $name"; $script:failures++ }
}

function Invoke-Script([string]$script, [string[]]$Params) {
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script) + $Params
    $out = & powershell @all 2>&1
    return [pscustomobject]@{ Out = @($out); Code = $LASTEXITCODE; Text = ((@($out) | ForEach-Object { [string]$_ }) -join "`n") }
}

$d = Join-Path $env:TEMP ('fleet-cooldown-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $d -Force | Out-Null
try {
    $now = [DateTime]::UtcNow
    $health = [ordered]@{
        updated_utc = $now.ToString('o')
        window_minutes = 30
        threshold = 2
        models = [ordered]@{
            'opencode/test-cool' = [ordered]@{
                events = @(
                    @{ ts = $now.AddMinutes(-2).ToString('o'); task = 't1'; event = 'stalled' },
                    @{ ts = $now.AddMinutes(-1).ToString('o'); task = 't1'; event = 'stalled' }
                )
                last_alert_utc = ''
            }
        }
    }
    [IO.File]::WriteAllText((Join-Path $d 'model-health.json'), ($health | ConvertTo-Json -Depth 8), $enc)

    $meta = [ordered]@{
        job_id = 't1'
        target = 'temp'
        slice = 'cooldown-test'
        worker = 'test-worker'
        model = 'opencode/test-cool'
        fallback_chain = @('next-worker/opencode/next-model')
    }
    [IO.File]::WriteAllText((Join-Path $d 't1.meta.json'), ($meta | ConvertTo-Json -Depth 6), $enc)
    [IO.File]::WriteAllText((Join-Path $d 't1.progress'), ("START " + $now.ToString('o') + " t1`nSTEP 1 " + $now.ToString('o') + " probe`n"), $enc)

    $r = Invoke-Script $watchdog @('-Dir', $d, '-Once', '-All', '-ModelSuspectThreshold', '2', '-ModelSuspectWindowMinutes', '30', '-Quiet')
    $registryPath = Join-Path $d 'models.json'
    $registry = if (Test-Path -LiteralPath $registryPath) { Get-Content -LiteralPath $registryPath -Raw | ConvertFrom-Json } else { $null }
    $cooled = $false
    if ($registry -and $registry.models -and $registry.models.'opencode/test-cool') {
        $cooled = ([string]$registry.models.'opencode/test-cool'.status -eq 'cooled')
    }
    Report 'watchdog-writes-cooled-registry' $cooled

    $g = Invoke-Script $models @('-Registry', $registryPath, '-Get', 'opencode/test-cool')
    Report 'registry-get-blocked' (($g.Code -ne 0) -and ($g.Text -match 'MODEL_BLOCKED'))

    $p = Invoke-Script $preflight @('-Model', 'opencode/test-cool', '-Registry', $registryPath)
    Report 'preflight-rejects-cooled' (($p.Code -eq 1) -and ($p.Text -match 'MODEL_COOLED'))

    $j = Invoke-Script $job @('-TaskId', 't2', '-Target', 'temp', '-Slice', 'cooldown-test', '-Dir', $d, '-Registry', $registryPath, '-Worker', 'test-worker', '-Model', 'opencode/test-cool')
    Report 'fleet-job-rejects-cooled' (($j.Code -eq 1) -and ($j.Text -match 'MODEL_COOLED'))

    $fb = Invoke-Script $fallback @('-TaskId', 't1', '-Progress', (Join-Path $d 't1.progress'), '-Meta', (Join-Path $d 't1.meta.json'), '-Dir', $d, '-Registry', $registryPath, '-DryRun')
    Report 'fallback-skips-cooled-hop' (($fb.Code -eq 0) -and ($fb.Text -match 'worker=next-worker') -and ($fb.Text -match 'model=opencode/next-model'))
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
