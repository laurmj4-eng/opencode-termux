$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$stateScript = Join-Path $root 'tools\fleet-state.ps1'
$failures = 0
$temp = Join-Path $env:TEMP ('fleet-state-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp -Force | Out-Null

function Assert([bool]$cond, [string]$msg) {
    if ($cond) { Write-Output ('PASS ' + $msg) }
    else { Write-Output ('FAIL ' + $msg); $script:failures++ }
}

function Run-State([string]$dir, [string[]]$extra) {
    $args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $stateScript, '-Dir', $dir) + $extra
    $out = & powershell @args 2>&1
    $code = $LASTEXITCODE
    return @{ code = $code; text = ($out -join "`n") }
}

function New-EventLine([hashtable]$h) {
    return ($h | ConvertTo-Json -Compress)
}

function Write-Events([string]$dir, [string[]]$lines) {
    $path = Join-Path $dir 'events.jsonl'
    [System.IO.File]::WriteAllText($path, ($lines -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))
}

try {
    # Case 1: created+started+step+step+done
    $d1 = Join-Path $temp 'c1'; New-Item -ItemType Directory -Path $d1 -Force | Out-Null
    $lines = @(
        (New-EventLine @{ts='2026-01-01T00:00:01Z'; event='job.created'; event_id='e1'; job_id='j1'; plan_id='p1'; model='m1'}),
        (New-EventLine @{ts='2026-01-01T00:00:02Z'; event='job.started'; event_id='e2'; job_id='j1'; worker='w1'; target='t1'; slice='s1'}),
        (New-EventLine @{ts='2026-01-01T00:00:03Z'; event='job.step'; event_id='e3'; job_id='j1'; step=1}),
        (New-EventLine @{ts='2026-01-01T00:00:04Z'; event='job.step'; event_id='e4'; job_id='j1'; step=2}),
        (New-EventLine @{ts='2026-01-01T00:00:05Z'; event='job.done'; event_id='e5'; job_id='j1'})
    )
    Write-Events $d1 $lines
    $r = Run-State $d1 @('-Json')
    Assert ($r.code -eq 0) 'C1 exit 0'
    $j = ($r.text | ConvertFrom-Json).jobs.'j1'
    Assert ($j.status -eq 'done') ('C1 status done (got ' + $j.status + ')')
    Assert ([bool]$j.terminal -eq $true) 'C1 terminal true'
    Assert ([int]$j.step_count -eq 2) ('C1 step_count=2 (got ' + $j.step_count + ')')
    Assert ([int]$j.last_step -eq 2) ('C1 last_step=2 (got ' + $j.last_step + ')')

    # Case 2: limit
    $d2 = Join-Path $temp 'c2'; New-Item -ItemType Directory -Path $d2 -Force | Out-Null
    $lines = @(
        (New-EventLine @{ts='2026-01-01T00:00:01Z'; event='job.started'; event_id='a'; job_id='j2'}),
        (New-EventLine @{ts='2026-01-01T00:00:02Z'; event='job.limit'; event_id='b'; job_id='j2'})
    )
    Write-Events $d2 $lines
    $r = Run-State $d2 @('-Json')
    $j = ($r.text | ConvertFrom-Json).jobs.'j2'
    Assert ($j.status -eq 'limit') ('C2 status limit (got ' + $j.status + ')')
    Assert ([bool]$j.terminal -eq $true) 'C2 terminal true'

    # Case 3: error => needs_attention true, terminal false
    $d3 = Join-Path $temp 'c3'; New-Item -ItemType Directory -Path $d3 -Force | Out-Null
    $lines = @(
        (New-EventLine @{ts='2026-01-01T00:00:01Z'; event='job.started'; event_id='a'; job_id='j3'}),
        (New-EventLine @{ts='2026-01-01T00:00:02Z'; event='job.error'; event_id='b'; job_id='j3'})
    )
    Write-Events $d3 $lines
    $r = Run-State $d3 @('-Json')
    $j = ($r.text | ConvertFrom-Json).jobs.'j3'
    Assert ($j.status -eq 'error') ('C3 status error (got ' + $j.status + ')')
    Assert ([bool]$j.needs_attention -eq $true) 'C3 needs_attention true'
    Assert ([bool]$j.terminal -eq $false) 'C3 terminal false'

    # Case 4: error then step => needs_attention false
    $d4 = Join-Path $temp 'c4'; New-Item -ItemType Directory -Path $d4 -Force | Out-Null
    $lines = @(
        (New-EventLine @{ts='2026-01-01T00:00:01Z'; event='job.started'; event_id='a'; job_id='j4'}),
        (New-EventLine @{ts='2026-01-01T00:00:02Z'; event='job.error'; event_id='b'; job_id='j4'}),
        (New-EventLine @{ts='2026-01-01T00:00:03Z'; event='job.step'; event_id='c'; job_id='j4'; step=1})
    )
    Write-Events $d4 $lines
    $r = Run-State $d4 @('-Json')
    $j = ($r.text | ConvertFrom-Json).jobs.'j4'
    Assert ([bool]$j.needs_attention -eq $false) 'C4 needs_attention false after step'

    # Case 5: cancelled
    $d5 = Join-Path $temp 'c5'; New-Item -ItemType Directory -Path $d5 -Force | Out-Null
    $lines = @(
        (New-EventLine @{ts='2026-01-01T00:00:01Z'; event='job.started'; event_id='a'; job_id='j5'}),
        (New-EventLine @{ts='2026-01-01T00:00:02Z'; event='job.cancelled'; event_id='b'; job_id='j5'})
    )
    Write-Events $d5 $lines
    $r = Run-State $d5 @('-Json')
    $j = ($r.text | ConvertFrom-Json).jobs.'j5'
    Assert ($j.status -eq 'cancelled') ('C5 status cancelled (got ' + $j.status + ')')
    Assert ([bool]$j.terminal -eq $true) 'C5 terminal true'

    # Case 6: blocked
    $d6 = Join-Path $temp 'c6'; New-Item -ItemType Directory -Path $d6 -Force | Out-Null
    $lines = @(
        (New-EventLine @{ts='2026-01-01T00:00:01Z'; event='job.started'; event_id='a'; job_id='j6'}),
        (New-EventLine @{ts='2026-01-01T00:00:02Z'; event='job.blocked'; event_id='b'; job_id='j6'})
    )
    Write-Events $d6 $lines
    $r = Run-State $d6 @('-Json')
    $j = ($r.text | ConvertFrom-Json).jobs.'j6'
    Assert ($j.status -eq 'blocked') ('C6 status blocked (got ' + $j.status + ')')
    Assert ([bool]$j.terminal -eq $true) 'C6 terminal true'
    Assert ([bool]$j.needs_attention -eq $true) 'C6 needs_attention true'

    # Case 7: two jobs isolated
    $d7 = Join-Path $temp 'c7'; New-Item -ItemType Directory -Path $d7 -Force | Out-Null
    $lines = @(
        (New-EventLine @{ts='2026-01-01T00:00:01Z'; event='job.started'; event_id='a'; job_id='ja'; model='ma'}),
        (New-EventLine @{ts='2026-01-01T00:00:02Z'; event='job.step'; event_id='b'; job_id='ja'; step=1}),
        (New-EventLine @{ts='2026-01-01T00:00:03Z'; event='job.started'; event_id='c'; job_id='jb'; model='mb'}),
        (New-EventLine @{ts='2026-01-01T00:00:04Z'; event='job.done'; event_id='d'; job_id='jb'})
    )
    Write-Events $d7 $lines
    $r = Run-State $d7 @('-Json')
    $json = $r.text | ConvertFrom-Json
    Assert ($json.jobs.PSObject.Properties.Name -contains 'ja') 'C7 job ja present'
    Assert ($json.jobs.PSObject.Properties.Name -contains 'jb') 'C7 job jb present'
    Assert ([int]$json.jobs.ja.step_count -eq 1) 'C7 ja step_count=1'
    Assert ($json.jobs.jb.status -eq 'done') 'C7 jb done'

    # Case 8: malformed line counted and ignored
    $d8 = Join-Path $temp 'c8'; New-Item -ItemType Directory -Path $d8 -Force | Out-Null
    $lines = @(
        (New-EventLine @{ts='2026-01-01T00:00:01Z'; event='job.started'; event_id='a'; job_id='j8'}),
        '{bad json',
        (New-EventLine @{ts='2026-01-01T00:00:02Z'; event='job.done'; event_id='b'; job_id='j8'})
    )
    Write-Events $d8 $lines
    $r = Run-State $d8 @('-Json')
    $json = $r.text | ConvertFrom-Json
    Assert ([int]$json.invalid_lines -eq 1) ('C8 invalid_lines=1 (got ' + $json.invalid_lines + ')')
    Assert ($json.jobs.j8.status -eq 'done') 'C8 job still done'

    # Case 9: -JobId filter
    $d9 = Join-Path $temp 'c9'; New-Item -ItemType Directory -Path $d9 -Force | Out-Null
    $lines = @(
        (New-EventLine @{ts='2026-01-01T00:00:01Z'; event='job.started'; event_id='a'; job_id='jx'}),
        (New-EventLine @{ts='2026-01-01T00:00:02Z'; event='job.started'; event_id='b'; job_id='jy'})
    )
    Write-Events $d9 $lines
    $r = Run-State $d9 @('-Json', '-JobId', 'jx')
    $json = $r.text | ConvertFrom-Json
    Assert ($json.jobs.PSObject.Properties.Name -contains 'jx') 'C9 jx present'
    Assert (-not ($json.jobs.PSObject.Properties.Name -contains 'jy')) 'C9 jy filtered out'

    # Case 10: -Since filter
    $d10 = Join-Path $temp 'c10'; New-Item -ItemType Directory -Path $d10 -Force | Out-Null
    $lines = @(
        (New-EventLine @{ts='2026-01-01T00:00:01Z'; event='job.started'; event_id='a'; job_id='old'}),
        (New-EventLine @{ts='2026-01-02T00:00:01Z'; event='job.started'; event_id='b'; job_id='new'})
    )
    Write-Events $d10 $lines
    $r = Run-State $d10 @('-Json', '-Since', '2026-01-02T00:00:00Z')
    $json = $r.text | ConvertFrom-Json
    Assert (-not ($json.jobs.PSObject.Properties.Name -contains 'old')) 'C10 old filtered by Since'
    Assert ($json.jobs.PSObject.Properties.Name -contains 'new') 'C10 new present'

    # Case 11: legacy progress fallback
    $d11 = Join-Path $temp 'c11'; New-Item -ItemType Directory -Path $d11 -Force | Out-Null
    $meta = @{ts='2026-01-01T00:00:00Z'; job_id='legacy1'; target='t'; slice='s'; worker='w'; model='m'; plan_id='p'}
    [System.IO.File]::WriteAllText((Join-Path $d11 'legacy1.meta.json'), ($meta | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
    $progressLines = @(
        'START 2026-01-01T00:00:01Z legacy1',
        'STEP 1 2026-01-01T00:00:02Z do thing',
        'STEP 2 2026-01-01T00:00:03Z do thing2',
        'DONE 2026-01-01T00:00:04Z'
    )
    [System.IO.File]::WriteAllText((Join-Path $d11 'legacy1.progress'), ($progressLines -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    $r = Run-State $d11 @('-Json', '-Legacy')
    $json = $r.text | ConvertFrom-Json
    $j = $json.jobs.legacy1
    Assert ($j.source -eq 'legacy') ('C11 source legacy (got ' + $j.source + ')')
    Assert ($j.status -eq 'done') ('C11 status done (got ' + $j.status + ')')
    Assert ([bool]$j.terminal -eq $true) 'C11 terminal true'
    Assert ([int]$j.step_count -eq 2) ('C11 step_count=2 (got ' + $j.step_count + ')')
    Assert ([int]$j.last_step -eq 2) ('C11 last_step=2 (got ' + $j.last_step + ')')

    # Case 12: -OutFile writes valid JSON
    $d12 = Join-Path $temp 'c12'; New-Item -ItemType Directory -Path $d12 -Force | Out-Null
    $lines = @(
        (New-EventLine @{ts='2026-01-01T00:00:01Z'; event='job.started'; event_id='a'; job_id='j12'})
    )
    Write-Events $d12 $lines
    $outFile = Join-Path $temp 'out.json'
    $r = Run-State $d12 @('-OutFile', $outFile)
    Assert ($r.code -eq 0) 'C12 exit 0'
    Assert (Test-Path -LiteralPath $outFile) 'C12 outfile exists'
    $parsed = Get-Content -LiteralPath $outFile -Raw | ConvertFrom-Json
    Assert ($parsed.version -eq 1) 'C12 valid JSON version 1'

    # Case 14: lease fields are exposed from the lease file
    $d14 = Join-Path $temp 'c14'; New-Item -ItemType Directory -Path $d14 -Force | Out-Null
    $leases14 = Join-Path $d14 'leases'; New-Item -ItemType Directory -Path $leases14 -Force | Out-Null
    $lines = @(
        (New-EventLine @{ts='2026-01-01T00:00:01Z'; event='job.started'; event_id='a'; job_id='j14'})
    )
    Write-Events $d14 $lines
    $lease14 = [ordered]@{job_id='j14'; owner='hy4-flash-ops'; epoch=3; acquired_at='2026-01-01T00:00:00Z'; renewed_at='2026-01-01T00:00:01Z'; expires_at='2026-01-01T00:15:01Z'}
    [System.IO.File]::WriteAllText((Join-Path $leases14 'j14.json'), ($lease14 | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    $r = Run-State $d14 @('-Json')
    $json = $r.text | ConvertFrom-Json
    Assert ($json.jobs.j14.lease.owner -eq 'hy4-flash-ops') 'C14 lease owner exposed'
    Assert ([int]$json.jobs.j14.lease.epoch -eq 3) 'C14 lease epoch exposed'
    Assert ($json.jobs.j14.lease_owner -eq 'hy4-flash-ops') 'C14 flat lease_owner exposed'
    Assert ([int]$json.jobs.j14.lease_epoch -eq 3) 'C14 flat lease_epoch exposed'

    # Default output format
    $r2 = Run-State $d1 @()
    Assert ($r2.text -match '^JOB j1 status=done terminal=true step=2 model=m1 source=events') 'C13 default line format'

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
