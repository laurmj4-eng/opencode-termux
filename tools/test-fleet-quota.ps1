$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$quotaScript = Join-Path $root 'tools\fleet-quota.ps1'
$watchScript = Join-Path $root 'tools\fleet-quota-watch.ps1'
$fallbackScript = Join-Path $root 'tools\fleet-fallback.ps1'
$jobScript = Join-Path $root 'tools\fleet-job.ps1'
$watchdogScript = Join-Path $root 'tools\fleet-progress-watchdog.ps1'
$bossScript = Join-Path $root 'tools\fleet-boss-report.ps1'
$tmp = Join-Path $env:TEMP ('fleet-quota-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$failures = 0
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

function Assert-True([bool]$condition, [string]$name) {
    if ($condition) { Write-Output "PASS $name" }
    else { Write-Output "FAIL $name"; $script:failures++ }
}

function Invoke-Child([string]$scriptPath, [string[]]$cliArgs) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptPath @cliArgs 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    [pscustomobject]@{ Exit = $code; Text = (($output | ForEach-Object { [string]$_ }) -join "`n") }
}

function Get-JsonLine([string]$text) {
    $lines = @($text -split "`r?`n")
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        $line = $lines[$i].Trim()
        if (-not $line.StartsWith('{')) { continue }
        try { return ($line | ConvertFrom-Json) } catch { }
    }
    return $null
}

