[CmdletBinding()]
param()

# P2 acceptance: run every node test, validate the plan and event log, confirm
# artifacts, and write piso-evidence/fleet/p2-acceptance.json. No live mutation
# beyond the acceptance record.

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$plan = Join-Path $root 'plans\p2-runtime-v0.json'
$eventsDir = Join-Path $root 'piso-evidence/fleet'
$outPath = Join-Path $eventsDir 'p2-acceptance.json'
$failures = 0
$checks = New-Object 'System.Collections.Generic.List[object]'
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

function Add-Check([string]$name, [bool]$ok, [string]$detail) {
    $checks.Add([ordered]@{ name = $name; ok = $ok; detail = $detail })
    if ($ok) { Write-Output "PASS $name" }
    else { Write-Output "FAIL $name detail=$detail"; $script:failures++ }
}

function Invoke-Script([string]$script, [string[]]$Params) {
    if (-not (Test-Path -LiteralPath $script)) {
        return [pscustomobject]@{ Code = 127; Text = ('missing script: ' + $script) }
    }
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script) + $Params
    $out = & powershell @all 2>&1
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ((@($out) | ForEach-Object { [string]$_ }) -join "`n") }
}

try {
    $nodeTests = @(
        @{ Name = 'telemetry-ingest'; Script = 'test-fleet-telemetry-ingest.ps1' },
        @{ Name = 'telemetry-live'; Script = 'test-fleet-telemetry-live.ps1' },
        @{ Name = 'event-appendfile'; Script = 'test-fleet-events.ps1' },
        @{ Name = 'plan-state'; Script = 'test-fleet-plan.ps1' },
        @{ Name = 'model-cooldown'; Script = 'test-fleet-model-cooldown.ps1' },
        @{ Name = 'lease-compat'; Script = 'test-fleet-lease-compat.ps1' },
        @{ Name = 'lease-regression'; Script = 'test-fleet-leases.ps1' }
    )
    foreach ($t in $nodeTests) {
        $script = Join-Path $PSScriptRoot $t.Script
        $r = Invoke-Script $script @()
        $ok = ($r.Code -eq 0) -and ($r.Text -match 'RESULT PASS failures=0')
        Add-Check ('test:' + $t.Name) $ok ($r.Text -split "`n" | Select-Object -Last 1)
    }

    $v = Invoke-Script (Join-Path $PSScriptRoot 'fleet-plan.ps1') @('-Plan', $plan, '-Validate')
    Add-Check 'plan-validate' (($v.Code -eq 0) -and ($v.Text -match 'PLAN_VALID')) $v.Text

    $tmpState = Join-Path $env:TEMP ('p2-ready-' + [guid]::NewGuid().ToString('N') + '.json')
    try {
        $ready = Invoke-Script (Join-Path $PSScriptRoot 'fleet-plan.ps1') @('-Plan', $plan, '-Ready', '-StateFile', $tmpState)
        $readyLines = @($ready.Text -split "`n" | Where-Object { $_ -match '^TASK_READY ' })
        $models = @($readyLines | ForEach-Object {
            if ($_ -match 'model=(\S+)') { $Matches[1] }
        })
        $distinct = @($models | Sort-Object -Unique)
        Add-Check 'plan-ready-four-distinct' (($ready.Code -eq 0) -and ($readyLines.Count -eq 4) -and ($distinct.Count -eq 4)) ('ready=' + $readyLines.Count + ' distinct=' + $distinct.Count)
    } finally {
        if (Test-Path -LiteralPath $tmpState) { Remove-Item -LiteralPath $tmpState -Force -ErrorAction SilentlyContinue }
    }

    $artifactList = @(
        'tools/fleet-telemetry-ingest.ps1',
        'tools/test-fleet-telemetry-ingest.ps1',
        'tools/start-fleet-telemetry-ingest.ps1',
        'tools/test-fleet-telemetry-live.ps1',
        'piso-evidence/fleet/.ingested',
        'tools/fleet-plan.ps1',
        'tools/test-fleet-plan.ps1',
        'piso-evidence/fleet/plan-state.json',
        'tools/fleet-progress-watchdog.ps1',
        'tools/fleet-fallback.ps1',
        'tools/test-fleet-model-cooldown.ps1',
        'piso-evidence/fleet/models.json',
        'tools/fleet-job.ps1',
        'tools/test-fleet-lease-compat.ps1'
    )
    $missing = @($artifactList | Where-Object { -not (Test-Path -LiteralPath (Join-Path $root $_)) })
    Add-Check 'node-artifacts-present' ($missing.Count -eq 0) ('missing=' + ($missing -join ','))

    $ev = Invoke-Script (Join-Path $PSScriptRoot 'fleet-events.ps1') @('-Dir', $eventsDir, '-Validate')
    Add-Check 'events-validate' (($ev.Code -eq 0) -and ($ev.Text -match 'EVENT_VALID')) $ev.Text

    $eventPath = Join-Path $eventsDir 'events.jsonl'
    $ids = @()
    if (Test-Path -LiteralPath $eventPath) {
        $ids = @(Get-Content -LiteralPath $eventPath | ForEach-Object {
            try { [string]($_ | ConvertFrom-Json).event_id } catch { '' }
        } | Where-Object { $_ })
    }
    $uniqueIds = @($ids | Sort-Object -Unique)
    Add-Check 'no-duplicate-event-ids' (($ids.Count -gt 0) -and ($uniqueIds.Count -eq $ids.Count)) ('events=' + $ids.Count + ' unique=' + $uniqueIds.Count)

    $markerPath = Join-Path $eventsDir '.ingested'
    $telemetryPath = Join-Path $eventsDir 'telemetry.jsonl'
    $marker = $null
    if (Test-Path -LiteralPath $markerPath) {
        try { $marker = Get-Content -LiteralPath $markerPath -Raw | ConvertFrom-Json } catch { }
    }
    $telemetryBytes = if (Test-Path -LiteralPath $telemetryPath) { (Get-Item -LiteralPath $telemetryPath).Length } else { -1 }
    $markerDrained = ($marker -and ([long]$marker.offset -eq [long]$telemetryBytes) -and ([int]$marker.lines -gt 0))
    Add-Check 'telemetry-marker-drained' $markerDrained ('offset=' + $(if ($marker) { [string]$marker.offset } else { 'missing' }) + ' bytes=' + $telemetryBytes)

    $telemetryCount = @(Get-Content -LiteralPath $eventPath | Where-Object { $_ -match '"event":"telemetry.event"' }).Count
    Add-Check 'telemetry-events-present' ($telemetryCount -gt 0) ('telemetry_events=' + $telemetryCount)
    Add-Check 'telemetry-drained-count' ($marker -and ([int]$marker.lines -eq $telemetryCount)) ('marker_lines=' + $(if ($marker) { [string]$marker.lines } else { 'missing' }) + ' telemetry_events=' + $telemetryCount)
} catch {
    Add-Check 'unexpected' $false $_.Exception.Message
}

$record = [ordered]@{
    plan_id = 'p2-runtime-v0'
    ts = [DateTime]::UtcNow.ToString('o', $invariant)
    status = if ($failures -eq 0) { 'pass' } else { 'fail' }
    failures = $failures
    checks = @($checks | ForEach-Object { [pscustomobject]$_ })
}
$parent = Split-Path -Parent $outPath
if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
[IO.File]::WriteAllText($outPath, ($record | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
Write-Output ('ACCEPTANCE_WRITTEN ' + $outPath)

if ($failures -eq 0) {
    Write-Output 'RESULT PASS failures=0'
    exit 0
}
Write-Output ('RESULT FAIL failures=' + $failures)
exit 1
