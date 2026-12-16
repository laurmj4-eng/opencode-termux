[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$script = Join-Path $PSScriptRoot 'fleet-events.ps1'
$schemaPath = Join-Path $PSScriptRoot 'fleet-events.schema.json'
$failures = 0

function New-TestDir {
    $d = Join-Path $env:TEMP ('fleet-ev-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $d -Force | Out-Null
    return $d
}

function Remove-TestDir([string]$d) {
    if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
}

function Invoke-Events([string]$d, [string[]]$Params) {
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script, '-Dir', $d)
    # PowerShell 5.1 does not escape embedded double quotes when building a native
    # command line, so escape them for the child process command-line parser.
    $escaped = @($Params | ForEach-Object { $_ -replace '"', '\"' })
    $all += $escaped
    $output = & powershell @all 2>&1
    $code = $LASTEXITCODE
    return [pscustomobject]@{ Out = @($output); Code = $code }
}

function Report([string]$name, [bool]$ok) {
    if ($ok) {
        Write-Output "PASS $name"
    } else {
        Write-Output "FAIL $name"
        $script:failures++
    }
}

function AppendEvent([string]$d, [string]$eventName, [string]$eventId) {
    return Invoke-Events $d @('-Append', '-Event', $eventName, '-EventId', $eventId)
}

# 1. append creates file
$d = New-TestDir
try {
    $r = AppendEvent $d 'job.created' 'e1'
    $log = Join-Path $d 'events.jsonl'
    Report 'append-creates-file' (($r.Code -eq 0) -and (Test-Path -LiteralPath $log))
} finally { Remove-TestDir $d }

# 2. two appends = two lines
$d = New-TestDir
try {
    $r1 = AppendEvent $d 'job.created' 'e1'
    $r2 = AppendEvent $d 'job.done' 'e2'
    $log = Join-Path $d 'events.jsonl'
    $lines = @(Get-Content -LiteralPath $log)
    Report 'two-appends-two-lines' (($r1.Code -eq 0) -and ($r2.Code -eq 0) -and ($lines.Count -eq 2))
} finally { Remove-TestDir $d }

# 3. duplicate event_id is not appended and exit 0
$d = New-TestDir
try {
    $r1 = AppendEvent $d 'job.created' 'dup1'
    $r2 = AppendEvent $d 'job.created' 'dup1'
    $log = Join-Path $d 'events.jsonl'
    $lines = @(Get-Content -LiteralPath $log)
    $msg = ($r2.Out -join ' ')
    Report 'duplicate-not-appended' (($r1.Code -eq 0) -and ($r2.Code -eq 0) -and ($lines.Count -eq 1) -and ($msg -match 'EVENT_DUPLICATE event_id=dup1'))
} finally { Remove-TestDir $d }

# 4. invalid event rejected
$d = New-TestDir
try {
    $r = AppendEvent $d 'bogus.event' 'bad1'
    $log = Join-Path $d 'events.jsonl'
    Report 'invalid-event-rejected' (($r.Code -eq 1) -and (-not (Test-Path -LiteralPath $log)))
} finally { Remove-TestDir $d }

# 5. newline in detail rejected
$d = New-TestDir
try {
    $r = Invoke-Events $d @('-Append', '-Event', 'job.created', '-EventId', 'nl1', '-Detail', "a`nb")
    Report 'newline-detail-rejected' ($r.Code -eq 1)
} finally { Remove-TestDir $d }

# 6. -AppendJson works
$d = New-TestDir
try {
    $json = '{"ts":"2026-01-01T00:00:00Z","event":"job.done","event_id":"aj1","job_id":"j1"}'
    $r = Invoke-Events $d @('-AppendJson', $json)
    $log = Join-Path $d 'events.jsonl'
    $lines = @(Get-Content -LiteralPath $log)
    Report 'appendjson-works' (($r.Code -eq 0) -and ($lines.Count -eq 1) -and ($lines[0] -match '"event_id":"aj1"'))
} finally { Remove-TestDir $d }

# 7. -Validate passes clean log
$d = New-TestDir
try {
    $null = AppendEvent $d 'job.created' 'v1'
    $null = AppendEvent $d 'job.done' 'v2'
    $r = Invoke-Events $d @('-Validate')
    $msg = ($r.Out -join ' ')
    Report 'validate-clean' (($r.Code -eq 0) -and ($msg -match 'EVENT_VALID count=2'))
} finally { Remove-TestDir $d }

# 8. -Validate rejects corrupt line with line number
$d = New-TestDir
try {
    $null = AppendEvent $d 'job.created' 'v1'
    $log = Join-Path $d 'events.jsonl'
    [IO.File]::AppendAllText($log, "not json`n", (New-Object System.Text.UTF8Encoding($false)))
    $r = Invoke-Events $d @('-Validate')
    $msg = ($r.Out -join ' ')
    Report 'validate-corrupt-line' (($r.Code -eq 1) -and ($msg -match 'EVENT_INVALID line=2'))
} finally { Remove-TestDir $d }

# 9. -Tail returns last N
$d = New-TestDir
try {
    $null = AppendEvent $d 'job.created' 't1'
    $null = AppendEvent $d 'job.step' 't2'
    $null = AppendEvent $d 'job.done' 't3'
    $r = Invoke-Events $d @('-Tail', '2')
    $lines = @($r.Out)
    Report 'tail-last-n' (($r.Code -eq 0) -and ($lines.Count -eq 2) -and ($lines[1] -match '"event_id":"t3"'))
} finally { Remove-TestDir $d }

# 10. -Since / -JobIdFilter filter
$d = New-TestDir
try {
    $j1 = '{"ts":"2026-01-01T00:00:00Z","event":"job.created","event_id":"s1","job_id":"A"}'
    $j2 = '{"ts":"2026-02-01T00:00:00Z","event":"job.done","event_id":"s2","job_id":"B"}'
    $null = Invoke-Events $d @('-AppendJson', $j1)
    $null = Invoke-Events $d @('-AppendJson', $j2)
    $r = Invoke-Events $d @('-Since', '2026-02-01T00:00:00Z', '-JobIdFilter', 'B')
    $lines = @($r.Out)
    Report 'since-jobid-filter' (($r.Code -eq 0) -and ($lines.Count -eq 1) -and ($lines[0] -match '"event_id":"s2"'))
} finally { Remove-TestDir $d }

# 11. -AppendFile appends a batch and skips duplicate IDs
$d = New-TestDir
try {
    $batch = Join-Path $d 'batch.jsonl'
    $body = @(
        '{"ts":"2026-01-01T00:00:00Z","event":"job.created","event_id":"b1"}',
        '{"ts":"2026-01-01T00:00:01Z","event":"job.done","event_id":"b2"}',
        '{"ts":"2026-01-01T00:00:02Z","event":"job.created","event_id":"b1"}'
    ) -join "`n"
    [IO.File]::WriteAllText($batch, ($body + "`n"), (New-Object System.Text.UTF8Encoding($false)))
    $r = Invoke-Events $d @('-AppendFile', $batch)
    $lines = @(Get-Content -LiteralPath (Join-Path $d 'events.jsonl'))
    $msg = ($r.Out -join ' ')
    Report 'appendfile-batch' (($r.Code -eq 0) -and ($lines.Count -eq 2) -and ($msg -match 'EVENT_BATCH_APPENDED appended=2 duplicate=1 invalid=0'))
} finally { Remove-TestDir $d }

# 12. -AppendFile reports invalid lines and exits 1
$d = New-TestDir
try {
    $batch = Join-Path $d 'bad.jsonl'
    [IO.File]::WriteAllText($batch, ("not json`n"), (New-Object System.Text.UTF8Encoding($false)))
    $r = Invoke-Events $d @('-AppendFile', $batch)
    $msg = ($r.Out -join ' ')
    Report 'appendfile-invalid' (($r.Code -eq 1) -and ($msg -match 'EVENT_INVALID line=1 reason=json-parse') -and ($msg -match 'EVENT_BATCH_APPENDED appended=0'))
} finally { Remove-TestDir $d }

# 13. schema file parses as JSON and has required fields
try {
    $schema = Get-Content -LiteralPath $schemaPath -Raw | ConvertFrom-Json
    $req = @($schema.required)
    $enumCount = @($schema.properties.event.enum).Count
    $ok = ($schema.'$schema' -match 'draft-07') -and
          ($req -contains 'ts') -and ($req -contains 'event') -and ($req -contains 'event_id') -and
          ($enumCount -ge 15)
    Report 'schema-json-required' $ok
} catch {
    Report 'schema-json-required' $false
}

if ($failures -eq 0) {
    Write-Output 'RESULT PASS failures=0'
    exit 0
} else {
    Write-Output "RESULT FAIL failures=$failures"
    exit 1
}
