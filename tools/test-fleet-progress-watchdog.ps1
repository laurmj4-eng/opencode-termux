$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$heartbeat = Join-Path $root 'tools/fleet-heartbeat.ps1'
$jobTool = Join-Path $root 'tools\fleet-job.ps1'
$watchdog = Join-Path $root 'tools\fleet-progress-watchdog.ps1'
$fallbackTool = Join-Path $root 'tools\fleet-fallback.ps1'
$launcher = Join-Path $root 'tools\start-fleet-progress-watchdog.ps1'
$bossReport = Join-Path $root 'tools\fleet-boss-report.ps1'
$tmp = Join-Path $env:TEMP ('fleet-progress-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$failures = 0
$savedPersona = $env:CYBERSTRIKE_PERSONA
Remove-Item Env:\CYBERSTRIKE_PERSONA -ErrorAction SilentlyContinue

function Assert-True([bool]$condition, [string]$name) {
    if ($condition) { Write-Output "PASS $name" }
    else { Write-Output "FAIL $name"; $script:failures++ }
}

function Invoke-Child([string]$script, [string[]]$arguments) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script @arguments 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    [pscustomobject]@{ Exit = $code; Output = ($output -join "`n") }
}

function Get-Events([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    return @(Get-Content -LiteralPath $path | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}

function Get-LineCount([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return 0 }
    return @(Get-Content -LiteralPath $path | Where-Object { $_.Trim() }).Count
}

function Set-Age([string]$path, [int]$minutes) {
    Set-ItemProperty -LiteralPath $path -Name LastWriteTimeUtc -Value ([DateTime]::UtcNow.AddMinutes(-$minutes))
}

function New-FleetDir([string]$name) {
    $path = Join-Path $tmp $name
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    return $path
}

$hook = Join-Path $tmp 'hook.ps1'
Set-Content -LiteralPath $hook -Encoding ASCII -Value @'
param([string]$TaskId, [string]$Progress, [string]$OutFile)
Add-Content -LiteralPath $OutFile -Value ($TaskId + "|" + (Split-Path -Leaf $Progress))
'@

$slowHook = Join-Path $tmp 'slow-hook.ps1'
Set-Content -LiteralPath $slowHook -Encoding ASCII -Value @'
param([string]$TaskId, [string]$Progress, [string]$OutFile)
Start-Sleep -Seconds 5
Add-Content -LiteralPath $OutFile -Value ("slow:" + $TaskId)
'@

$hookOut = Join-Path $tmp 'hook-fired.txt'

try {
    # A. heartbeat writer contract
    $dirA = New-FleetDir 'a'
    $start = Invoke-Child $heartbeat @('-TaskId', 'job-a', '-Event', 'START', '-Dir', $dirA, '-Model', 'opencode/test-free', '-Objective', 'test slice')
    $progressA = Join-Path $dirA 'job-a.progress'
    Assert-True ($start.Exit -eq 0) 'A1 START exits 0'
    Assert-True (Test-Path -LiteralPath $progressA) 'A2 progress file created'
    $bytes = [IO.File]::ReadAllBytes($progressA)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191)
    Assert-True (-not $hasBom) 'A3 progress file has no UTF-8 BOM'
    $lines = @(Get-Content -LiteralPath $progressA)
    Assert-True ($lines[0] -match '^START\s+\S+\s+job-a') 'A4 START line shape'
    $step1 = Invoke-Child $heartbeat @('-TaskId', 'job-a', '-Event', 'STEP', '-Dir', $dirA, '-Command', 'nmap -sV 127.0.0.1')
    Assert-True ($step1.Exit -eq 0) 'A5 STEP exits 0'
    $multiLineCommand = "curl -s http://127.0.0.1/`r`nsecond line"
    $step2 = Invoke-Child $heartbeat @('-TaskId', 'job-a', '-Event', 'STEP', '-Dir', $dirA, '-Command', $multiLineCommand)
    Assert-True ($step2.Exit -eq 0) 'A6 second STEP exits 0'
    $lines = @(Get-Content -LiteralPath $progressA)
    Assert-True ($lines[1] -match '^STEP 1\s') 'A7 first STEP is numbered 1'
    Assert-True ($lines[2] -match '^STEP 2\s') 'A8 second STEP is numbered 2'
    Assert-True (($lines | Measure-Object).Count -eq 3) 'A9 multiline command stays one line'
    $done = Invoke-Child $heartbeat @('-TaskId', 'job-a', '-Event', 'DONE', '-Dir', $dirA)
    Assert-True ($done.Exit -eq 0) 'A10 DONE exits 0'
    $lines = @(Get-Content -LiteralPath $progressA)
    Assert-True ($lines[-1] -match '^DONE\s') 'A11 DONE line shape'

    # B. stall lifecycle, dedup, resume, two-failure block, terminal
    $dirB = New-FleetDir 'b'
    $progressB = Join-Path $dirB 'job-b.progress'
    Invoke-Child $heartbeat @('-TaskId', 'job-b', '-Event', 'START', '-Dir', $dirB, '-Model', 'opencode/stalled-free') | Out-Null
    $fallbackFileB = Join-Path $dirB 'fallback-command.txt'
    Set-Content -LiteralPath $fallbackFileB -Encoding ASCII -Value ('& ' + $hook + ' -TaskId {task} -Progress {progress} -OutFile ' + $hookOut)
    $stallLogB = Join-Path $dirB 'stalls.jsonl'
    $logB = Join-Path $dirB 'watchdog.log'
    $baseArgsB = @('-Dir', $dirB, '-Once', '-StaleMinutes', '5', '-FallbackCommandFile', $fallbackFileB, '-FallbackTimeoutSeconds', '10', '-StallLog', $stallLogB, '-LogFile', $logB)

    $fresh = Invoke-Child $watchdog $baseArgsB
    Assert-True ($fresh.Exit -eq 2) 'B1 fresh progress is healthy (exit 2)'
    Assert-True ((Get-Events $stallLogB).Count -eq 0) 'B2 fresh progress emits no event'

    Set-Age $progressB 10
    $stall1 = Invoke-Child $watchdog $baseArgsB
    $events = @(Get-Events $stallLogB)
    Assert-True ($stall1.Exit -eq 0) 'B3 stale progress triggers action (exit 0)'
    Assert-True ((@($events | Where-Object { $_.event -eq 'stalled' })).Count -eq 1) 'B4 one stalled event'
    $firstStall = $events | Where-Object { $_.event -eq 'stalled' } | Select-Object -First 1
    Assert-True ($firstStall.fallback -eq 'ran') 'B5 fallback ran'
    Assert-True ((Get-LineCount $hookOut) -eq 1) 'B6 hook fired once'
    Assert-True (Test-Path -LiteralPath (Join-Path $dirB 'job-b.stalled')) 'B7 .stalled marker written'

    $afterFirst = (Get-Events $stallLogB).Count
    $stallAgain = Invoke-Child $watchdog $baseArgsB
    Assert-True ($stallAgain.Exit -eq 2) 'B8 identical stale scan is suppressed (exit 2)'
    Assert-True ((Get-Events $stallLogB).Count -eq $afterFirst) 'B9 no duplicate event'
    Assert-True ((Get-LineCount $hookOut) -eq 1) 'B10 no duplicate fallback'

    Invoke-Child $heartbeat @('-TaskId', 'job-b', '-Event', 'STEP', '-Dir', $dirB, '-Command', 'id') | Out-Null
    $resume = Invoke-Child $watchdog $baseArgsB
    Assert-True ($resume.Exit -eq 0) 'B11 activity after stall emits action'
    Assert-True ((@((Get-Events $stallLogB) | Where-Object { $_.event -eq 'resumed' })).Count -eq 1) 'B12 resumed event'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $dirB 'job-b.stalled'))) 'B13 marker removed on resume'

    Set-Age $progressB 9
    $stall2 = Invoke-Child $watchdog $baseArgsB
    $stalls = @((Get-Events $stallLogB) | Where-Object { $_.event -eq 'stalled' })
    Assert-True ($stall2.Exit -eq 0) 'B14 second stall triggers'
    Assert-True ($stalls.Count -eq 2) 'B15 two stalled events'
    Assert-True ($stalls[-1].attempt -eq 2) 'B16 second attempt recorded'
    Assert-True ((Get-LineCount $hookOut) -eq 2) 'B17 second fallback fired'

    Invoke-Child $heartbeat @('-TaskId', 'job-b', '-Event', 'STEP', '-Dir', $dirB, '-Command', 'whoami') | Out-Null
    Invoke-Child $watchdog $baseArgsB | Out-Null
    Set-Age $progressB 8
    $blocked = Invoke-Child $watchdog $baseArgsB
    $blockedEvents = @((Get-Events $stallLogB) | Where-Object { $_.event -eq 'blocked' })
    Assert-True ($blocked.Exit -eq 0) 'B18 third stall returns action'
    Assert-True ($blockedEvents.Count -eq 1) 'B19 blocked event emitted'
    Assert-True ($blockedEvents[0].reason -eq 'models exhausted') 'B20 blocked reason'
    Assert-True ((Get-LineCount $hookOut) -eq 2) 'B21 no third fallback'

    Invoke-Child $heartbeat @('-TaskId', 'job-b', '-Event', 'DONE', '-Dir', $dirB) | Out-Null
    $terminal = Invoke-Child $watchdog $baseArgsB
    $terminalEvents = @((Get-Events $stallLogB) | Where-Object { $_.event -eq 'terminal' })
    Assert-True ($terminal.Exit -eq 0) 'B22 terminal transition returns action'
    Assert-True ($terminalEvents.Count -eq 1) 'B23 terminal event'
    Assert-True ((@((Get-Events $stallLogB) | Where-Object { $_.event -eq 'stalled' })).Count -eq 2) 'B24 no stall after DONE'

    # C. LIMIT is a boss alert, not a stall
    $dirC = New-FleetDir 'c'
    Invoke-Child $heartbeat @('-TaskId', 'job-c', '-Event', 'START', '-Dir', $dirC) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-c', '-Event', 'LIMIT', '-Dir', $dirC, '-Detail', 'step 3 of 5: usage limit reached') | Out-Null
    $progressC = Join-Path $dirC 'job-c.progress'
    Set-Age $progressC 10
    $stallLogC = Join-Path $dirC 'stalls.jsonl'
    $baseArgsC = @('-Dir', $dirC, '-Once', '-StaleMinutes', '5', '-StallLog', $stallLogC, '-LogFile', (Join-Path $dirC 'watchdog.log'))
    $limitRun = Invoke-Child $watchdog $baseArgsC
    Assert-True ($limitRun.Exit -eq 0) 'C1 LIMIT emits a boss alert'
    $limitEvents = @((Get-Events $stallLogC) | Where-Object { $_.event -eq 'limit' })
    Assert-True ($limitEvents.Count -eq 1) 'C2 LIMIT event recorded'
    Assert-True ((@((Get-Events $stallLogC) | Where-Object { $_.event -eq 'stalled' })).Count -eq 0) 'C3 LIMIT is not a stall'
    $alertsC = @(Get-Events (Join-Path $dirC 'boss-alerts.jsonl'))
    Assert-True ($alertsC.Count -eq 1) 'C4 boss alert written'
    Assert-True ($alertsC[0].event -eq 'limit') 'C5 boss alert event=limit'
    Assert-True ($alertsC[0].reason -eq 'limit:provider-quota') 'C6 limit detail is classified'
    Assert-True ($alertsC[0].boss -eq 'hacker') 'C7 default boss is hacker'
    $limitAgain = Invoke-Child $watchdog $baseArgsC
    Assert-True ($limitAgain.Exit -eq 2) 'C8 LIMIT alert is deduped'
    Assert-True ((@(Get-Events $stallLogC)).Count -eq 1) 'C9 no duplicate limit event'

    # D. clock skew guard
    $dirD = New-FleetDir 'd'
    Invoke-Child $heartbeat @('-TaskId', 'job-d', '-Event', 'START', '-Dir', $dirD) | Out-Null
    $progressD = Join-Path $dirD 'job-d.progress'
    Set-ItemProperty -LiteralPath $progressD -Name LastWriteTimeUtc -Value ([DateTime]::UtcNow.AddMinutes(10))
    $clockRun = Invoke-Child $watchdog @('-Dir', $dirD, '-Once', '-StaleMinutes', '5', '-StallLog', (Join-Path $dirD 'stalls.jsonl'), '-LogFile', (Join-Path $dirD 'watchdog.log'))
    Assert-True ($clockRun.Exit -eq 2) 'D1 future mtime is not stale'
    Assert-True ((Get-Content -LiteralPath (Join-Path $dirD 'watchdog.log') -Raw) -match 'CLOCK_BACK') 'D2 clock-back logged'

    # E. fallback timeout is bounded
    $dirE = New-FleetDir 'e'
    Invoke-Child $heartbeat @('-TaskId', 'job-e', '-Event', 'START', '-Dir', $dirE) | Out-Null
    $progressE = Join-Path $dirE 'job-e.progress'
    Set-Age $progressE 10
    $slowFile = Join-Path $dirE 'fallback-command.txt'
    Set-Content -LiteralPath $slowFile -Encoding ASCII -Value ('& ' + $slowHook + ' -TaskId {task} -Progress {progress} -OutFile ' + $hookOut)
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $timeoutRun = Invoke-Child $watchdog @('-Dir', $dirE, '-Once', '-StaleMinutes', '5', '-FallbackCommandFile', $slowFile, '-FallbackTimeoutSeconds', '1', '-StallLog', (Join-Path $dirE 'stalls.jsonl'), '-LogFile', (Join-Path $dirE 'watchdog.log'))
    $stopwatch.Stop()
    $timeoutEvent = @((Get-Events (Join-Path $dirE 'stalls.jsonl')) | Where-Object { $_.event -eq 'stalled' }) | Select-Object -First 1
    Assert-True ($timeoutRun.Exit -eq 0) 'E1 timeout stall still returns action'
    Assert-True ($timeoutEvent.fallback -eq 'timeout') 'E2 fallback status timeout'
    Assert-True ($stopwatch.Elapsed.TotalSeconds -lt 20) 'E3 watchdog did not hang on slow hook'

    # F. dispatch meta and resume prompt
    $dirF = New-FleetDir 'f'
    $jobMeta = Invoke-Child $jobTool @('-TaskId', 'job-f', '-Target', '127.0.0.1', '-Slice', 'check /admin auth', '-TaskSessionId', 'ses_test_f', '-Worker', 'web-app', '-Model', 'opencode/beam-free', '-FallbackChain', 'hy4-flash-ops/opencode/beam-free,iceman-ops/opencode/iceman-free', '-Dir', $dirF)
    $metaF = Join-Path $dirF 'job-f.meta.json'
    Assert-True ($jobMeta.Exit -eq 0) 'F1 fleet-job exits 0'
    Assert-True (Test-Path -LiteralPath $metaF) 'F2 meta created'
    $meta = Get-Content -LiteralPath $metaF -Raw | ConvertFrom-Json
    Assert-True ($meta.task_id -eq 'ses_test_f') 'F3 meta records task_id'
    Assert-True (@($meta.fallback_chain).Count -eq 2) 'F4 meta records fallback chain'
    Invoke-Child $heartbeat @('-TaskId', 'job-f', '-Event', 'START', '-Dir', $dirF) | Out-Null
    $progressF = Join-Path $dirF 'job-f.progress'
    $dry1 = Invoke-Child $fallbackTool @('-TaskId', 'job-f', '-Progress', $progressF, '-Meta', $metaF, '-Dir', $dirF, '-Attempt', '1', '-DryRun')
    Assert-True ($dry1.Exit -eq 0) 'F5 dry-run exits 0'
    Assert-True ($dry1.Output -match 'worker=hy4-flash-ops') 'F6 first hop is hy4-flash-ops'
    Assert-True ($dry1.Output -match 'lastStep=0') 'F7 dry-run reports no steps'
    $dry2 = Invoke-Child $fallbackTool @('-TaskId', 'job-f', '-Progress', $progressF, '-Meta', $metaF, '-Dir', $dirF, '-Attempt', '2', '-DryRun')
    Assert-True ($dry2.Output -match 'worker=iceman-ops') 'F8 second hop is iceman-ops'
    Invoke-Child $heartbeat @('-TaskId', 'job-f', '-Event', 'DONE', '-Dir', $dirF) | Out-Null
    $dry3 = Invoke-Child $fallbackTool @('-TaskId', 'job-f', '-Progress', $progressF, '-Meta', $metaF, '-Dir', $dirF, '-Attempt', '1', '-DryRun')
    Assert-True ($dry3.Output -match '\[SKIP\]') 'F9 DONE job is skipped'

    # R. job registration rejects duplicates, trailing dots, and orphan progress
    $dirR = New-FleetDir 'r'
    $r1 = Invoke-Child $jobTool @('-TaskId', 'job-r', '-Target', '127.0.0.1', '-Slice', 'slice r', '-Worker', 'hy4-flash-ops', '-Model', 'opencode/beam-free', '-Dir', $dirR)
    Assert-True ($r1.Exit -eq 0) 'R1 initial job registration exits 0'
    $metaR = Join-Path $dirR 'job-r.meta.json'
    $r2 = Invoke-Child $jobTool @('-TaskId', 'job-r', '-Target', '127.0.0.2', '-Slice', 'slice r', '-Worker', 'hy4-flash-ops', '-Model', 'opencode/beam-free', '-Dir', $dirR)
    $metaAfterR2 = Get-Content -LiteralPath $metaR -Raw | ConvertFrom-Json
    Assert-True ($r2.Exit -ne 0) 'R2 duplicate registration rejected'
    Assert-True ($r2.Output -match 'duplicate task') 'R3 duplicate reason is explicit'
    Assert-True ([string]$metaAfterR2.target -eq '127.0.0.1') 'R4 rejected duplicate does not overwrite meta'
    $r5 = Invoke-Child $jobTool @('-TaskId', 'job-r', '-TaskSessionId', 'ses_r_1', '-Target', '127.0.0.1', '-Slice', 'slice r', '-Worker', 'hy4-flash-ops', '-Model', 'opencode/beam-free', '-Dir', $dirR)
    $metaAfterR5 = Get-Content -LiteralPath $metaR -Raw | ConvertFrom-Json
    Assert-True ($r5.Exit -eq 0) 'R5 session binding update exits 0'
    Assert-True ([string]$metaAfterR5.task_id -eq 'ses_r_1') 'R6 session binding recorded'
    $r7 = Invoke-Child $jobTool @('-TaskId', 'job-r', '-TaskSessionId', 'ses_r_2', '-Target', '127.0.0.1', '-Slice', 'slice r', '-Worker', 'hy4-flash-ops', '-Model', 'opencode/beam-free', '-Dir', $dirR)
    Assert-True ($r7.Exit -ne 0) 'R7 conflicting session binding rejected'
    $r8 = Invoke-Child $jobTool @('-TaskId', 'job-r.', '-Target', '127.0.0.1', '-Slice', 'slice r', '-Dir', $dirR)
    Assert-True ($r8.Exit -ne 0) 'R8 trailing-dot job id rejected'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $dirR 'job-r..meta.json'))) 'R9 trailing-dot id creates no split meta'
    $r17 = Invoke-Child $heartbeat @('-TaskId', 'job-r.', '-Event', 'START', '-Dir', $dirR)
    Assert-True ($r17.Exit -ne 0) 'R17 heartbeat rejects trailing-dot task id'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $dirR 'job-r..progress'))) 'R18 heartbeat creates no split progress key'
    $dirR2 = New-FleetDir 'r2'
    Set-Content -LiteralPath (Join-Path $dirR2 'job-orphan.progress') -Encoding ASCII -Value 'START fixture'
    $r10 = Invoke-Child $jobTool @('-TaskId', 'job-orphan', '-Target', '127.0.0.1', '-Slice', 'slice r', '-Dir', $dirR2)
    Assert-True ($r10.Exit -ne 0) 'R10 orphan progress without meta rejected'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $dirR2 'job-orphan.meta.json'))) 'R11 orphan progress is not adopted'
    $r12 = Invoke-Child $jobTool @('-TaskId', 'job-r', '-Target', '127.0.0.3', '-Slice', 'slice r', '-Force', '-Dir', $dirR)
    $metaAfterR12 = Get-Content -LiteralPath $metaR -Raw | ConvertFrom-Json
    Assert-True ($r12.Exit -eq 0) 'R12 force replacement exits 0'
    Assert-True ([string]$metaAfterR12.target -eq '127.0.0.3') 'R13 force replacement updates meta'
    Assert-True (-not ($metaAfterR12.PSObject.Properties.Name -contains 'task_id')) 'R14 force replacement without session clears stale task_id'
    $r15 = Invoke-Child $jobTool @('-TaskId', 'job-r', '-TaskSessionId', 'ses_r_1', '-Target', '127.0.0.4', '-Slice', 'slice r', '-Worker', 'hy4-flash-ops', '-Model', 'opencode/beam-free', '-Dir', $dirR)
    Assert-True ($r15.Exit -ne 0) 'R15 identity mismatch rejected'
    Assert-True ($r15.Output -match 'identity mismatch') 'R16 identity mismatch reason is explicit'

    # G. launcher wires the fallback script and stops cleanly
    $dirG = New-FleetDir 'g'
    $startG = Invoke-Child $launcher @('-Dir', $dirG, '-IntervalSeconds', '60', '-StaleMinutes', '60', '-UseFallbackScript')
    Assert-True ($startG.Exit -eq 0) 'G1 launcher exits 0'
    Assert-True ($startG.Output -match 'WATCHDOG_PID=\d+') 'G2 launcher reports pid'
    Assert-True (Test-Path -LiteralPath (Join-Path $dirG 'watchdog.pid')) 'G3 pid file written'
    $healthG = Join-Path $dirG 'watchdog-health.json'
    for ($i = 0; $i -lt 50 -and -not (Test-Path -LiteralPath $healthG); $i++) { Start-Sleep -Milliseconds 100 }
    $fallbackText = Get-Content -LiteralPath (Join-Path $dirG 'fallback-command.txt') -Raw
    Assert-True ($fallbackText -match 'fleet-fallback\.ps1') 'G4 fallback script wired'
    Assert-True ($fallbackText -match '\{task\}.*\{progress\}.*\{meta\}.*\{attempt\}') 'G5 placeholders present'
    $stopG = Invoke-Child $launcher @('-Dir', $dirG, '-Stop')
    Assert-True ($stopG.Exit -eq 0) 'G6 stop exits 0'
    Assert-True ($stopG.Output -match 'WATCHDOG_STOPPED') 'G7 watchdog stopped'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $dirG 'watchdog.pid'))) 'G8 pid file removed'
    $bossG = Invoke-Child $bossReport @('-Dir', $dirG, '-Json', '-Quiet')
    $bossGJson = $null
    try { $bossGJson = $bossG.Output | ConvertFrom-Json } catch { }
    Assert-True ($bossGJson -and [string]$bossGJson.watchdog.status -eq 'stopped') 'G9 stopped watchdog health is recorded'

    # G10. default Dir must resolve inside the script body, not as a param default.
    $defaultRoot = Join-Path $tmp 'default-dir'
    $defaultTools = Join-Path $defaultRoot 'tools'
    New-Item -ItemType Directory -Path $defaultTools -Force | Out-Null
    Copy-Item -LiteralPath $bossReport -Destination (Join-Path $defaultTools 'fleet-boss-report.ps1')
    Copy-Item -LiteralPath $fallbackTool -Destination (Join-Path $defaultTools 'fleet-fallback.ps1')
    Copy-Item -LiteralPath $watchdog -Destination (Join-Path $defaultTools 'fleet-progress-watchdog.ps1')
    $defaultBoss = Invoke-Child (Join-Path $defaultTools 'fleet-boss-report.ps1') @('-Json', '-Quiet')
    Assert-True ($defaultBoss.Exit -in @(0, 2)) 'G10 default-dir boss report exits cleanly'
    Assert-True ($defaultBoss.Output -notmatch 'Split-Path.*empty string') 'G11 default-dir boss report has no path-default crash'
    Assert-True (Test-Path -LiteralPath (Join-Path $defaultRoot 'piso-evidence/fleet')) 'G12 default-dir boss report creates the fleet directory'
    $defaultProgress = Join-Path $defaultRoot 'piso-evidence/fleet\job-default.progress'
    $defaultMeta = Join-Path $defaultRoot 'piso-evidence/fleet\job-default.meta.json'
    Set-Content -LiteralPath $defaultProgress -Encoding ASCII -Value 'START 2026-01-01T00:00:00Z job-default'
    Set-Content -LiteralPath $defaultMeta -Encoding ASCII -Value '{"job_id":"job-default","target":"127.0.0.1","slice":"default path","fallback_chain":["iceman-ops/opencode/iceman-free"]}'
    $defaultFallback = Invoke-Child (Join-Path $defaultTools 'fleet-fallback.ps1') @('-TaskId', 'job-default', '-Progress', $defaultProgress, '-DryRun')
    Assert-True ($defaultFallback.Exit -eq 0) 'G13 default-dir fallback exits 0'
    Assert-True ($defaultFallback.Output -match '\[DRY-RUN\]') 'G14 default-dir fallback resolves meta and chain'
    $defaultWatchdog = Invoke-Child (Join-Path $defaultTools 'fleet-progress-watchdog.ps1') @('-Once', '-Quiet')
    Assert-True ($defaultWatchdog.Exit -in @(0, 2)) 'G15 default-dir watchdog exits cleanly'
    Assert-True ($defaultWatchdog.Output -notmatch 'Split-Path.*empty string') 'G16 default-dir watchdog has no path-default crash'

    # H. activity after LIMIT clears the terminal state (resume works)
    $dirH = New-FleetDir 'h'
    Invoke-Child $heartbeat @('-TaskId', 'job-h', '-Event', 'START', '-Dir', $dirH) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-h', '-Event', 'LIMIT', '-Dir', $dirH, '-Detail', 'budget') | Out-Null
    $progressH = Join-Path $dirH 'job-h.progress'
    $stallLogH = Join-Path $dirH 'stalls.jsonl'
    $baseArgsH = @('-Dir', $dirH, '-Once', '-StaleMinutes', '5', '-StallLog', $stallLogH, '-LogFile', (Join-Path $dirH 'watchdog.log'))
    Invoke-Child $watchdog $baseArgsH | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-h', '-Event', 'STEP', '-Dir', $dirH, '-Command', 'id') | Out-Null
    Set-Age $progressH 10
    $resumeRun = Invoke-Child $watchdog $baseArgsH
    $hEvents = @(Get-Events $stallLogH)
    Assert-True ($resumeRun.Exit -eq 0) 'H1 activity after LIMIT is monitored again'
    Assert-True ((@($hEvents | Where-Object { $_.event -eq 'stalled' })).Count -eq 1) 'H2 resumed LIMIT job can stall'
    Assert-True ((@($hEvents | Where-Object { $_.event -eq 'limit' })).Count -eq 1) 'H3 limit alert not duplicated'

    # I. ERROR heartbeat is surfaced to the boss once
    $dirI = New-FleetDir 'i'
    Invoke-Child $heartbeat @('-TaskId', 'job-i', '-Event', 'START', '-Dir', $dirI) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-i', '-Event', 'STEP', '-Dir', $dirI, '-Command', 'curl -s http://127.0.0.1/') | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-i', '-Event', 'ERROR', '-Dir', $dirI, '-Detail', 'provider error: 429 rate limit exceeded') | Out-Null
    $stallLogI = Join-Path $dirI 'stalls.jsonl'
    $baseArgsI = @('-Dir', $dirI, '-Once', '-StaleMinutes', '5', '-StallLog', $stallLogI, '-LogFile', (Join-Path $dirI 'watchdog.log'))
    $errorRun = Invoke-Child $watchdog $baseArgsI
    $errorEvents = @((Get-Events $stallLogI) | Where-Object { $_.event -eq 'error' })
    Assert-True ($errorRun.Exit -eq 0) 'I1 ERROR emits a boss alert'
    Assert-True ($errorEvents.Count -eq 1) 'I2 error event recorded'
    Assert-True ($errorEvents[0].reason -eq 'error:provider-quota') 'I3 error detail is classified'
    $alertsI = @(Get-Events (Join-Path $dirI 'boss-alerts.jsonl'))
    Assert-True ($alertsI.Count -eq 1) 'I4 error boss alert written'
    $errorAgain = Invoke-Child $watchdog $baseArgsI
    Assert-True ($errorAgain.Exit -eq 2) 'I5 error alert is deduped'
    Assert-True ((@((Get-Events $stallLogI) | Where-Object { $_.event -eq 'error' })).Count -eq 1) 'I6 no duplicate error event'

    # I7. each distinct ERROR line after the last STEP is surfaced, not just the last one
    $dirI2 = New-FleetDir 'i2'
    Invoke-Child $heartbeat @('-TaskId', 'job-i2', '-Event', 'START', '-Dir', $dirI2) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-i2', '-Event', 'STEP', '-Dir', $dirI2, '-Command', 'id') | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-i2', '-Event', 'ERROR', '-Dir', $dirI2, '-Detail', 'provider error: 500 server error') | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-i2', '-Event', 'ERROR', '-Dir', $dirI2, '-Detail', 'provider error: 429 rate limit exceeded') | Out-Null
    $stallLogI2 = Join-Path $dirI2 'stalls.jsonl'
    $baseArgsI2 = @('-Dir', $dirI2, '-Once', '-StaleMinutes', '5', '-StallLog', $stallLogI2, '-LogFile', (Join-Path $dirI2 'watchdog.log'))
    $multiErrorRun = Invoke-Child $watchdog $baseArgsI2
    $multiErrors = @((Get-Events $stallLogI2) | Where-Object { $_.event -eq 'error' })
    Assert-True ($multiErrorRun.Exit -eq 0) 'I7 two ERROR lines trigger an action'
    Assert-True ($multiErrors.Count -eq 2) 'I8 both distinct ERROR lines emitted'
    Assert-True (@($multiErrors | Where-Object { $_.reason -eq 'error:provider-error' }).Count -eq 1) 'I9 non-quota error classified'
    Assert-True (@($multiErrors | Where-Object { $_.reason -eq 'error:provider-quota' }).Count -eq 1) 'I10 quota error classified'
    $multiAgain = Invoke-Child $watchdog $baseArgsI2
    Assert-True ($multiAgain.Exit -eq 2) 'I11 both errors deduped on next scan'
    Assert-True ((@((Get-Events $stallLogI2) | Where-Object { $_.event -eq 'error' })).Count -eq 2) 'I12 no duplicate multi-error events'

    # I13. a late ERROR must not override DONE
    $dirI3 = New-FleetDir 'i3'
    Invoke-Child $heartbeat @('-TaskId', 'job-i3', '-Event', 'START', '-Dir', $dirI3) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-i3', '-Event', 'STEP', '-Dir', $dirI3, '-Command', 'id') | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-i3', '-Event', 'DONE', '-Dir', $dirI3) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-i3', '-Event', 'ERROR', '-Dir', $dirI3, '-Detail', 'late provider error') | Out-Null
    $stallLogI3 = Join-Path $dirI3 'stalls.jsonl'
    $baseArgsI3 = @('-Dir', $dirI3, '-Once', '-StaleMinutes', '5', '-StallLog', $stallLogI3, '-LogFile', (Join-Path $dirI3 'watchdog.log'))
    $lateErrorRun = Invoke-Child $watchdog $baseArgsI3
    $lateErrors = @((Get-Events $stallLogI3) | Where-Object { $_.event -eq 'error' })
    $stateI3 = Get-Content -LiteralPath (Join-Path $dirI3 'job-i3.state.json') -Raw | ConvertFrom-Json
    Assert-True ($lateErrorRun.Exit -eq 2) 'I13 DONE plus late ERROR needs no action'
    Assert-True ($lateErrors.Count -eq 0) 'I14 late ERROR emits no error alert'
    Assert-True ([bool]$stateI3.terminal) 'I15 DONE remains terminal'

    # J. stall classes: no-start / no-progress / silent-exit
    $dirJ = New-FleetDir 'j'
    $metaJ = Join-Path $dirJ 'job-j1.meta.json'
    $oldTs = [DateTime]::UtcNow.AddMinutes(-10).ToString('o')
    Set-Content -LiteralPath $metaJ -Encoding UTF8 -Value (@{
        ts = $oldTs
        job_id = 'job-j1'
        target = '127.0.0.1'
        slice = 'never started'
        worker = 'hy4-flash-ops'
        model = 'opencode/beam-free'
        fallback_chain = @('iceman-ops/opencode/iceman-free')
    } | ConvertTo-Json -Depth 5)
    Invoke-Child $heartbeat @('-TaskId', 'job-j2', '-Event', 'START', '-Dir', $dirJ) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-j3', '-Event', 'START', '-Dir', $dirJ) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-j3', '-Event', 'STEP', '-Dir', $dirJ, '-Command', 'id') | Out-Null
    Set-Age (Join-Path $dirJ 'job-j2.progress') 10
    Set-Age (Join-Path $dirJ 'job-j3.progress') 10
    $stallLogJ = Join-Path $dirJ 'stalls.jsonl'
    $classRun = Invoke-Child $watchdog @('-Dir', $dirJ, '-Once', '-StaleMinutes', '5', '-StallLog', $stallLogJ, '-LogFile', (Join-Path $dirJ 'watchdog.log'))
    $jEvents = @(Get-Events $stallLogJ)
    $j1 = $jEvents | Where-Object { $_.task -eq 'job-j1' -and $_.event -eq 'stalled' } | Select-Object -First 1
    $j2 = $jEvents | Where-Object { $_.task -eq 'job-j2' -and $_.event -eq 'stalled' } | Select-Object -First 1
    $j3 = $jEvents | Where-Object { $_.task -eq 'job-j3' -and $_.event -eq 'stalled' } | Select-Object -First 1
    Assert-True ($classRun.Exit -eq 0) 'J1 class scan emits alerts'
    Assert-True ($j1.reason -eq 'no-start') 'J2 meta-only job class=no-start'
    Assert-True ($j2.reason -eq 'no-progress') 'J3 START-only job class=no-progress'
    Assert-True ($j3.reason -eq 'silent-exit') 'J4 STEP-then-silence class=silent-exit'

    # K. boss inbox, watchdog health, and the boss report tool
    $inboxJ = Join-Path $dirJ 'boss-inbox.md'
    Assert-True (Test-Path -LiteralPath $inboxJ) 'K1 boss inbox written'
    $inboxText = Get-Content -LiteralPath $inboxJ -Raw
    Assert-True ($inboxText -match 'FLEET BOSS INBOX') 'K2 inbox header'
    Assert-True ($inboxText -match 'event=stalled') 'K3 inbox lists the stall'
    Assert-True (Test-Path -LiteralPath (Join-Path $dirJ 'watchdog-health.json')) 'K4 watchdog health written'
    $report = Invoke-Child $bossReport @('-Dir', $dirJ, '-Json')
    Assert-True ($report.Exit -eq 0) 'K5 boss report needs action'
    Assert-True ($report.Output -match '"unresolved"') 'K6 boss report json has unresolved'
    Assert-True ($report.Output -match 'job-j2') 'K7 boss report includes the stalled job'

    # L. persona -> boss mapping
    $dirL = New-FleetDir 'l'
    Invoke-Child $heartbeat @('-TaskId', 'job-l', '-Event', 'START', '-Dir', $dirL) | Out-Null
    Set-Age (Join-Path $dirL 'job-l.progress') 10
    $personaRun = Invoke-Child $watchdog @('-Dir', $dirL, '-Once', '-StaleMinutes', '5', '-Persona', 'default', '-StallLog', (Join-Path $dirL 'stalls.jsonl'), '-LogFile', (Join-Path $dirL 'watchdog.log'))
    $personaAlert = @(Get-Events (Join-Path $dirL 'boss-alerts.jsonl')) | Select-Object -First 1
    Assert-True ($personaRun.Exit -eq 0) 'L1 default persona scan emits alert'
    Assert-True ($personaAlert.persona -eq 'default') 'L2 alert records persona'
    Assert-True ($personaAlert.boss -eq 'web-lead') 'L3 default persona boss is web-lead'

    # M. repeated model failures produce a model-suspect alert
    $dirM = New-FleetDir 'm'
    $chainM = 'iceman-ops/opencode/iceman-free'
    Invoke-Child $jobTool @('-TaskId', 'job-m1', '-Target', '127.0.0.1', '-Slice', 'slice 1', '-Worker', 'hy4-flash-ops', '-Model', 'opencode/beam-free', '-FallbackChain', $chainM, '-Dir', $dirM) | Out-Null
    Invoke-Child $jobTool @('-TaskId', 'job-m2', '-Target', '127.0.0.1', '-Slice', 'slice 2', '-Worker', 'hy4-flash-ops', '-Model', 'opencode/beam-free', '-FallbackChain', $chainM, '-Dir', $dirM) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-m1', '-Event', 'START', '-Dir', $dirM) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-m2', '-Event', 'START', '-Dir', $dirM) | Out-Null
    Set-Age (Join-Path $dirM 'job-m1.progress') 10
    Set-Age (Join-Path $dirM 'job-m2.progress') 10
    $stallLogM = Join-Path $dirM 'stalls.jsonl'
    $modelRun = Invoke-Child $watchdog @('-Dir', $dirM, '-Once', '-StaleMinutes', '5', '-StallLog', $stallLogM, '-LogFile', (Join-Path $dirM 'watchdog.log'))
    $modelEvents = @((Get-Events $stallLogM) | Where-Object { $_.event -eq 'model-suspect' })
    Assert-True ($modelRun.Exit -eq 0) 'M1 model-suspect scan emits action'
    Assert-True ($modelEvents.Count -eq 1) 'M2 one model-suspect event'
    Assert-True ($modelEvents[0].model -eq 'opencode/beam-free') 'M3 suspect model recorded'
    Assert-True ($modelEvents[0].detail -match 'next=opencode/iceman-free') 'M4 next hop recommended'

    # N. optional auto-resume on LIMIT
    $dirN = New-FleetDir 'n'
    Invoke-Child $heartbeat @('-TaskId', 'job-n', '-Event', 'START', '-Dir', $dirN) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-n', '-Event', 'LIMIT', '-Dir', $dirN, '-Detail', 'free usage limit') | Out-Null
    $hookOutN = Join-Path $dirN 'hook-fired.txt'
    $fallbackFileN = Join-Path $dirN 'fallback-command.txt'
    Set-Content -LiteralPath $fallbackFileN -Encoding ASCII -Value ('& ' + $hook + ' -TaskId {task} -Progress {progress} -OutFile ' + $hookOutN)
    $stallLogN = Join-Path $dirN 'stalls.jsonl'
    $autoRun = Invoke-Child $watchdog @('-Dir', $dirN, '-Once', '-StaleMinutes', '5', '-AutoResume', '-FallbackCommandFile', $fallbackFileN, '-FallbackTimeoutSeconds', '10', '-StallLog', $stallLogN, '-LogFile', (Join-Path $dirN 'watchdog.log'))
    $limitN = @((Get-Events $stallLogN) | Where-Object { $_.event -eq 'limit' }) | Select-Object -First 1
    Assert-True ($autoRun.Exit -eq 0) 'N1 auto-resume scan emits action'
    Assert-True ($limitN.fallback -eq 'ran') 'N2 limit fallback ran'
    Assert-True ((Get-LineCount $hookOutN) -eq 1) 'N3 limit fallback fired once'

    # O. CANCELLED is terminal and must not trigger fallback
    $dirO = New-FleetDir 'o'
    Invoke-Child $heartbeat @('-TaskId', 'job-o', '-Event', 'START', '-Dir', $dirO) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-o', '-Event', 'CANCELLED', '-Dir', $dirO, '-Detail', 'operator cancel') | Out-Null
    Set-Age (Join-Path $dirO 'job-o.progress') 10
    $hookOutO = Join-Path $dirO 'hook-fired.txt'
    $fallbackFileO = Join-Path $dirO 'fallback-command.txt'
    Set-Content -LiteralPath $fallbackFileO -Encoding ASCII -Value ('& ' + $hook + ' -TaskId {task} -Progress {progress} -OutFile ' + $hookOutO)
    $stallLogO = Join-Path $dirO 'stalls.jsonl'
    $cancelRun = Invoke-Child $watchdog @('-Dir', $dirO, '-Once', '-StaleMinutes', '5', '-AutoResume', '-FallbackCommandFile', $fallbackFileO, '-FallbackTimeoutSeconds', '10', '-StallLog', $stallLogO, '-LogFile', (Join-Path $dirO 'watchdog.log'))
    $cancelEvents = @(Get-Events $stallLogO)
    Assert-True ($cancelRun.Exit -eq 2) 'O1 cancelled job is terminal (no action)'
    Assert-True (-not (Test-Path -LiteralPath $hookOutO)) 'O2 cancelled job does not fallback'
    Assert-True (@($cancelEvents | Where-Object { $_.event -eq 'stalled' }).Count -eq 0) 'O3 no stalled event for cancelled job'

    # P. fallback receives persona and runs from repo root
    $dirP = New-FleetDir 'p'
    Invoke-Child $jobTool @('-TaskId', 'job-p', '-Target', '127.0.0.1', '-Slice', 'slice p', '-Worker', 'hy4-flash-ops', '-Model', 'opencode/beam-free', '-FallbackChain', 'iceman-ops/opencode/iceman-free', '-Dir', $dirP) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-p', '-Event', 'START', '-Dir', $dirP) | Out-Null
    $stubPath = Join-Path $tmp 'launcher-stub.ps1'
    Set-Content -LiteralPath $stubPath -Encoding ASCII -Value @'