function Write-Health([string]$dir) {
    $obj = [ordered]@{
        ts = [DateTime]::UtcNow.ToString('o')
        mode = 'loop'
        pid = $PID
        persona = 'test'
        boss = 'test-boss'
        interval_seconds = 30
        stale_minutes = 5
    }
    [System.IO.File]::WriteAllText((Join-Path $dir 'watchdog-health.json'), ($obj | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
}

function Set-PastMtime([string]$path, [int]$minutes) {
    $item = Get-Item -LiteralPath $path
    $item.LastWriteTimeUtc = [DateTime]::UtcNow.AddMinutes(-1 * $minutes)
}

function New-LogLine([datetime]$ts, [string]$level, [string]$model, [string]$session, [string]$errorText) {
    return ('timestamp=' + $ts.ToUniversalTime().ToString('o', $invariant) + ' level=' + $level + ' run=run1 message="stream error" providerID=opencode modelID=' + $model + ' session.id=' + $session + ' agent=test-ops error.error="' + $errorText + '"')
}

try {
    # ---------- A. quota record lifecycle ----------
    $dirA = Join-Path $tmp 'A'
    New-Item -ItemType Directory -Path $dirA -Force | Out-Null
    $quotaA = Join-Path $dirA 'provider-quota.json'

    $r = Invoke-Child $quotaScript @('-Dir', $dirA, '-Set', '-Source', 'test', '-Detail', 'unit', '-Models', 'm1,m2', '-TtlMinutes', '30', '-HoldFallback', '-Quiet', '-Json')
    $j = Get-JsonLine $r.Text
    Assert-True ($r.Exit -eq 0) 'A1 set exits 0'
    Assert-True ($null -ne $j -and $j.active -eq $true) 'A2 set reports active'
    Assert-True (@($j.models).Count -eq 2) 'A3 comma models parsed'
    Assert-True ($j.hold_fallback -eq $true) 'A4 hold_fallback set'
    $firstSetAt = [string]$j.set_at
    $firstExpires = [DateTime]::Parse([string]$j.expires_at, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()

    $r = Invoke-Child $quotaScript @('-Dir', $dirA, '-Get', '-Quiet', '-Json')
    $j = Get-JsonLine $r.Text
    Assert-True ($r.Exit -eq 0) 'A5 get active exits 0'
    Assert-True ($j.hits -eq 1) 'A6 first hit count'

    $r = Invoke-Child $quotaScript @('-Dir', $dirA, '-Set', '-Source', 'test', '-Detail', 'unit2', '-Models', 'm3', '-TtlMinutes', '5', '-HoldFallback', '-Quiet', '-Json')
    $j = Get-JsonLine $r.Text
    Assert-True ($null -ne $j -and $j.active -eq $true) 'A7 merge set active'
    Assert-True ($j.hits -eq 2) 'A8 merge increments hits'
    Assert-True ([string]$j.set_at -eq $firstSetAt) 'A9 merge preserves set_at'
    Assert-True (@($j.models).Count -eq 3) 'A10 merge unions models'
    $secondExpires = [DateTime]::Parse([string]$j.expires_at, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    Assert-True ($secondExpires -ge $firstExpires) 'A11 expiry never shrinks'

    $r = Invoke-Child $quotaScript @('-Dir', $dirA, '-Clear', '-Source', 'test', '-Quiet')
    Assert-True ($r.Exit -eq 0) 'A12 clear exits 0'
    $r = Invoke-Child $quotaScript @('-Dir', $dirA, '-Get')
    Assert-True ($r.Exit -eq 1) 'A13 cleared get exits 1'
    Assert-True ($r.Text -match 'PROVIDER_QUOTA_INACTIVE reason=cleared') 'A14 cleared reason reported'

    $expiredRecord = [ordered]@{
        active = $true
        source = 'test'
        detail = 'expired'
        models = @('m1')
        set_at = [DateTime]::UtcNow.AddHours(-2).ToString('o')
        updated_at = [DateTime]::UtcNow.AddHours(-2).ToString('o')
        expires_at = [DateTime]::UtcNow.AddMinutes(-5).ToString('o')
        hits = 1
        hold_fallback = $true
    }
    [System.IO.File]::WriteAllText($quotaA, ($expiredRecord | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    $r = Invoke-Child $quotaScript @('-Dir', $dirA, '-Get')
    Assert-True ($r.Exit -eq 1) 'A15 expired get exits 1'
    Assert-True ($r.Text -match 'PROVIDER_QUOTA_INACTIVE reason=expired') 'A16 expired reason reported'

    $dirMissing = Join-Path $tmp 'A-missing'
    New-Item -ItemType Directory -Path $dirMissing -Force | Out-Null
    $r = Invoke-Child $quotaScript @('-Dir', $dirMissing, '-Get')
    Assert-True ($r.Exit -eq 1 -and $r.Text -match 'reason=missing') 'A17 missing quota reported'

    # ---------- B. opencode.log watcher ----------
    $dirB = Join-Path $tmp 'B'
    New-Item -ItemType Directory -Path $dirB -Force | Out-Null
    $logB = Join-Path $dirB 'opencode.log'
    $now = [DateTime]::UtcNow
    $lines = @(
        (New-LogLine $now.AddMinutes(-120) 'ERROR' 'stale-model' 'ses_stale' 'AI_APICallError: Free usage limit reached'),
        (New-LogLine $now.AddMinutes(-2) 'INFO' 'info-model' 'ses_info' 'Free usage limit reached'),
        (New-LogLine $now.AddMinutes(-2) 'ERROR' 'other-model' 'ses_other' 'connection reset by peer'),
        (New-LogLine $now.AddMinutes(-1) 'ERROR' 'test-model-free' 'ses_test123' 'AI_APICallError: Free usage limit reached. subscribe to OpenCode Go')
    )
    [System.IO.File]::WriteAllText($logB, (($lines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))

    $metaB = [ordered]@{ job_id = 'job-1'; task_id = 'ses_test123'; status = 'running'; target = 't'; slice = 's' }
    [System.IO.File]::WriteAllText((Join-Path $dirB 'job-1.meta.json'), ($metaB | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))

    $r = Invoke-Child $watchScript @('-Dir', $dirB, '-LogPath', $logB, '-Json', '-Quiet', '-LookbackMinutes', '30')
    $j = Get-JsonLine $r.Text
    Assert-True ($r.Exit -eq 0) 'B1 watcher detects quota hit'
    Assert-True ($null -ne $j -and $j.detected -eq $true) 'B2 payload detected'
    Assert-True (@($j.new_hits).Count -eq 1) 'B3 only the live ERROR quota line matches'
    Assert-True ([string]$j.new_hits[0].model -eq 'test-model-free') 'B4 model parsed'
    Assert-True ([string]$j.new_hits[0].task -eq 'job-1') 'B5 session maps to job'
    $quotaB = Get-Content -LiteralPath (Join-Path $dirB 'provider-quota.json') -Raw | ConvertFrom-Json
    Assert-True ($quotaB.active -eq $true) 'B6 watcher sets quota active'
    Assert-True ($quotaB.hold_fallback -eq $true) 'B7 watcher sets hold_fallback'
    Assert-True (@($quotaB.models) -contains 'test-model-free') 'B8 watcher records model'

    $r = Invoke-Child $watchScript @('-Dir', $dirB, '-LogPath', $logB, '-Json', '-Quiet', '-LookbackMinutes', '30')
    $j = Get-JsonLine $r.Text
    Assert-True ($r.Exit -eq 1 -and $j.detected -eq $false) 'B9 second run dedupes'

    $appendLine = New-LogLine $now 'ERROR' 'test-model-two' 'ses_test999' 'AI_APICallError: Free usage limit reached'
    Add-Content -LiteralPath $logB -Value $appendLine
    $r = Invoke-Child $watchScript @('-Dir', $dirB, '-LogPath', $logB, '-Json', '-Quiet', '-LookbackMinutes', '30')
    $j = Get-JsonLine $r.Text
    $quotaB = Get-Content -LiteralPath (Join-Path $dirB 'provider-quota.json') -Raw | ConvertFrom-Json
    Assert-True ($r.Exit -eq 0 -and @($j.new_hits).Count -eq 1) 'B10 appended hit detected once'
    Assert-True (@($quotaB.models).Count -eq 2 -and $quotaB.hits -eq 2) 'B11 quota merges second model'

    $r = Invoke-Child $watchScript @('-Dir', $dirB, '-LogPath', (Join-Path $dirB 'nope.log'), '-Json', '-Quiet')
    $j = Get-JsonLine $r.Text
    Assert-True ($r.Exit -eq 3 -and $j.skipped -eq $true) 'B12 missing log reports skipped'

    # B13: real incident metas had no task_id; unambiguous worker must still map.
    $dirB2 = Join-Path $tmp 'B2'
    New-Item -ItemType Directory -Path $dirB2 -Force | Out-Null
    $logB2 = Join-Path $dirB2 'opencode.log'
    $lineB2 = New-LogLine $now 'ERROR' 'agent-model-free' 'ses_agent_only' 'AI_APICallError: Free usage limit reached'
    [System.IO.File]::WriteAllText($logB2, ($lineB2 + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    $metaB2 = [ordered]@{ job_id = 'job-agent'; worker = 'test-ops'; status = 'running'; target = 't'; slice = 's' }
    [System.IO.File]::WriteAllText((Join-Path $dirB2 'job-agent.meta.json'), ($metaB2 | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    $r = Invoke-Child $watchScript @('-Dir', $dirB2, '-LogPath', $logB2, '-Json', '-Quiet', '-LookbackMinutes', '30')
    $j = Get-JsonLine $r.Text
    Assert-True ($r.Exit -eq 0) 'B13 agent-mapped hit detected'
    Assert-True ([string]$j.new_hits[0].task -eq 'job-agent') 'B14 agent fallback maps job'
    Assert-True ([string]$j.new_hits[0].mapped_by -eq 'agent') 'B15 mapping source recorded'

    # ---------- C. fallback gate ----------
    $dirC = Join-Path $tmp 'C'
    New-Item -ItemType Directory -Path $dirC -Force | Out-Null
    $progressC = Join-Path $dirC 'job-fb.progress'
    Set-Content -LiteralPath $progressC -Encoding ASCII -Value ("START 2026-01-01T00:00:00Z job-fb`r`nSTEP 1 2026-01-01T00:01:00Z cmd")
    $metaC = [ordered]@{
        job_id = 'job-fb'
        status = 'running'
        target = 'target.example'
        slice = 'slice'
        fallback_chain = @('hy4-flash-ops/openflow/beam-free')
    }
    [System.IO.File]::WriteAllText((Join-Path $dirC 'job-fb.meta.json'), ($metaC | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    $null = Invoke-Child $quotaScript @('-Dir', $dirC, '-Set', '-Source', 'test', '-Detail', 'hold', '-Models', 'beam-free', '-TtlMinutes', '30', '-HoldFallback', '-Quiet')

    $r = Invoke-Child $fallbackScript @('-TaskId', 'job-fb', '-Progress', $progressC, '-Dir', $dirC, '-Agent', 'hy4-flash-ops', '-Model', 'test-model-a', '-DryRun')
    Assert-True ($r.Exit -eq 3) 'C1 fallback exits 3 on active quota'
    Assert-True ($r.Text -match '\[BLOCKED\] provider quota active') 'C2 fallback prints BLOCKED quota'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $dirC 'job-fb-fb1.progress'))) 'C3 no fallback job created'

    $r = Invoke-Child $fallbackScript @('-TaskId', 'job-fb', '-Progress', $progressC, '-Dir', $dirC, '-Agent', 'hy4-flash-ops', '-Model', 'test-model-a', '-DryRun', '-SkipQuotaCheck')
    Assert-True ($r.Exit -eq 0 -and $r.Text -match '\[DRY-RUN\]') 'C4 SkipQuotaCheck bypasses hold'

    # ---------- D. dispatch gate ----------
    $dirD = Join-Path $tmp 'D'
    New-Item -ItemType Directory -Path $dirD -Force | Out-Null
    $null = Invoke-Child $quotaScript @('-Dir', $dirD, '-Set', '-Source', 'test', '-Detail', 'hold', '-TtlMinutes', '30', '-HoldFallback', '-Quiet')

    $r = Invoke-Child $jobScript @('-TaskId', 'job-d1', '-Target', 'target.example', '-Slice', 'slice', '-Worker', 'hy4-flash-ops', '-Model', 'beam-free', '-Dir', $dirD)
    Assert-True ($r.Exit -eq 4) 'D1 fleet-job exits 4 on active quota'
    Assert-True ($r.Text -match 'PROVIDER_QUOTA_ACTIVE') 'D2 fleet-job prints quota state'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $dirD 'job-d1.meta.json'))) 'D3 no meta written while held'

    $r = Invoke-Child $jobScript @('-TaskId', 'job-d2', '-Target', 'target.example', '-Slice', 'slice', '-Worker', 'hy4-flash-ops', '-Model', 'beam-free', '-Dir', $dirD, '-SkipQuotaCheck', '-Quiet')
    Assert-True ($r.Exit -eq 0) 'D4 SkipQuotaCheck allows dispatch'
    Assert-True (Test-Path -LiteralPath (Join-Path $dirD 'job-d2.meta.json')) 'D5 meta written after bypass'

    # ---------- E. watchdog holds fallback, then resumes after clear ----------
    $dirE = Join-Path $tmp 'E'
    New-Item -ItemType Directory -Path $dirE -Force | Out-Null
    $progressE = Join-Path $dirE 'job-w.progress'
    Set-Content -LiteralPath $progressE -Encoding ASCII -Value ("START 2026-01-01T00:00:00Z job-w`r`nSTEP 1 2026-01-01T00:01:00Z cmd")
    Set-PastMtime $progressE 20
    $markerE = Join-Path $dirE 'fb-ran.txt'
    $fallbackCmd = "Set-Content -LiteralPath '" + $markerE + "' -Value ran"
    $null = Invoke-Child $quotaScript @('-Dir', $dirE, '-Set', '-Source', 'test', '-Detail', 'hold', '-Models', 'test-model-b', '-TtlMinutes', '30', '-HoldFallback', '-Quiet')

    $r = Invoke-Child $watchdogScript @('-Dir', $dirE, '-Once', '-All', '-StaleMinutes', '5', '-AutoResume', '-FallbackCommand', $fallbackCmd, '-Quiet')
    Assert-True ($r.Exit -eq 0) 'E1 watchdog scan acts on held job'
    Assert-True (-not (Test-Path -LiteralPath $markerE)) 'E2 fallback held during quota'
    $stallsE = Get-Content -LiteralPath (Join-Path $dirE 'stalls.jsonl') -Raw
    Assert-True ($stallsE -match '"reason":"provider-quota"') 'E3 quota hold event recorded'
    Assert-True ($stallsE -match '"fallback":"quota-hold"') 'E4 quota hold event marks fallback'
    $healthE = Get-Content -LiteralPath (Join-Path $dirE 'watchdog-health.json') -Raw | ConvertFrom-Json
    Assert-True ($healthE.provider_quota_active -eq $true) 'E5 health exposes quota flag'

    $null = Invoke-Child $quotaScript @('-Dir', $dirE, '-Clear', '-Source', 'test', '-Quiet')
    $r = Invoke-Child $watchdogScript @('-Dir', $dirE, '-Once', '-All', '-StaleMinutes', '5', '-AutoResume', '-FallbackCommand', $fallbackCmd, '-Quiet')
    Assert-True (Test-Path -LiteralPath $markerE) 'E6 fallback resumes after quota cleared'

    # ---------- F. collateral models are not cooled while quota active ----------
    $dirF = Join-Path $tmp 'F'
    New-Item -ItemType Directory -Path $dirF -Force | Out-Null
    $null = Invoke-Child $quotaScript @('-Dir', $dirF, '-Set', '-Source', 'test', '-Detail', 'hold', '-TtlMinutes', '30', '-HoldFallback', '-Quiet')
    $healthModels = [ordered]@{
        updated_utc = [DateTime]::UtcNow.ToString('o')
        window_minutes = 30
        threshold = 2
        models = [ordered]@{
            'test-model-c' = [ordered]@{
                events = @(
                    @{ ts = [DateTime]::UtcNow.AddMinutes(-2).ToString('o'); task = 'job-x'; event = 'stalled' },
                    @{ ts = [DateTime]::UtcNow.AddMinutes(-1).ToString('o'); task = 'job-x'; event = 'stalled' }
                )
                last_alert_utc = ''
            }
        }
    }
    [System.IO.File]::WriteAllText((Join-Path $dirF 'model-health.json'), ($healthModels | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))

    $r = Invoke-Child $watchdogScript @('-Dir', $dirF, '-Once', '-Quiet')
    Assert-True ($r.Exit -eq 0) 'F1 quota collateral scan acts'
    $alertsF = Get-Content -LiteralPath (Join-Path $dirF 'boss-alerts.jsonl') -Raw
    Assert-True ($alertsF -match '"event":"provider-quota"') 'F2 provider-quota alert written'
    Assert-True ($alertsF -match 'collateral_models=.*test-model-c') 'F3 collateral model named'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $dirF 'models.json'))) 'F4 no model cooled'

    # ---------- G. stale model events are pruned before counting ----------
    $dirG = Join-Path $tmp 'G'
    New-Item -ItemType Directory -Path $dirG -Force | Out-Null
    $staleModels = [ordered]@{
        updated_utc = [DateTime]::UtcNow.AddHours(-2).ToString('o')
        window_minutes = 30
        threshold = 2
        models = [ordered]@{
            'test-model-d' = [ordered]@{
                events = @(
                    @{ ts = [DateTime]::UtcNow.AddMinutes(-120).ToString('o'); task = 'job-y'; event = 'stalled' },
                    @{ ts = [DateTime]::UtcNow.AddMinutes(-90).ToString('o'); task = 'job-y'; event = 'stalled' }
                )
                last_alert_utc = ''
            }
        }
    }
    [System.IO.File]::WriteAllText((Join-Path $dirG 'model-health.json'), ($staleModels | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))

    $r = Invoke-Child $watchdogScript @('-Dir', $dirG, '-Once', '-Quiet')
    Assert-True ($r.Exit -eq 2) 'G1 stale events produce no action'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $dirG 'models.json'))) 'G2 stale events do not cool model'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $dirG 'boss-alerts.jsonl'))) 'G3 stale events produce no alert'
    $pruned = Get-Content -LiteralPath (Join-Path $dirG 'model-health.json') -Raw | ConvertFrom-Json
    Assert-True (@($pruned.models.'test-model-d'.events).Count -eq 0) 'G4 stale events pruned'

    # ---------- H. boss report surfaces quota + silent jobs ----------
    $dirH = Join-Path $tmp 'H'
    New-Item -ItemType Directory -Path $dirH -Force | Out-Null
    Write-Health $dirH
    $null = Invoke-Child $quotaScript @('-Dir', $dirH, '-Set', '-Source', 'test', '-Detail', 'hold', '-TtlMinutes', '30', '-HoldFallback', '-Quiet')
    $progressH = Join-Path $dirH 'job-silent.progress'
    Set-Content -LiteralPath $progressH -Encoding ASCII -Value ("START 2026-01-01T00:00:00Z job-silent`r`nSTEP 1 2026-01-01T00:01:00Z cmd")
    Set-PastMtime $progressH 30
    $progressH2 = Join-Path $dirH 'job-ancient.progress'
    Set-Content -LiteralPath $progressH2 -Encoding ASCII -Value ("START 2026-01-01T00:00:00Z job-ancient`r`nSTEP 1 2026-01-01T00:01:00Z cmd")
    Set-PastMtime $progressH2 4320

    $r = Invoke-Child $bossScript @('-Dir', $dirH, '-DryRun', '-Json')
    $j = Get-JsonLine $r.Text
    Assert-True ($r.Exit -eq 0) 'H1 boss exits 0 with active quota'
    Assert-True ($j.provider_quota.active -eq $true) 'H2 json exposes active quota'
    Assert-True ($j.needs_action -eq $true) 'H3 quota forces needs_action'
    Assert-True (@($j.alerts | Where-Object { $_.task -eq 'job-silent' -and $_.event -eq 'awaiting-report' }).Count -eq 1) 'H4 silent job board entry'
    Assert-True (@($j.alerts | Where-Object { $_.task -eq 'job-ancient' }).Count -eq 0) 'H4b ancient job excluded from board'

    $r = Invoke-Child $bossScript @('-Dir', $dirH, '-DryRun')
    Assert-True ($r.Text -match 'PROVIDER_QUOTA: ACTIVE') 'H5 text surfaces quota'
    Assert-True ($r.Text -match 'event=awaiting-report.*task=job-silent') 'H6 text surfaces silent job'
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -gt 0) { Write-Output "RESULT FAIL failures=$failures"; exit 1 }
Write-Output 'RESULT PASS failures=0'
exit 0
