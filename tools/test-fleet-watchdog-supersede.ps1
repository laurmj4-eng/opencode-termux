$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$watchdog = Join-Path $root 'tools\fleet-progress-watchdog.ps1'
$tmp = Join-Path $env:TEMP ('fleet-supersede-test-' + [guid]::NewGuid().ToString('N'))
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

function New-StaleJob([string]$dir, [string]$id, [bool]$withSuccessor) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $old = [DateTime]::UtcNow.AddMinutes(-15).ToString('o', $invariant)
    $now = [DateTime]::UtcNow.ToString('o', $invariant)
    $meta = [ordered]@{
        ts = $old
        job_id = $id
        target = 'repo:test'
        slice = 'supersede regression'
        worker = 'test-worker'
        model = 'opencode/test-free'
        fallback_chain = @('next-worker/opencode/next-free')
        plan_id = 'p1-structural-v0'
        created_at = $old
    }
    $metaPath = Join-Path $dir ($id + '.meta.json')
    [System.IO.File]::WriteAllText($metaPath, ($meta | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    $progressPath = Join-Path $dir ($id + '.progress')
    $lines = @(
        ('START ' + $old + ' ' + $id),
        ('STEP 1 ' + $old + ' probe')
    )
    [System.IO.File]::WriteAllText($progressPath, (($lines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    Set-ItemProperty -LiteralPath $progressPath -Name LastWriteTimeUtc -Value ([DateTime]::UtcNow.AddMinutes(-15))
    if ($withSuccessor) {
        $successorPath = Join-Path $dir ($id + '-fb1.progress')
        $successor = @(
            ('START ' + $now + ' ' + $id + '-fb1'),
            ('DONE ' + $now)
        )
        [System.IO.File]::WriteAllText($successorPath, (($successor -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    }
}

function Invoke-Scan([string]$dir) {
    $marker = Join-Path $dir 'fallback-ran.txt'
    $fallback = "Set-Content -LiteralPath '" + $marker + "' -Value 'ran'"
    $args = @(
        '-Dir', $dir,
        '-Once',
        '-All',
        '-StaleMinutes', '1',
        '-FallbackCommand', $fallback,
        '-StallLog', (Join-Path $dir 'stalls.jsonl'),
        '-AlertFile', (Join-Path $dir 'boss-alerts.jsonl'),
        '-LogFile', (Join-Path $dir 'watchdog.log'),
        '-HealthFile', (Join-Path $dir 'watchdog-health.json'),
        '-ScanLeaseTtlSeconds', '60'
    )
    return Invoke-Child $watchdog $args
}

try {
    $succ = Join-Path $tmp 'with-successor'
    New-StaleJob $succ 'job-succ' $true
    $r1 = Invoke-Scan $succ
    $marker1 = Join-Path $succ 'fallback-ran.txt'
    $log1 = Join-Path $succ 'watchdog.log'
    $logText1 = if (Test-Path -LiteralPath $log1) { Get-Content -LiteralPath $log1 -Raw } else { '' }
    Assert-True (-not (Test-Path -LiteralPath $marker1)) 'S1 successor suppresses fallback'
    Assert-True ($logText1 -match 'FALLBACK_SKIP task=job-succ reason=successor-progress') 'S2 successor skip is logged'

    $ctrl = Join-Path $tmp 'control'
    New-StaleJob $ctrl 'job-ctrl' $false
    $r2 = Invoke-Scan $ctrl
    $marker2 = Join-Path $ctrl 'fallback-ran.txt'
    Assert-True (Test-Path -LiteralPath $marker2) 'S3 control job runs fallback'
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -gt 0) {
    Write-Output "RESULT FAIL failures=$failures"
    exit 1
}
Write-Output 'RESULT PASS failures=0'
exit 0
