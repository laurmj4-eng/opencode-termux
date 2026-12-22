$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$watchdog = Join-Path $root 'tools\fleet-watchdog.ps1'
$tmp = Join-Path $env:TEMP ('fleet-watchdog-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$failures = 0

function Assert-True([bool]$condition, [string]$name) {
    if ($condition) { Write-Output "PASS $name" }
    else { Write-Output "FAIL $name"; $script:failures++ }
}

function Invoke-Watchdog([string]$state, [string]$fleetMap, [string]$heartbeat) {
    $output = & powershell -NoProfile -File $watchdog -StatePath $state -FleetMapPath $fleetMap -HeartbeatPath $heartbeat -TimeoutSeconds 120 2>&1
    [pscustomobject]@{ Exit = $LASTEXITCODE; Output = ($output -join "`n") }
}

try {
    $fleetMap = Join-Path $tmp 'fleet-map.json'
    Set-Content -LiteralPath $fleetMap -Encoding utf8 -Value (@{
        agents = @(
            @{ name = 'hy4-flash-ops'; model = 'opencode/beam-free' }
        )
    } | ConvertTo-Json -Depth 5)
    $heartbeatPath = Join-Path $tmp 'fleet-heartbeat.json'

    $staleState = Join-Path $tmp 'stale.json'
    Set-Content -LiteralPath $staleState -Encoding utf8 -Value (@{
        workers = @{
            's1' = @{
                id = 's1'
                taskId = 't1'
                agent = 'hy4-flash-ops'
                status = 'running'
                startedAt = '2026-11-10T00:00:00Z'
            }
        }
    } | ConvertTo-Json -Depth 5)
    $stale = Invoke-Watchdog $staleState $fleetMap $heartbeatPath
    Assert-True ($stale.Exit -eq 0) 'stale workers map is detected'
    Assert-True ($stale.Output -match 'task=t1') 'taskId maps to task_id'
    Assert-True ($stale.Output -match 'worker=hy4-flash-ops') 'agent maps to worker'
    Assert-True ($stale.Output -match 'model=opencode/beam-free') 'fleet-map resolves model'
    Assert-True (Test-Path -LiteralPath $heartbeatPath) 'heartbeat is written'
    $heartbeat = Get-Content -LiteralPath $heartbeatPath -Raw | ConvertFrom-Json
    Assert-True ($heartbeat.staleCount -eq 1) 'heartbeat records stale count'

    $idleState = Join-Path $tmp 'idle.json'
    Set-Content -LiteralPath $idleState -Encoding utf8 -Value (@{
        workers = @{
            's2' = @{
                id = 's2'
                taskId = 't2'
                agent = 'hy4-flash-ops'
                status = 'idle'
                startedAt = '2026-11-10T00:00:00Z'
            }
        }
    } | ConvertTo-Json -Depth 5)
    $idle = Invoke-Watchdog $idleState $fleetMap $heartbeatPath
    Assert-True ($idle.Exit -eq 2) 'idle-only state is healthy'

    $flatState = Join-Path $tmp 'flat.json'
    Set-Content -LiteralPath $flatState -Encoding utf8 -Value (@(
        @{
            task_id = 't3'
            worker = 'hy4-flash-ops'
            model = 'opencode/beam-free'
            status = 'running'
            startedAt = '2026-11-10T00:00:00Z'
        }
    ) | ConvertTo-Json -Depth 5)
    $flat = Invoke-Watchdog $flatState $fleetMap $heartbeatPath
    Assert-True ($flat.Exit -eq 0) 'flat array state is detected'
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Output "RESULT FAIL failures=$failures"; exit 1 }
Write-Output 'RESULT PASS failures=0'
exit 0
