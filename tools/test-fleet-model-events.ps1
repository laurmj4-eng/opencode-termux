[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$modelsScript = Join-Path $PSScriptRoot 'fleet-models.ps1'
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

$script:failures = 0
$script:tempDirs = @()

function New-TestDir([string]$name) {
    $d = Join-Path ([IO.Path]::GetTempPath()) ('fleet-model-events-' + $name + '-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $d -Force | Out-Null
    $script:tempDirs += $d
    return $d
}

function Run-PS([string]$script, [string[]]$params) {
    $out = @()
    try {
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $script @params 2>&1
    } catch {
        $out = @($out) + @('REDIRECT-ERROR ' + $_.Exception.Message)
    }
    $code = $LASTEXITCODE
    return @{ code = $code; text = ($out -join "`n") }
}

function Check([string]$name, [bool]$ok, [string]$detail) {
    if ($ok) {
        Write-Output ('PASS ' + $name)
    } else {
        Write-Output ('FAIL ' + $name + ' :: ' + $detail)
        $script:failures++
    }
}

function Read-Events([string]$dir) {
    $p = Join-Path $dir 'events.jsonl'
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    $lines = @(Get-Content -LiteralPath $p | Where-Object { $_ -and $_.Trim() })
    $parsed = @()
    foreach ($l in $lines) {
        $parsed += ($l | ConvertFrom-Json)
    }
    return ,$parsed
}

function Get-Event([object[]]$events, [string]$name) {
    foreach ($e in $events) {
        if ($e.event -eq $name) { return $e }
    }
    return $null
}

function Test-CommonFields([object]$e, [string]$model, [string]$status) {
    if ($null -eq $e) { return $false }
    $names = @($e.PSObject.Properties.Name)
    foreach ($req in @('ts', 'event', 'event_id', 'job_id', 'model', 'status', 'detail', 'data')) {
        if ($names -notcontains $req) { return $false }
    }
    if (-not $e.ts) { return $false }
    if ($e.model -ne $model) { return $false }
    if ($e.status -ne $status) { return $false }
    if ($e.job_id -ne '') { return $false }
    return $true
}

try {
    # ---------------------------------------------------------------- case 1
    # -Set -Status cooled writes the registry and appends model.cooled.
    $dir = New-TestDir 'cooled'
    $reg = Join-Path $dir 'models.json'
    $r = Run-PS $modelsScript @('-Registry', $reg, '-Set', 'opencode/t1', '-Status', 'cooled', '-CooldownMinutes', '5', '-Reason', 'test')
    Check 'cooled-set-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    Check 'cooled-registry-exists' (Test-Path -LiteralPath $reg) $reg

    $evPath = Join-Path $dir 'events.jsonl'
    Check 'cooled-events-file' (Test-Path -LiteralPath $evPath) $evPath
    if (Test-Path -LiteralPath $evPath) {
        $bytes = [System.IO.File]::ReadAllBytes($evPath)
        $bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        Check 'cooled-utf8-no-bom' (-not $bom) 'BOM present'
    }

    $events = Read-Events $dir
    $e = Get-Event $events 'model.cooled'
    Check 'cooled-event-present' ($null -ne $e) ("events=" + $events.Count)
    Check 'cooled-common-fields' (Test-CommonFields $e 'opencode/t1' 'cooled') 'common fields'
    if ($null -ne $e) {
        Check 'cooled-event-id' ($e.event_id -match '^opencode_t1-model\.cooled-\d+$') $e.event_id
        Check 'cooled-detail' ($e.detail -eq 'reason=test cooldown=5m') $e.detail
        Check 'cooled-data-registry' ($e.data.registry -eq [IO.Path]::GetFullPath($reg)) ([string]$e.data.registry)
        Check 'cooled-data-reason' ($e.data.reason -eq 'test') ([string]$e.data.reason)
        Check 'cooled-data-cooldown-minutes' ([int]$e.data.cooldown_minutes -eq 5) ([string]$e.data.cooldown_minutes)
        Check 'cooled-data-cooldown-until' (-not [string]::IsNullOrEmpty([string]$e.data.cooldown_until)) ([string]$e.data.cooldown_until)
        $untilOk = $false
        try {
            $untilUtc = [DateTimeOffset]::Parse([string]$e.data.cooldown_until, $invariant)
            $untilOk = ($untilUtc -gt [DateTimeOffset]::UtcNow)
        } catch { $untilOk = $false }
        Check 'cooled-data-cooldown-until-future' $untilOk ([string]$e.data.cooldown_until)
    }

    # ---------------------------------------------------------------- case 2
    # -Set -Status available appends model.status.
    $dir = New-TestDir 'available'
    $reg = Join-Path $dir 'models.json'
    $r = Run-PS $modelsScript @('-Registry', $reg, '-Set', 'opencode/t2', '-Status', 'available', '-Reason', 'back online')
    Check 'available-set-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $events = Read-Events $dir
    $e = Get-Event $events 'model.status'
    Check 'available-event-present' ($null -ne $e) ("events=" + $events.Count)
    Check 'available-common-fields' (Test-CommonFields $e 'opencode/t2' 'available') 'common fields'
    if ($null -ne $e) {
        Check 'available-event-id' ($e.event_id -match '^opencode_t2-model\.status-\d+$') $e.event_id
        Check 'available-detail' ($e.detail -eq 'reason=back online') $e.detail
        Check 'available-data' ($e.data.registry -eq [IO.Path]::GetFullPath($reg) -and $e.data.reason -eq 'back online') 'data'
        Check 'available-no-cooldown-data' (-not ($e.data.PSObject.Properties.Name -contains 'cooldown_minutes')) 'unexpected cooldown field'
    }

    # ---------------------------------------------------------------- case 3
    # -Set -Status unavailable appends model.status.
    $dir = New-TestDir 'unavailable'
    $reg = Join-Path $dir 'models.json'
    $r = Run-PS $modelsScript @('-Registry', $reg, '-Set', 'opencode/t3', '-Status', 'unavailable', '-Reason', 'quota')
    Check 'unavailable-set-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $events = Read-Events $dir
    $e = Get-Event $events 'model.status'
    Check 'unavailable-event-present' ($null -ne $e) ("events=" + $events.Count)
    Check 'unavailable-common-fields' (Test-CommonFields $e 'opencode/t3' 'unavailable') 'common fields'
    if ($null -ne $e) {
        Check 'unavailable-detail' ($e.detail -eq 'reason=quota') $e.detail
        Check 'unavailable-data' ($e.data.registry -eq [IO.Path]::GetFullPath($reg) -and $e.data.reason -eq 'quota') 'data'
    }

    # ---------------------------------------------------------------- case 4
    # -Clear appends model.cleared.
    $dir = New-TestDir 'cleared'
    $reg = Join-Path $dir 'models.json'
    $r = Run-PS $modelsScript @('-Registry', $reg, '-Set', 'opencode/t4', '-Status', 'cooled', '-CooldownMinutes', '5', '-Reason', 'test')
    Check 'cleared-seed-set-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $r = Run-PS $modelsScript @('-Registry', $reg, '-Clear', 'opencode/t4')
    Check 'cleared-clear-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $events = Read-Events $dir
    $e = Get-Event $events 'model.cleared'
    Check 'cleared-event-present' ($null -ne $e) ("events=" + $events.Count)
    Check 'cleared-common-fields' (Test-CommonFields $e 'opencode/t4' 'cleared') 'common fields'
    if ($null -ne $e) {
        Check 'cleared-event-id' ($e.event_id -match '^opencode_t4-model\.cleared-\d+$') $e.event_id
        Check 'cleared-detail' ($e.detail -eq 'registry clear') $e.detail
        Check 'cleared-data' ($e.data.registry -eq [IO.Path]::GetFullPath($reg)) ([string]$e.data.registry)
    }
    $last = $events[$events.Count - 1]
    Check 'cleared-is-last-event' ($null -ne $last -and $last.event -eq 'model.cleared') ([string]$(if ($last) { $last.event } else { 'none' }))

    # ---------------------------------------------------------------- case 5
    # Registry stays valid JSON and -Get keeps its expected exit codes.
    $dir = New-TestDir 'registry-json'
    $reg = Join-Path $dir 'models.json'
    $r = Run-PS $modelsScript @('-Registry', $reg, '-Set', 'opencode/t5', '-Status', 'cooled', '-CooldownMinutes', '5', '-Reason', 'test')
    Check 'registry-json-set-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $raw = Get-Content -LiteralPath $reg -Raw
    $parsedOk = $true
    try { $null = $raw | ConvertFrom-Json } catch { $parsedOk = $false }
    Check 'registry-valid-json' $parsedOk $raw
    $r = Run-PS $modelsScript @('-Registry', $reg, '-Get', 'opencode/t5')
    Check 'registry-get-blocked-exit1' ($r.code -eq 1 -and $r.text -match 'MODEL_BLOCKED') ("code=$($r.code) text=$($r.text)")
    $r = Run-PS $modelsScript @('-Registry', $reg, '-Get', 'opencode/never-set')
    Check 'registry-get-unknown-exit0' ($r.code -eq 0 -and $r.text -match 'MODEL_OK') ("code=$($r.code) text=$($r.text)")
    $r = Run-PS $modelsScript @('-Registry', $reg, '-List')
    Check 'registry-list-exit0' ($r.code -eq 0 -and $r.text -match '"models"') ("code=$($r.code) text=$($r.text)")

    # ---------------------------------------------------------------- case 6
    # A failed event write must not change the registry output or exit code.
    $dir = New-TestDir 'eventfail'
    $reg = Join-Path $dir 'models.json'
    $badEventDir = Join-Path $dir 'eventdir-is-a-file'
    Set-Content -LiteralPath $badEventDir -Value 'this is a file, not a directory'
    $r = Run-PS $modelsScript @('-Registry', $reg, '-Set', 'opencode/t6', '-Status', 'cooled', '-CooldownMinutes', '5', '-Reason', 'test', '-EventDir', $badEventDir)
    Check 'eventfail-set-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    Check 'eventfail-registry-exists' (Test-Path -LiteralPath $reg) $reg
    $parsedOk = $true
    try { $null = (Get-Content -LiteralPath $reg -Raw) | ConvertFrom-Json } catch { $parsedOk = $false }
    Check 'eventfail-registry-valid-json' $parsedOk 'registry parse'
    Check 'eventfail-no-events-file' (-not (Test-Path -LiteralPath (Join-Path $badEventDir 'events.jsonl'))) 'events.jsonl was created'
    $r = Run-PS $modelsScript @('-Registry', $reg, '-Get', 'opencode/t6')
    Check 'eventfail-get-exit1' ($r.code -eq 1 -and $r.text -match 'MODEL_BLOCKED') ("code=$($r.code) text=$($r.text)")
    $r = Run-PS $modelsScript @('-Registry', $reg, '-Clear', 'opencode/t6', '-EventDir', $badEventDir)
    Check 'eventfail-clear-exit0' ($r.code -eq 0) ("code=$($r.code) text=$($r.text)")
    $r = Run-PS $modelsScript @('-Registry', $reg, '-Get', 'opencode/t6')
    Check 'eventfail-clear-restores-exit0' ($r.code -eq 0 -and $r.text -match 'MODEL_OK') ("code=$($r.code) text=$($r.text)")

    if ($script:failures -gt 0) {
        Write-Output ('RESULT FAIL failures=' + $script:failures)
        exit 1
    }
    Write-Output 'RESULT PASS failures=0'
    exit 0
} finally {
    foreach ($d in $script:tempDirs) {
        if (Test-Path -LiteralPath $d) {
            Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
