$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$heartbeat = Join-Path $root 'tools/fleet-heartbeat.ps1'
$jobTool = Join-Path $root 'tools\fleet-job.ps1'
$watchdog = Join-Path $root 'tools\fleet-progress-watchdog.ps1'
$tmp = Join-Path $env:TEMP ('watchdog-scope-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
$failures = 0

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

function Set-Age([string]$path, [int]$minutes) {
    Set-ItemProperty -LiteralPath $path -Name LastWriteTimeUtc -Value ([DateTime]::UtcNow.AddMinutes(-$minutes))
}

try {
    $dir = Join-Path $tmp 'scope'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null

    # job meta + progress file for the scoped job
    Invoke-Child $jobTool @('-TaskId', 'job-scope', '-Target', '127.0.0.1', '-Slice', 'slice 1', '-Worker', 'hy4-flash-ops', '-Model', 'opencode/beam-free', '-FallbackChain', 'iceman-ops/opencode/iceman-free', '-Dir', $dir) | Out-Null
    Invoke-Child $heartbeat @('-TaskId', 'job-scope', '-Event', 'START', '-Dir', $dir) | Out-Null
    $progress = Join-Path $dir 'job-scope.progress'
    Assert-True (Test-Path -LiteralPath (Join-Path $dir 'job-scope.meta.json')) 'S1 job meta created'
    Assert-True (Test-Path -LiteralPath $progress) 'S2 progress file created'

    # seed model-health that would trigger model-suspect (threshold=2)
    $nowUtc = [DateTime]::UtcNow.ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
    $health = [ordered]@{
        updated_utc   = $nowUtc
        window_minutes = 30
        threshold     = 2
        models        = @{
            'opencode/beam-free' = @{
                events        = @(
                    @{ ts = $nowUtc; task = 'job-scope'; event = 'stalled' },
                    @{ ts = $nowUtc; task = 'job-scope'; event = 'stalled' }
                )
                last_alert_utc = ''
            }
        }
    }
    $healthPath = Join-Path $dir 'model-health.json'
    [System.IO.File]::WriteAllText($healthPath, ($health | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))

    $stallLog = Join-Path $dir 'stalls.jsonl'
    $logFile = Join-Path $dir 'watchdog.log'
    $since = ([DateTime]::UtcNow.AddMinutes(-1)).ToString('o', [System.Globalization.CultureInfo]::InvariantCulture)
    $baseArgs = @('-Dir', $dir, '-Once', '-StaleMinutes', '5', '-Since', $since, '-StallLog', $stallLog, '-LogFile', $logFile)

    # Run 1: progress file is 2h old -> outside the -Since window -> no model-suspect
    Set-Age $progress 120
    $run1 = Invoke-Child $watchdog $baseArgs
    $suspect1 = @((Get-Events $stallLog) | Where-Object { $_.event -eq 'model-suspect' })
    Assert-True ($run1.Exit -eq 0 -or $run1.Exit -eq 2) 'S3 scoped run completes (exit 0 or 2)'
    Assert-True ($suspect1.Count -eq 0) 'S4 old job emits no model-suspect under -Since'

    # Run 2: same health, fresh progress file -> inside the window -> model-suspect emitted
    Set-Age $progress 0
    $run2 = Invoke-Child $watchdog $baseArgs
    $suspect2 = @((Get-Events $stallLog) | Where-Object { $_.event -eq 'model-suspect' })
    Assert-True ($run2.Exit -eq 0) 'S5 fresh job scan emits action (exit 0)'
    Assert-True ($suspect2.Count -eq 1) 'S6 fresh job emits exactly one model-suspect'
    Assert-True ($suspect2.Count -ge 1 -and $suspect2[0].model -eq 'opencode/beam-free') 'S7 suspect model recorded'
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failures -gt 0) {
    Write-Output "RESULT FAIL failures=$failures"
    exit 1
}
Write-Output 'RESULT PASS failures=0'
exit 0