param(
    [string]$Persona,
    [Parameter(ValueFromRemainingArguments=$true)][string[]]$Rest
)
$record = [ordered]@{
    persona = $Persona
    cwd = (Get-Location).Path
    args = @($Rest)
}
[System.IO.File]::WriteAllText($env:STUB_OUT, ($record | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
exit 0
'@
    $stubOut = Join-Path $dirP 'stub.json'
    $env:STUB_OUT = $stubOut
    $fallbackP = Invoke-Child $fallbackTool @('-TaskId', 'job-p', '-Progress', (Join-Path $dirP 'job-p.progress'), '-Meta', (Join-Path $dirP 'job-p.meta.json'), '-Dir', $dirP, '-Attempt', '1', '-Persona', 'default', '-Opencode', $stubPath)
    $stub = if (Test-Path -LiteralPath $stubOut) { Get-Content -LiteralPath $stubOut -Raw | ConvertFrom-Json } else { $null }
    Assert-True ($fallbackP.Exit -eq 0) 'P1 fallback launcher exits 0'
    Assert-True ($stub -and $stub.persona -eq 'default') 'P2 persona passed to launcher'
    Assert-True ($stub -and ([IO.Path]::GetFullPath([string]$stub.cwd) -eq [IO.Path]::GetFullPath($root))) 'P3 fallback cwd is repo root'
    Assert-True ($stub -and (@($stub.args) -contains 'run') -and (@($stub.args) -contains '--agent') -and (@($stub.args) -contains 'iceman-ops')) 'P4 fallback args include worker'

    # Q. stop must not kill an unrelated PID
    $dirQ = New-FleetDir 'q'
    $pidFileQ = Join-Path $dirQ 'watchdog.pid'
    Set-Content -LiteralPath $pidFileQ -Encoding ASCII -Value ([string]$PID)
    $stopQ = Invoke-Child $launcher @('-Dir', $dirQ, '-Stop')
    Assert-True ($stopQ.Output -match 'WATCHDOG_STALE_PID') 'Q1 unrelated pid is not killed'
    Assert-True ($null -ne (Get-Process -Id $PID -ErrorAction SilentlyContinue)) 'Q2 test process still alive'
    Assert-True (-not (Test-Path -LiteralPath $pidFileQ)) 'Q3 stale pid file removed'

    # Q4. start must ignore a recycled/unrelated PID instead of refusing to launch
    $dirQ2 = New-FleetDir 'q2'
    $pidFileQ2 = Join-Path $dirQ2 'watchdog.pid'
    Set-Content -LiteralPath $pidFileQ2 -Encoding ASCII -Value ([string]$PID)
    $startQ2 = Invoke-Child $launcher @('-Dir', $dirQ2, '-IntervalSeconds', '60', '-StaleMinutes', '60')
    Assert-True ($startQ2.Exit -eq 0) 'Q4 start with stale pid exits 0'
    Assert-True ($startQ2.Output -match 'WATCHDOG_PID=(\d+)') 'Q5 start launches a real watchdog'
    Assert-True ($startQ2.Output -notmatch 'WATCHDOG_ALREADY_RUNNING') 'Q6 stale pid is not treated as running'
    $newPid = if ($startQ2.Output -match 'WATCHDOG_PID=(\d+)') { [int]$Matches[1] } else { 0 }
    Assert-True ($newPid -gt 0 -and $newPid -ne $PID) 'Q7 launcher pid differs from stale pid'
    $stopQ2 = Invoke-Child $launcher @('-Dir', $dirQ2, '-Stop')
    Assert-True ($stopQ2.Output -match 'WATCHDOG_STOPPED') 'Q8 launched watchdog stops cleanly'
    Assert-True ($null -ne (Get-Process -Id $PID -ErrorAction SilentlyContinue)) 'Q9 stale pid owner still alive'
} finally {
    if ($null -ne $savedPersona) { $env:CYBERSTRIKE_PERSONA = $savedPersona }
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -gt 0) {
    Write-Output "RESULT FAIL failures=$failures"
    exit 1
}
Write-Output 'RESULT PASS failures=0'
exit 0
