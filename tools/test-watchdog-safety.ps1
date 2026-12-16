$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$watchdog = Join-Path $root 'tools\fleet-progress-watchdog.ps1'
$startScript = Join-Path $root 'tools\start-fleet-progress-watchdog.ps1'
$tmp = Join-Path $env:TEMP ('oc-p0-watchdog-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$failures = 0
$bg = $null

function Write-Result([bool]$ok, [string]$name, [string]$detail = '') {
    if ($ok) {
        Write-Output ("PASS " + $name)
    } else {
        $msg = "FAIL " + $name
        if ($detail) { $msg += " :: " + $detail }
        Write-Output $msg
        $script:failures++
    }
}

function Invoke-WatchdogOnce([hashtable]$ht) {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $watchdog)
    foreach ($k in @($ht.Keys)) {
        $v = $ht[$k]
        if ($v -is [bool]) { if ($v) { $argList += ('-' + $k) } }
        elseif ($v -is [System.Management.Automation.SwitchParameter]) { if ($v.IsPresent) { $argList += ('-' + $k) } }
        elseif ($null -ne $v -and [string]$v -ne '') { $argList += ('-' + $k); $argList += [string]$v }
    }
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $out = & powershell.exe @argList 2>&1
    $exit = $LASTEXITCODE
    $ErrorActionPreference = $prev
    [pscustomobject]@{ Exit = $exit; Output = (($out | ForEach-Object { $_.ToString() }) -join "`n") }
}

