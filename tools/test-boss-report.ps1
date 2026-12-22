$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$bossReport = Join-Path $root 'tools\fleet-boss-report.ps1'
$tmp = Join-Path $env:TEMP ('boss-report-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$failures = 0

function Assert-True([bool]$condition, [string]$name) {
    if ($condition) { Write-Output "PASS $name" }
    else { Write-Output "FAIL $name"; $script:failures++ }
}

function Invoke-Boss([string]$dir, [string[]]$extra) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $cliArgs = @('-Dir', $dir) + $extra
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $bossReport @cliArgs 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    [pscustomobject]@{ Exit = $code; Output = ($output -join "`n") }
}

function Write-Health([string]$dir, [int]$processId, [bool]$fresh) {
    $ts = [DateTime]::UtcNow.ToString('o')
    $obj = [ordered]@{
        ts = $ts
        mode = 'loop'
        pid = $processId
        persona = 'default'
        boss = 'web-lead'
        interval_seconds = 30
        stale_minutes = 5
    }
    [System.IO.File]::WriteAllText((Join-Path $dir 'watchdog-health.json'), ($obj | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
}

function Write-Alert([string]$dir, [string]$task) {
    $rec = [ordered]@{
        ts = [DateTime]::UtcNow.ToString('o')
        persona = 'default'
        boss = 'web-lead'
        event = 'stalled'
        severity = 'high'
        task = $task
        worker = 'hy4-flash-ops'
        model = 'opencode/beam-free'
        reason = 'stale'
        action = 'resume'
    }
    Add-Content -LiteralPath (Join-Path $dir 'boss-alerts.jsonl') -Value ($rec | ConvertTo-Json -Compress)
}

try {
    # 1. synthetic health with dead PID + one alert -> exit 0, DRYRUN printed, alert printed
    $dir1 = Join-Path $tmp 'd1'
    New-Item -ItemType Directory -Path $dir1 -Force | Out-Null
    Write-Health $dir1 99999999 $false
    Write-Alert $dir1 'job-1'
    Set-Content -LiteralPath (Join-Path $dir1 'job-1.progress') -Encoding ASCII -Value 'START 2026-01-01T00:00:00Z job-1'
    $r1 = Invoke-Boss $dir1 @('-DryRun')
    Assert-True ($r1.Exit -eq 0) 'T1 exit 0 on dead pid + alert'
    Assert-True ($r1.Output -match 'WATCHDOG_RESTART_DRYRUN') 'T2 dryrun printed'
    Assert-True ($r1.Output -match '\[BOSS ALERT\]') 'T3 alert printed'

    # 2. clean dir with fresh health -> exit 1
    $dir2 = Join-Path $tmp 'd2'
    New-Item -ItemType Directory -Path $dir2 -Force | Out-Null
    Write-Health $dir2 $PID $true
    $r2 = Invoke-Boss $dir2 @()
    Assert-True ($r2.Exit -eq 1) 'T4 clean dir exits 1'

    # 3. progress with ERROR -> exit 0 and treated as terminal (no resume action)
    $dir3 = Join-Path $tmp 'd3'
    New-Item -ItemType Directory -Path $dir3 -Force | Out-Null
    Write-Health $dir3 $PID $true
    $progress3 = Join-Path $dir3 'job-err.progress'
    Set-Content -LiteralPath $progress3 -Encoding ASCII -Value ("START 2026-01-01T00:00:00Z job-err`nERROR 2026-01-01T00:01:00Z job-err provider error: 429")
    Write-Alert $dir3 'job-err'
    $r3 = Invoke-Boss $dir3 @()
    Assert-True ($r3.Exit -eq 0) 'T5 ERROR progress exits 0'
    Assert-True ($r3.Output -match 'terminal:ERROR') 'T6 ERROR treated as terminal'
    Assert-True ($r3.Output -notmatch 'resumable') 'T7 no resume action for ERROR'

    # 4. cooldown suppression after repeated calls
    $dir4 = Join-Path $tmp 'd4'
    New-Item -ItemType Directory -Path $dir4 -Force | Out-Null
    Write-Health $dir4 99999999 $false
    # seed count=2
    $cd = [ordered]@{ last_restart = [DateTime]::UtcNow.ToString('o'); count = 2; window_start = [DateTime]::UtcNow.ToString('o') }
    [System.IO.File]::WriteAllText((Join-Path $dir4 'watchdog-restart.json'), ($cd | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    $r4a = Invoke-Boss $dir4 @('-DryRun')
    Assert-True ($r4a.Output -match 'WATCHDOG_RESTART_DRYRUN') 'T8 first repeated call dryruns'
    $r4b = Invoke-Boss $dir4 @('-DryRun')
    Assert-True ($r4b.Output -match 'WATCHDOG_RESTART_SUPPRESSED') 'T9 second repeated call suppressed'

    # 5. alive watchdog past stale_minutes threshold -> exit 0, DRYRUN printed
    $dir5 = Join-Path $tmp 'd5'
    New-Item -ItemType Directory -Path $dir5 -Force | Out-Null
    $health5 = [ordered]@{
        ts = [DateTime]::UtcNow.AddMinutes(-10).ToString('o')
        mode = 'loop'
        pid = $PID
        stale_minutes = 5
        interval_seconds = 30
    }
    [System.IO.File]::WriteAllText((Join-Path $dir5 'watchdog-health.json'), ($health5 | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    $r5 = Invoke-Boss $dir5 @('-DryRun')
    Assert-True (($r5.Exit -eq 0) -and ($r5.Output -match 'WATCHDOG_RESTART_DRYRUN')) 'T10 stale alive watchdog exits 0 with dryrun'

    # 11. -Since filters out old alert (ts=2020-01-01, since=now-1h)
    $dir11 = Join-Path $tmp 'd11'
    New-Item -ItemType Directory -Path $dir11 -Force | Out-Null
    Write-Health $dir11 $PID $true
    $alert11 = [ordered]@{
        ts = '2020-01-01T00:00:00Z'
        persona = 'default'
        boss = 'web-lead'
        event = 'stalled'
        severity = 'high'
        task = 'job-old'
        worker = 'hy4-flash-ops'
        model = 'opencode/beam-free'
        reason = 'stale'
        action = 'resume'
    }
    Add-Content -LiteralPath (Join-Path $dir11 'boss-alerts.jsonl') -Value ($alert11 | ConvertTo-Json -Compress)
    $since11 = [DateTime]::UtcNow.AddHours(-1).ToString('o')
    $r11 = Invoke-Boss $dir11 @('-Since', $since11, '-DryRun', '-Json')
    $json11 = $r11.Output | ConvertFrom-Json
    Assert-True ($r11.Exit -eq 1) 'T11 exit 1 when old alert filtered by -Since'
    Assert-True ($json11.unresolved -eq 0) 'T11 unresolved=0'
    Assert-True ($json11.needs_action -eq $false) 'T11 needs_action=false'
    Assert-True ($json11.alerts.Count -eq 0) 'T11 no alerts remain'

    # 12. -Since keeps recent alert (ts=now, since=now-1h)
    $dir12 = Join-Path $tmp 'd12'
    New-Item -ItemType Directory -Path $dir12 -Force | Out-Null
    Write-Health $dir12 $PID $true
    $alert12 = [ordered]@{
        ts = [DateTime]::UtcNow.ToString('o')
        persona = 'default'
        boss = 'web-lead'
        event = 'stalled'
        severity = 'high'
        task = 'job-new'
        worker = 'hy4-flash-ops'
        model = 'opencode/beam-free'
        reason = 'stale'
        action = 'resume'
    }
    Add-Content -LiteralPath (Join-Path $dir12 'boss-alerts.jsonl') -Value ($alert12 | ConvertTo-Json -Compress)
    $since12 = [DateTime]::UtcNow.AddHours(-1).ToString('o')
    $r12 = Invoke-Boss $dir12 @('-Since', $since12, '-DryRun', '-Json')
    $json12 = $r12.Output | ConvertFrom-Json
    Assert-True ($r12.Exit -eq 0) 'T12 exit 0 when recent alert kept by -Since'
    Assert-True ($json12.unresolved -eq 1) 'T12 unresolved=1'
    Assert-True ($json12.needs_action -eq $true) 'T12 needs_action=true'
    Assert-True ($json12.alerts.Count -eq 1) 'T12 alert present'
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Output "RESULT FAIL failures=$failures"; exit 1 }
Write-Output 'RESULT PASS failures=0'
exit 0
