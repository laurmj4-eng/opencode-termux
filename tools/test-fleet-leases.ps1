$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$leaseScript = Join-Path $root 'tools\fleet-lease.ps1'
$jobScript = Join-Path $root 'tools\fleet-job.ps1'
$watchdog = Join-Path $root 'tools\fleet-progress-watchdog.ps1'
$heartbeat = Join-Path $root 'tools/fleet-heartbeat.ps1'
$tmp = Join-Path $env:TEMP ('fleet-leases-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$failures = 0
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

function Assert-True([bool]$condition, [string]$name) {
    if ($condition) { Write-Output ('PASS ' + $name) }
    else { Write-Output ('FAIL ' + $name); $script:failures++ }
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
    return [pscustomobject]@{
        Exit = $code
        Output = (($output | ForEach-Object { [string]$_ }) -join "`n")
    }
}

function New-Dir([string]$name) {
    $path = Join-Path $tmp $name
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    return $path
}

function Get-Lease([string]$dir, [string]$jobId) {
    $path = Join-Path (Join-Path $dir 'leases') ($jobId + '.json')
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    return (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json)
}

function Write-LeaseFile([string]$dir, [string]$jobId, [string]$owner, [int]$epoch, [string]$expiresAt) {
    $leases = Join-Path $dir 'leases'
    if (-not (Test-Path -LiteralPath $leases)) { New-Item -ItemType Directory -Path $leases -Force | Out-Null }
    $record = [ordered]@{
        job_id = $jobId
        owner = $owner
        epoch = $epoch
        acquired_at = ([DateTime]::UtcNow.AddMinutes(-5)).ToString('o', $invariant)
        renewed_at = ([DateTime]::UtcNow.AddMinutes(-5)).ToString('o', $invariant)
        expires_at = $expiresAt
    }
    [System.IO.File]::WriteAllText((Join-Path $leases ($jobId + '.json')), ($record | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
}

function Set-Age([string]$path, [int]$minutes) {
    Set-ItemProperty -LiteralPath $path -Name LastWriteTimeUtc -Value ([DateTime]::UtcNow.AddMinutes(-$minutes))
}

function Get-Events([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    return @(Get-Content -LiteralPath $path | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}

function Get-StateAttempts([string]$dir, [string]$jobId) {
    $path = Join-Path $dir ($jobId + '.state.json')
    if (-not (Test-Path -LiteralPath $path)) { return 0 }
    try { return [int]((Get-Content -LiteralPath $path -Raw | ConvertFrom-Json).attempts) } catch { return 0 }
}

try {
    # 1. acquire creates a complete lease file
    $d1 = New-Dir 'acquire'
    $r = Invoke-Child $leaseScript @('-Acquire', '-JobId', 'j1', '-Owner', 'w1', '-TtlSeconds', '60', '-Dir', $d1, '-Json')
    Assert-True ($r.Exit -eq 0) 'L1 acquire exits 0'
    $lease1 = Get-Lease $d1 'j1'
    Assert-True ($null -ne $lease1) 'L2 lease file exists'
    Assert-True ($lease1.owner -eq 'w1') 'L3 lease owner recorded'
    Assert-True ([int]$lease1.epoch -eq 1) 'L4 initial epoch is 1'
    Assert-True ($lease1.acquired_at -and $lease1.renewed_at -and $lease1.expires_at) 'L5 lease timestamps present'

    # 2. duplicate acquire is held
    $r = Invoke-Child $leaseScript @('-Acquire', '-JobId', 'j1', '-Owner', 'w2', '-TtlSeconds', '60', '-Dir', $d1)
    Assert-True ($r.Exit -eq 1) 'L6 duplicate acquire exits 1'
    Assert-True ($r.Output -match '^LEASE_HELD owner=w1 expires_at=') 'L7 duplicate acquire reports LEASE_HELD'

    # 3. renew rejects wrong owner and wrong epoch
    $r = Invoke-Child $leaseScript @('-Renew', '-JobId', 'j1', '-Owner', 'w2', '-Epoch', '1', '-Dir', $d1)
    Assert-True ($r.Exit -eq 1 -and $r.Output -match '^LEASE_STALE owner=w1 epoch=1') 'L8 renew wrong owner rejected'
    $r = Invoke-Child $leaseScript @('-Renew', '-JobId', 'j1', '-Owner', 'w1', '-Epoch', '9', '-Dir', $d1)
    Assert-True ($r.Exit -eq 1 -and $r.Output -match '^LEASE_STALE owner=w1 epoch=1') 'L9 renew wrong epoch rejected'

    # 4. correct renew extends expiry without changing epoch
    $before = [DateTime]::Parse([string]$lease1.expires_at, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    Start-Sleep -Milliseconds 50
    $r = Invoke-Child $leaseScript @('-Renew', '-JobId', 'j1', '-Owner', 'w1', '-Epoch', '1', '-TtlSeconds', '120', '-Dir', $d1, '-Json')
    Assert-True ($r.Exit -eq 0) 'L10 correct renew exits 0'
    $lease1b = Get-Lease $d1 'j1'
    $after = [DateTime]::Parse([string]$lease1b.expires_at, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    Assert-True ([int]$lease1b.epoch -eq 1) 'L11 renew keeps epoch'
    Assert-True ($after -gt $before) 'L12 renew extends expiry'

    # 5. expiry blocks acquire and allows takeover with epoch increment
    $d2 = New-Dir 'expiry'
    $null = Invoke-Child $leaseScript @('-Acquire', '-JobId', 'j2', '-Owner', 'old', '-TtlSeconds', '60', '-Dir', $d2)
    $past = [DateTime]::UtcNow.AddMinutes(-5).ToString('o', $invariant)
    Write-LeaseFile $d2 'j2' 'old' 1 $past
    $r = Invoke-Child $leaseScript @('-Check', '-JobId', 'j2', '-Dir', $d2)
    Assert-True ($r.Exit -eq 1 -and $r.Output -match '^LEASE_EXPIRED$') 'L13 check reports LEASE_EXPIRED'
    $r = Invoke-Child $leaseScript @('-Acquire', '-JobId', 'j2', '-Owner', 'new', '-Dir', $d2)
    Assert-True ($r.Exit -eq 1 -and $r.Output -match '^LEASE_EXPIRED$') 'L14 acquire on expired lease fails closed'
    $r = Invoke-Child $leaseScript @('-Takeover', '-JobId', 'j2', '-Owner', 'new', '-TtlSeconds', '60', '-Dir', $d2, '-Json')
    Assert-True ($r.Exit -eq 0) 'L15 takeover of expired lease exits 0'
    $lease2 = Get-Lease $d2 'j2'
    Assert-True ($lease2.owner -eq 'new' -and [int]$lease2.epoch -eq 2) 'L16 takeover increments epoch and changes owner'

    # 6. takeover of a live lease by another owner is refused; same owner increments
    $d3 = New-Dir 'takeover'
    $null = Invoke-Child $leaseScript @('-Acquire', '-JobId', 'j3', '-Owner', 'a', '-TtlSeconds', '60', '-Dir', $d3)
    $r = Invoke-Child $leaseScript @('-Takeover', '-JobId', 'j3', '-Owner', 'b', '-Dir', $d3)
    Assert-True ($r.Exit -eq 1 -and $r.Output -match '^LEASE_HELD owner=a') 'L17 takeover by other owner refused'
    $r = Invoke-Child $leaseScript @('-Takeover', '-JobId', 'j3', '-Owner', 'a', '-TtlSeconds', '60', '-Dir', $d3, '-Json')
    Assert-True ($r.Exit -eq 0) 'L18 same-owner takeover exits 0'
    $lease3 = Get-Lease $d3 'j3'
    Assert-True ([int]$lease3.epoch -eq 2) 'L19 same-owner takeover increments epoch'

    # 7. release is idempotent and check returns free
    $r = Invoke-Child $leaseScript @('-Release', '-JobId', 'j3', '-Owner', 'a', '-Epoch', '2', '-Dir', $d3)
    Assert-True ($r.Exit -eq 0) 'L20 release exits 0'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path (Join-Path $d3 'leases') 'j3.json'))) 'L21 lease file removed'
    $r = Invoke-Child $leaseScript @('-Release', '-JobId', 'j3', '-Owner', 'a', '-Epoch', '2', '-Dir', $d3)
    Assert-True ($r.Exit -eq 0) 'L22 second release is idempotent'
    $r = Invoke-Child $leaseScript @('-Check', '-JobId', 'j3', '-Dir', $d3)
    Assert-True ($r.Exit -eq 0 -and $r.Output -match '^LEASE_FREE$') 'L23 check reports LEASE_FREE'

    # 8. usage error
    $r = Invoke-Child $leaseScript @('-Acquire', '-Dir', $d3)
    Assert-True ($r.Exit -eq 2) 'L24 usage error exits 2'

    # 9. fleet-job merges a lease into meta and renews on bound updates
    $dj = New-Dir 'job'
    $jobArgs = @('-TaskId', 'lease-job', '-Target', '127.0.0.1', '-Slice', 'lease slice', '-TaskSessionId', 'ses-lease', '-Worker', 'hy4-flash-ops', '-Model', 'opencode/beam-free', '-PlanId', 'p1-structural-v0', '-Dir', $dj)
    $r = Invoke-Child $jobScript $jobArgs
    Assert-True ($r.Exit -eq 0) 'J1 fleet-job exits 0'
    $metaPath = Join-Path $dj 'lease-job.meta.json'
    $meta = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
    Assert-True ($meta.lease.owner -eq 'hy4-flash-ops') 'J2 meta lease owner recorded'
    Assert-True ([int]$meta.lease.epoch -eq 1) 'J3 meta lease epoch recorded'
    Assert-True ($null -ne (Get-Lease $dj 'lease-job')) 'J4 lease file created by fleet-job'
    Start-Sleep -Milliseconds 50
    $r = Invoke-Child $jobScript $jobArgs
    Assert-True ($r.Exit -eq 0) 'J5 bound update exits 0'
    $meta2 = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
    Assert-True ([int]$meta2.lease.epoch -eq 1) 'J6 bound update renews without epoch bump'
    Assert-True ([datetime]$meta2.lease.renewed_at -ge [datetime]$meta.lease.renewed_at) 'J7 bound update refreshes renewed_at'
    $r = Invoke-Child $jobScript @('-TaskId', 'lease-job', '-Target', '127.0.0.2', '-Slice', 'lease slice', '-Worker', 'other', '-Force', '-Dir', $dj)
    Assert-True ($r.Exit -ne 0 -and $r.Output -match 'lease renew failed') 'J8 wrong-owner forced update fails closed'
    $meta3 = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
    Assert-True ($meta3.lease.owner -eq 'hy4-flash-ops') 'J9 failed update does not overwrite lease owner'
    Start-Sleep -Milliseconds 50
    $r = Invoke-Child $heartbeat @('-TaskId', 'lease-job', '-Event', 'STEP', '-Command', 'renew lease', '-Dir', $dj)
    Assert-True ($r.Exit -eq 0) 'J10 heartbeat exits 0'
    $leaseAfterHeartbeat = Get-Lease $dj 'lease-job'
    Assert-True ([datetime]$leaseAfterHeartbeat.renewed_at -ge [datetime]$meta2.lease.renewed_at) 'J11 heartbeat renews job lease'

    # 10. watchdog scan lease held skips the scan
    $ds = New-Dir 'scan-held'
    $future = [DateTime]::UtcNow.AddMinutes(10).ToString('o', $invariant)
    Write-LeaseFile $ds 'watchdog-scan' 'watchdog' 2 $future
    $stallLogS = Join-Path $ds 'stalls.jsonl'
    $healthS = Join-Path $ds 'watchdog-health.json'
    $r = Invoke-Child $watchdog @('-Dir', $ds, '-Once', '-StallLog', $stallLogS, '-LogFile', (Join-Path $ds 'watchdog.log'), '-HealthFile', $healthS, '-ScanLeaseTtlSeconds', '60')
    Assert-True ($r.Exit -eq 0) 'W1 held scan lease exits 0'
    Assert-True ($r.Output -match 'SCAN_LEASE_HELD') 'W2 held scan lease emits SCAN_LEASE_HELD'
    $health = Get-Content -LiteralPath $healthS -Raw | ConvertFrom-Json
    Assert-True ($health.scan_lease_status -eq 'held') 'W3 health records held scan lease'
    Assert-True ([int]$health.scan_lease_epoch -eq 2) 'W4 health records held lease epoch'
    Assert-True ((Get-Events $stallLogS).Count -eq 0) 'W5 held scan lease writes no stall events'

    # 11. expired watchdog scan lease is taken over and logged in health
    $dt = New-Dir 'scan-takeover'
    $past = [DateTime]::UtcNow.AddMinutes(-10).ToString('o', $invariant)
    Write-LeaseFile $dt 'watchdog-scan' 'watchdog' 4 $past
    $logT = Join-Path $dt 'watchdog.log'
    $healthT = Join-Path $dt 'watchdog-health.json'
    $r = Invoke-Child $watchdog @('-Dir', $dt, '-Once', '-StallLog', (Join-Path $dt 'stalls.jsonl'), '-LogFile', $logT, '-HealthFile', $healthT, '-ScanLeaseTtlSeconds', '60')
    Assert-True ($r.Exit -in @(0, 2)) 'W6 expired scan lease scan completes'
    Assert-True ($r.Output -match 'SCAN_LEASE_TAKEOVER') 'W7 takeover is logged'
    $health2 = Get-Content -LiteralPath $healthT -Raw | ConvertFrom-Json
    Assert-True ($health2.scan_lease_status -eq 'takeover') 'W8 health records takeover'
    Assert-True ([int]$health2.scan_lease_epoch -eq 5) 'W9 health records incremented epoch'
    Assert-True ([bool]$health2.scan_lease_takeover -eq $true) 'W10 health records takeover flag'
    Assert-True ([bool]$health2.scan_lease_takeover_at) 'W11 health records takeover timestamp'

    # 12. -PlanId and -Since scope filters exclude old/mismatched jobs but scan in-scope jobs
    $dscope = New-Dir 'scope'
    $since = [DateTime]::UtcNow.AddMinutes(-10).ToString('o', $invariant)

    $null = Invoke-Child $jobScript @('-TaskId', 'old-job', '-Target', '127.0.0.1', '-Slice', 'old', '-Worker', 'hy4-flash-ops', '-PlanId', 'p1-structural-v0', '-Dir', $dscope)
    $null = Invoke-Child $heartbeat @('-TaskId', 'old-job', '-Event', 'START', '-Dir', $dscope)
    Set-Age (Join-Path $dscope 'old-job.meta.json') 120
    Set-Age (Join-Path $dscope 'old-job.progress') 120

    $null = Invoke-Child $jobScript @('-TaskId', 'other-plan', '-Target', '127.0.0.1', '-Slice', 'other', '-Worker', 'hy4-flash-ops', '-PlanId', 'other-plan', '-Dir', $dscope)
    $null = Invoke-Child $heartbeat @('-TaskId', 'other-plan', '-Event', 'START', '-Dir', $dscope)
    Set-Age (Join-Path $dscope 'other-plan.meta.json') 8
    Set-Age (Join-Path $dscope 'other-plan.progress') 8

    $null = Invoke-Child $jobScript @('-TaskId', 'in-scope', '-Target', '127.0.0.1', '-Slice', 'current', '-Worker', 'hy4-flash-ops', '-PlanId', 'p1-structural-v0', '-Dir', $dscope)
    $null = Invoke-Child $heartbeat @('-TaskId', 'in-scope', '-Event', 'START', '-Dir', $dscope)
    Set-Age (Join-Path $dscope 'in-scope.meta.json') 8
    Set-Age (Join-Path $dscope 'in-scope.progress') 8

    $stallLogScope = Join-Path $dscope 'stalls.jsonl'
    $alertScope = Join-Path $dscope 'boss-alerts.jsonl'
    $healthScope = Join-Path $dscope 'watchdog-health.json'
    $r = Invoke-Child $watchdog @('-Dir', $dscope, '-Once', '-StaleMinutes', '5', '-Since', $since, '-PlanId', 'p1-structural-v0', '-StallLog', $stallLogScope, '-AlertFile', $alertScope, '-LogFile', (Join-Path $dscope 'watchdog.log'), '-HealthFile', $healthScope, '-ScanLeaseTtlSeconds', '60')
    Assert-True ($r.Exit -eq 0) 'S1 scoped scan emits an in-scope action'
    $stallEvents = @(Get-Events $stallLogScope | Where-Object { $_.event -eq 'stalled' })
    $stallTasks = @($stallEvents | ForEach-Object { [string]$_.task })
    Assert-True ($stallTasks -contains 'in-scope') 'S2 in-scope job is scanned'
    Assert-True ($stallTasks -notcontains 'old-job') 'S3 job older than -Since is excluded'
    Assert-True ($stallTasks -notcontains 'other-plan') 'S4 mismatched plan_id is excluded'
    $alertEvents = @(Get-Events $alertScope)
    $alertTasks = @($alertEvents | ForEach-Object { [string]$_.task })
    Assert-True ($alertTasks -notcontains 'old-job') 'S5 old job emits no boss alert'
    Assert-True ($alertTasks -notcontains 'other-plan') 'S6 mismatched job emits no boss alert'
    Assert-True ((Get-StateAttempts $dscope 'old-job') -eq 0) 'S7 old job is not resumed'
    Assert-True ((Get-StateAttempts $dscope 'other-plan') -eq 0) 'S8 mismatched job is not resumed'
    Assert-True ((Get-StateAttempts $dscope 'in-scope') -ge 1) 'S9 in-scope job is resumed'
    $healthScopeObj = Get-Content -LiteralPath $healthScope -Raw | ConvertFrom-Json
    Assert-True ([int]$healthScopeObj.scan_actions -ge 1) 'S10 health records scoped scan actions'
} catch {
    Write-Output ('FAIL unexpected: ' + $_.Exception.Message)
    $script:failures++
} finally {
    if (Test-Path -LiteralPath $tmp) {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($script:failures -eq 0) {
    Write-Output 'RESULT PASS failures=0'
    exit 0
}
Write-Output ('RESULT FAIL failures=' + $script:failures)
exit 1