try {
    # Synthetic meta+progress with old STEP
    $task = 'old-plan-job'
    $progress = Join-Path $tmp ($task + '.progress')
    $meta = Join-Path $tmp ($task + '.meta.json')
    $oldTs = [DateTime]::UtcNow.AddHours(-5).ToString('o')
    [System.IO.File]::WriteAllText($progress, "START $oldTs $task`r`nSTEP 1 $oldTs doing-work`r`n", (New-Object System.Text.UTF8Encoding($false)))
    (Get-Item -LiteralPath $progress).LastWriteTimeUtc = [DateTime]::UtcNow.AddHours(-5)
    $metaObj = [ordered]@{ task_id = $task; plan_id = 'piso86'; created_at = $oldTs; worker = 'w1'; model = 'm1'; target = 't'; slice = 's' }
    [System.IO.File]::WriteAllText($meta, ($metaObj | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    (Get-Item -LiteralPath $meta).LastWriteTimeUtc = [DateTime]::UtcNow.AddHours(-5)

    $stalls = Join-Path $tmp 'stalls.jsonl'
    $alerts = Join-Path $tmp 'boss-alerts.jsonl'
    $inbox = Join-Path $tmp 'boss-inbox.md'
    $health = Join-Path $tmp 'watchdog-health.json'
    $log = Join-Path $tmp 'watchdog.log'

    # Scan with -Since in the future and -NoFallback -> 0 stalls
    $future = [DateTime]::UtcNow.AddMinutes(10).ToString('o')
    $r1 = Invoke-WatchdogOnce @{ Dir = $tmp; Once = $true; Since = $future; StaleMinutes = 1; StallLog = $stalls; AlertFile = $alerts; InboxFile = $inbox; HealthFile = $health; LogFile = $log; Quiet = $true }
    $stallCount1 = 0
    if (Test-Path -LiteralPath $stalls) { $stallCount1 = @(Get-Content -LiteralPath $stalls | Where-Object { ([string]$_).Trim() }).Count }
    Write-Result ($stallCount1 -eq 0) 'future-since-no-stalls' ("count=$stallCount1 exit=$($r1.Exit)")

    # Scan with -Since 2000-01-01 -> 1 stall
    $r2 = Invoke-WatchdogOnce @{ Dir = $tmp; Once = $true; Since = '2000-01-01T00:00:00Z'; StaleMinutes = 1; StallLog = $stalls; AlertFile = $alerts; InboxFile = $inbox; HealthFile = $health; LogFile = $log; Quiet = $true }
    $stallCount2 = 0
    if (Test-Path -LiteralPath $stalls) { $stallCount2 = @(Get-Content -LiteralPath $stalls | Where-Object { ([string]$_).Trim() }).Count }
    Write-Result ($stallCount2 -eq 1) 'old-since-one-stall' ("count=$stallCount2 exit=$($r2.Exit)")

    # Run same scan again -> still exactly 1 stall line (idempotent)
    $r3 = Invoke-WatchdogOnce @{ Dir = $tmp; Once = $true; Since = '2000-01-01T00:00:00Z'; StaleMinutes = 1; StallLog = $stalls; AlertFile = $alerts; InboxFile = $inbox; HealthFile = $health; LogFile = $log; Quiet = $true }
    $stallCount3 = 0
    if (Test-Path -LiteralPath $stalls) { $stallCount3 = @(Get-Content -LiteralPath $stalls | Where-Object { ([string]$_).Trim() }).Count }
    Write-Result ($stallCount3 -eq 1) 'idempotent-stall-append' ("count=$stallCount3 exit=$($r3.Exit)")

    # Lock test: launch one watchdog in background with short interval, run start script again -> WATCHDOG_ALREADY_RUNNING
    $lockDir = Join-Path $tmp 'locktest'
    New-Item -ItemType Directory -Path $lockDir -Force | Out-Null
    $bgArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $watchdog, '-Dir', $lockDir, '-IntervalSeconds', '2', '-StaleMinutes', '60', '-Quiet')
    $bg = Start-Process -FilePath 'powershell.exe' -ArgumentList $bgArgs -WindowStyle Hidden -PassThru
    $lockPath = Join-Path $lockDir 'watchdog.lock'
    $locked = $false
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 250
        if (Test-Path -LiteralPath $lockPath) {
            try {
                $fs = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
                $fs.Dispose()
            } catch [System.IO.IOException] { $locked = $true; break }
        }
    }
    Write-Result $locked 'background-lock-acquired' ("lock=$lockPath")

    $startOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $startScript -Dir $lockDir -IntervalSeconds 2 -StaleMinutes 60 -Quiet 2>&1
    $startText = (($startOut | ForEach-Object { [string]$_ }) -join "`n")
    Write-Result ($startText -match 'WATCHDOG_ALREADY_RUNNING') 'start-detects-live-lock' ($startText.Trim())

    # Stop background process and clean up
    if ($bg -and -not $bg.HasExited) {
        try { Stop-Process -Id $bg.Id -Force -ErrorAction SilentlyContinue } catch { }
        try { $bg.WaitForExit(5000) | Out-Null } catch { }
    }
    Start-Sleep -Milliseconds 300
    $lockReleased = $true
    if (Test-Path -LiteralPath $lockPath) {
        try {
            $fs = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            $fs.Dispose()
            $lockReleased = $true
        } catch [System.IO.IOException] { $lockReleased = $false }
    }
    Write-Result $lockReleased 'background-lock-released' ("released=$lockReleased")

} catch {
    Write-Output ("FAIL test-exception :: " + $_.Exception.Message)
    if ($_.Exception.ErrorRecord) { Write-Output ("FAIL test-exception-detail :: " + ($_.Exception.ErrorRecord | Out-String -Width 400).Trim()) }
    Write-Output ("FAIL test-exception-stack :: " + ($_.ScriptStackTrace -replace "`r?`n", ' | '))
    $failures++
} finally {
    if ($bg -and -not $bg.HasExited) {
        try { Stop-Process -Id $bg.Id -Force -ErrorAction SilentlyContinue } catch { }
    }
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -gt 0) {
    Write-Output ("RESULT FAIL failures=" + $failures)
    exit 1
}
Write-Output 'RESULT PASS failures=0'
exit 0
