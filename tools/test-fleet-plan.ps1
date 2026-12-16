$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$planScript = Join-Path $root 'tools\fleet-plan.ps1'
$eventsScript = Join-Path $root 'tools\fleet-events.ps1'
$planFile = Join-Path $root 'plans\p1-structural-v0.json'
$failures = 0
$temp = Join-Path $env:TEMP ('fleet-plan-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp -Force | Out-Null

function Assert([bool]$cond, [string]$msg) {
    if ($cond) { Write-Output ('PASS ' + $msg) }
    else { Write-Output ('FAIL ' + $msg); $script:failures++ }
}

function Run-Plan([string[]]$extra) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $planScript) + $extra
    $out = & powershell @args 2>&1
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    return @{ code = $code; text = ($out -join "`n") }
}

function Write-Json([string]$path, $obj) {
    $json = $obj | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

try {
    # Case 1: valid example -> exit 0, TASK_READY for all four nodes
    $r = Run-Plan @('-Validate', '-Plan', $planFile)
    Assert ($r.code -eq 0) ('valid validate exit 0 (got ' + $r.code + ')')
    Assert ($r.text -match 'PLAN_VALID') 'valid validate PLAN_VALID'

    $r = Run-Plan @('-Ready', '-Plan', $planFile)
    Assert ($r.code -eq 0) ('valid ready exit 0 (got ' + $r.code + ')')
    Assert ($r.text -match 'TASK_READY id=leases') 'ready leases'
    Assert ($r.text -match 'TASK_READY id=plan-dag') 'ready plan-dag'
    Assert ($r.text -match 'TASK_READY id=telemetry') 'ready telemetry'
    Assert ($r.text -match 'TASK_READY id=roster') 'ready roster'

    # Case 2: state marks leases done with existing artifact -> leases not ready; others ready
    $d2 = Join-Path $temp 'c2'; New-Item -ItemType Directory -Path $d2 -Force | Out-Null
    $sf2 = Join-Path $d2 'state.json'
    $art2 = Join-Path $d2 'leases.json'
    'x' | Set-Content -LiteralPath $art2
    $r = Run-Plan @('-State', '-Plan', $planFile, '-StateFile', $sf2, '-Node', 'leases', '-Status', 'done', '-Artifacts', $art2)
    Assert ($r.code -eq 0) ('state done exit 0 (got ' + $r.code + ')')
    Assert ($r.text -match 'STATE_UPDATED node=leases status=done') 'state updated line'
    $r = Run-Plan @('-Ready', '-Plan', $planFile, '-StateFile', $sf2)
    Assert ($r.code -eq 0) 'ready with state exit 0'
    Assert (-not ($r.text -match 'TASK_READY id=leases\b')) 'leases not ready after done'
    Assert ($r.text -match 'TASK_READY id=plan-dag') 'plan-dag ready'
    Assert ($r.text -match 'TASK_READY id=telemetry') 'telemetry ready'
    Assert ($r.text -match 'TASK_READY id=roster') 'roster ready'

    # Case 3: cycle fixture
    $d3 = Join-Path $temp 'c3'; New-Item -ItemType Directory -Path $d3 -Force | Out-Null
    $pf3 = Join-Path $d3 'cycle.json'
    $cycleJson = '{"plan_id":"c","version":1,"quorum":2,"nodes":[{"id":"a","worker":"w","model":"m1","depends_on":["b"],"inputs":[],"outputs":[],"acceptance":"x","budget":{"max_attempts":1,"max_fallbacks":0}},{"id":"b","worker":"w","model":"m2","depends_on":["a"],"inputs":[],"outputs":[],"acceptance":"x","budget":{"max_attempts":1,"max_fallbacks":0}}]}'
    [System.IO.File]::WriteAllText($pf3, $cycleJson, (New-Object System.Text.UTF8Encoding($false)))
    $r = Run-Plan @('-Validate', '-Plan', $pf3)
    Assert ($r.code -eq 2) ('cycle exit 2 (got ' + $r.code + ')')
    Assert ($r.text -match 'PLAN_INVALID reason=cycle') 'cycle reason'

    # Case 4: duplicate model fixture
    $d4 = Join-Path $temp 'c4'; New-Item -ItemType Directory -Path $d4 -Force | Out-Null
    $pf4 = Join-Path $d4 'dup.json'
    $dupJson = '{"plan_id":"d","version":1,"quorum":2,"nodes":[{"id":"a","worker":"w","model":"m1","depends_on":[],"inputs":[],"outputs":[],"acceptance":"x","budget":{"max_attempts":1,"max_fallbacks":0}},{"id":"b","worker":"w","model":"m1","depends_on":[],"inputs":[],"outputs":[],"acceptance":"x","budget":{"max_attempts":1,"max_fallbacks":0}}]}'
    [System.IO.File]::WriteAllText($pf4, $dupJson, (New-Object System.Text.UTF8Encoding($false)))
    $r = Run-Plan @('-Validate', '-Plan', $pf4)
    Assert ($r.code -eq 2) ('dup model exit 2 (got ' + $r.code + ')')
    Assert ($r.text -match 'PLAN_INVALID reason=model-diversity') 'dup model reason'

    # Case 5: quorum fixture
    $d5 = Join-Path $temp 'c5'; New-Item -ItemType Directory -Path $d5 -Force | Out-Null
    $pf5 = Join-Path $d5 'q.json'
    $qJson = '{"plan_id":"q","version":1,"quorum":5,"nodes":[{"id":"a","worker":"w","model":"m1","depends_on":[],"inputs":[],"outputs":[],"acceptance":"x","budget":{"max_attempts":1,"max_fallbacks":0}},{"id":"b","worker":"w","model":"m2","depends_on":[],"inputs":[],"outputs":[],"acceptance":"x","budget":{"max_attempts":1,"max_fallbacks":0}}]}'
    [System.IO.File]::WriteAllText($pf5, $qJson, (New-Object System.Text.UTF8Encoding($false)))
    $r = Run-Plan @('-Validate', '-Plan', $pf5)
    Assert ($r.code -eq 2) ('quorum exit 2 (got ' + $r.code + ')')
    Assert ($r.text -match 'PLAN_INVALID reason=quorum') 'quorum reason'

    # Case 6: unknown-dep fixture
    $d6 = Join-Path $temp 'c6'; New-Item -ItemType Directory -Path $d6 -Force | Out-Null
    $pf6 = Join-Path $d6 'u.json'
    $uJson = '{"plan_id":"u","version":1,"quorum":1,"nodes":[{"id":"a","worker":"w","model":"m1","depends_on":["zzz"],"inputs":[],"outputs":[],"acceptance":"x","budget":{"max_attempts":1,"max_fallbacks":0}}]}'
    [System.IO.File]::WriteAllText($pf6, $uJson, (New-Object System.Text.UTF8Encoding($false)))
    $r = Run-Plan @('-Validate', '-Plan', $pf6)
    Assert ($r.code -eq 2) ('unknown-dep exit 2 (got ' + $r.code + ')')
    Assert ($r.text -match 'PLAN_INVALID reason=unknown-dep') 'unknown-dep reason'

    # Case 7: duplicate-node fixture
    $d7 = Join-Path $temp 'c7'; New-Item -ItemType Directory -Path $d7 -Force | Out-Null
    $pf7 = Join-Path $d7 'dn.json'
    $dnJson = '{"plan_id":"dn","version":1,"quorum":1,"nodes":[{"id":"a","worker":"w","model":"m1","depends_on":[],"inputs":[],"outputs":[],"acceptance":"x","budget":{"max_attempts":1,"max_fallbacks":0}},{"id":"a","worker":"w","model":"m2","depends_on":[],"inputs":[],"outputs":[],"acceptance":"x","budget":{"max_attempts":1,"max_fallbacks":0}}]}'
    [System.IO.File]::WriteAllText($pf7, $dnJson, (New-Object System.Text.UTF8Encoding($false)))
    $r = Run-Plan @('-Validate', '-Plan', $pf7)
    Assert ($r.code -eq 2) ('duplicate-node exit 2 (got ' + $r.code + ')')
    Assert ($r.text -match 'PLAN_INVALID reason=duplicate-node') 'duplicate-node reason'

    # Case 8: schema failure fixture
    $d8 = Join-Path $temp 'c8'; New-Item -ItemType Directory -Path $d8 -Force | Out-Null
    $pf8 = Join-Path $d8 's.json'
    $sJson = '{"plan_id":"s","version":1,"quorum":1,"nodes":[{"id":"a","worker":"w","model":"m1","depends_on":[],"inputs":[],"outputs":[],"acceptance":"x"}]}'
    [System.IO.File]::WriteAllText($pf8, $sJson, (New-Object System.Text.UTF8Encoding($false)))
    $r = Run-Plan @('-Validate', '-Plan', $pf8)
    Assert ($r.code -eq 2) ('schema exit 2 (got ' + $r.code + ')')
    Assert ($r.text -match 'PLAN_INVALID reason=schema') 'schema reason'

    # Case 9: missing input artifact -> node not ready (skip)
    $d9 = Join-Path $temp 'c9'; New-Item -ItemType Directory -Path $d9 -Force | Out-Null
    $pf9 = Join-Path $d9 'mi.json'
    $miJson = '{"plan_id":"mi","version":1,"quorum":1,"nodes":[{"id":"n","worker":"w","model":"m1","depends_on":[],"inputs":["nope/missing.txt"],"outputs":[],"acceptance":"x","budget":{"max_attempts":1,"max_fallbacks":0}}]}'
    [System.IO.File]::WriteAllText($pf9, $miJson, (New-Object System.Text.UTF8Encoding($false)))
    $r = Run-Plan @('-Ready', '-Plan', $pf9)
    Assert ($r.code -eq 0) ('missing input ready exit 0 (got ' + $r.code + ')')
    Assert ($r.text -match 'TASK_READY none') 'missing input -> none ready'

    # Case 10: -State unknown node -> exit 2; atomic state remains valid JSON
    $d10 = Join-Path $temp 'c10'; New-Item -ItemType Directory -Path $d10 -Force | Out-Null
    $sf10 = Join-Path $d10 'state.json'
    # seed valid state
    $seed = [ordered]@{ plan_id = 'p1-structural-v0'; nodes = [ordered]@{} }
    Write-Json $sf10 $seed
    $r = Run-Plan @('-State', '-Plan', $planFile, '-StateFile', $sf10, '-Node', 'nope', '-Status', 'queued')
    Assert ($r.code -eq 2) ('unknown node state exit 2 (got ' + $r.code + ')')
    # state remains valid JSON
    $parsed = Get-Content -LiteralPath $sf10 -Raw | ConvertFrom-Json
    Assert ($parsed.plan_id -eq 'p1-structural-v0') 'state valid JSON after failed update'

    # Case 11: -State merge preserves other nodes + atomic write
    $d11 = Join-Path $temp 'c11'; New-Item -ItemType Directory -Path $d11 -Force | Out-Null
    $sf11 = Join-Path $d11 'state.json'
    $art11 = Join-Path $d11 'a.txt'
    'x' | Set-Content -LiteralPath $art11
    $seed11 = [ordered]@{ plan_id = 'p1-structural-v0'; nodes = [ordered]@{ leases = [ordered]@{ status = 'done'; artifacts = @($art11) } } }
    Write-Json $sf11 $seed11
    $r = Run-Plan @('-State', '-Plan', $planFile, '-StateFile', $sf11, '-Node', 'plan-dag', '-Status', 'running')
    Assert ($r.code -eq 0) 'state merge exit 0'
    $parsed = Get-Content -LiteralPath $sf11 -Raw | ConvertFrom-Json
    Assert ($parsed.nodes.leases.status -eq 'done') 'merge preserves leases'
    Assert ($parsed.nodes.'plan-dag'.status -eq 'running') 'merge adds plan-dag'

    # Case 12: -EmitEvent against temp -Dir
    $d12 = Join-Path $temp 'c12'; New-Item -ItemType Directory -Path $d12 -Force | Out-Null
    $evDir = Join-Path $d12 'ev'; New-Item -ItemType Directory -Path $evDir -Force | Out-Null
    $r = Run-Plan @('-Ready', '-Plan', $planFile, '-EmitEvent', '-Dir', $evDir)
    Assert ($r.code -eq 0) 'emit event ready exit 0'
    $logPath = Join-Path $evDir 'events.jsonl'
    Assert (Test-Path -LiteralPath $logPath) 'events.jsonl created'
    # validate with fleet-events
    $evArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $eventsScript, '-Validate', '-Dir', $evDir)
    $evOut = & powershell @evArgs 2>&1
    $evCode = $LASTEXITCODE
    Assert ($evCode -eq 0) ('fleet-events validate exit 0 (got ' + $evCode + ')')
    # check task_ready data present
    $lines = @(Get-Content -LiteralPath $logPath)
    Assert ($lines.Count -ge 4) ('at least 4 events (got ' + $lines.Count + ')')
    $hasReady = $false
    foreach ($ln in $lines) {
        if ($ln -match 'task_ready') { $hasReady = $true }
    }
    Assert $hasReady 'events contain task_ready'

    # Case 13: -Ready ordering with state (blocked dep)
    $d13 = Join-Path $temp 'c13'; New-Item -ItemType Directory -Path $d13 -Force | Out-Null
    $sf13 = Join-Path $d13 'state.json'
    # plan with dependency
    $depPlan = Join-Path $d13 'dep.json'
    $depJson = '{"plan_id":"dep","version":1,"quorum":2,"nodes":[{"id":"a","worker":"w","model":"m1","depends_on":[],"inputs":[],"outputs":[],"acceptance":"x","budget":{"max_attempts":1,"max_fallbacks":0}},{"id":"b","worker":"w2","model":"m2","depends_on":["a"],"inputs":[],"outputs":[],"acceptance":"x","budget":{"max_attempts":1,"max_fallbacks":0}}]}'
    [System.IO.File]::WriteAllText($depPlan, $depJson, (New-Object System.Text.UTF8Encoding($false)))
    # mark a failed
    $seed13 = [ordered]@{ plan_id = 'dep'; nodes = [ordered]@{ a = [ordered]@{ status = 'failed' } } }
    Write-Json $sf13 $seed13
    $r = Run-Plan @('-Ready', '-Plan', $depPlan, '-StateFile', $sf13)
    Assert ($r.code -eq 0) 'blocked dep ready exit 0'
    Assert ($r.text -match 'TASK_BLOCKED id=b reason=a') 'blocked dep line'

    # Case 14: invalid lifecycle transition is rejected and state is preserved
    $d14 = Join-Path $temp 'c14'; New-Item -ItemType Directory -Path $d14 -Force | Out-Null
    $sf14 = Join-Path $d14 'state.json'
    $onePlan = Join-Path $d14 'one.json'
    $oneJson = '{"plan_id":"one","version":1,"quorum":1,"nodes":[{"id":"a","worker":"w","model":"m1","depends_on":[],"inputs":[],"outputs":[],"acceptance":"x","budget":{"max_attempts":1,"max_fallbacks":0}}]}'
    [System.IO.File]::WriteAllText($onePlan, $oneJson, (New-Object System.Text.UTF8Encoding($false)))
    $seed14 = [ordered]@{ plan_id = 'one'; nodes = [ordered]@{ a = [ordered]@{ status = 'done'; updated_at = '2020-01-01T00:00:00Z' } } }
    Write-Json $sf14 $seed14
    $r = Run-Plan @('-State', '-Plan', $onePlan, '-StateFile', $sf14, '-Node', 'a', '-Status', 'running')
    Assert ($r.code -eq 2) ('invalid transition exit 2 (got ' + $r.code + ')')
    $parsed = Get-Content -LiteralPath $sf14 -Raw | ConvertFrom-Json
    Assert ([string]$parsed.nodes.a.status -eq 'done') 'invalid transition preserves state'

    # Case 15: stale running entry is recovered and becomes ready once
    $d15 = Join-Path $temp 'c15'; New-Item -ItemType Directory -Path $d15 -Force | Out-Null
    $sf15 = Join-Path $d15 'state.json'
    $seed15 = [ordered]@{ plan_id = 'one'; nodes = [ordered]@{ a = [ordered]@{ status = 'running'; updated_at = '2020-01-01T00:00:00Z' } } }
    Write-Json $sf15 $seed15
    $r = Run-Plan @('-Ready', '-Plan', $onePlan, '-StateFile', $sf15, '-RecoverStale', '-StaleMinutes', '0')
    Assert ($r.code -eq 0) ('stale recovery exit 0 (got ' + $r.code + ')')
    Assert ($r.text -match 'STATE_RECOVERED node=a') 'stale recovery line'
    Assert ($r.text -match 'TASK_READY id=a') 'stale node ready'
    $parsed = Get-Content -LiteralPath $sf15 -Raw | ConvertFrom-Json
    Assert ([string]$parsed.nodes.a.status -eq 'queued') 'stale recovery persisted queued'

} catch {
    Write-Output ('FAIL unexpected: ' + $_.Exception.Message)
    $script:failures++
} finally {
    if (Test-Path -LiteralPath $temp) {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($script:failures -eq 0) {
    Write-Output 'RESULT PASS failures=0'
    exit 0
}
Write-Output ('RESULT FAIL failures=' + $script:failures)
exit 1