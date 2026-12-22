[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$fallback = Join-Path $PSScriptRoot 'fleet-fallback.ps1'
$startScript = Join-Path $PSScriptRoot 'start-fleet-progress-watchdog.ps1'
$temp = Join-Path ([IO.Path]::GetTempPath()) ('fallback-chain-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp -Force | Out-Null

$script:fails = 0
function Assert-True([bool]$condition, [string]$name) {
    if ($condition) {
        Write-Output ('PASS ' + $name)
    } else {
        $script:fails++
        Write-Output ('FAIL ' + $name)
    }
}

function New-Job([string]$task, [string[]]$chain) {
    $progress = Join-Path $temp ($task + '.progress')
    Set-Content -LiteralPath $progress -Value ('QUEUED ' + [DateTime]::UtcNow.ToString('o') + ' ' + $task) -Encoding UTF8
    $meta = Join-Path $temp ($task + '.meta.json')
    @{ task_id = $task; fallback_chain = $chain } | ConvertTo-Json | Set-Content -LiteralPath $meta -Encoding UTF8
    return [pscustomobject]@{ Progress = $progress; Meta = $meta }
}

function Invoke-DryRun([string]$task, $job) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $raw = & powershell -NoProfile -ExecutionPolicy Bypass -File $fallback -TaskId $task -Progress $job.Progress -Meta $job.Meta -Dir $temp -Attempt 1 -DryRun 2>&1
        $code = $LASTEXITCODE
        return [pscustomobject]@{ Code = $code; Text = (($raw | Out-String)) }
    } finally {
        $ErrorActionPreference = $previous
    }
}

try {
    # 1. Worker-only hop: model omitted, agent's pinned model applies.
    $job = New-Job 't1' @('iceman-ops', 'hy4-flash-ops')
    $run = Invoke-DryRun 't1' $job
    $code = $run.Code
    $text = $run.Text
    Assert-True ($code -eq 0) 'worker-only hop exits 0'
    Assert-True ($text -match 'worker=iceman-ops') 'worker-only hop resolves worker'
    Assert-True ($text -match '\[HOP\] worker=iceman-ops model=<agent-default>') 'worker-only hop logs agent-default model'

    # 2. Explicit worker/model hop still parses both fields.
    $job = New-Job 't2' @('iceman-ops/opencode/iceman-free')
    $run = Invoke-DryRun 't2' $job
    $code = $run.Code
    $text = $run.Text
    Assert-True ($code -eq 0) 'worker/model hop exits 0'
    Assert-True ($text -match 'worker=iceman-ops model=opencode/iceman-free') 'worker/model hop parses both fields'

    # 3. Empty chain still fails deterministically with exit 2, no terminating-error exit 1.
    $job = New-Job 't3' @()
    $run = Invoke-DryRun 't3' $job
    $code = $run.Code
    $text = $run.Text
    Assert-True ($code -eq 2) 'empty chain exits 2'
    Assert-True ($text -match 'no fallback worker') 'empty chain reports missing worker'
    Assert-True ($code -ne 1) 'empty chain is not a terminating-error exit 1'

    # 4. Launcher default: -UseFallbackScript implies auto-resume unless -NoAutoResume.
    $startText = Get-Content -LiteralPath $startScript -Raw
    Assert-True ($startText -match '\$effectiveAutoResume = \[bool\]\$AutoResume -or \(\[bool\]\$UseFallbackScript -and -not \[bool\]\$NoAutoResume\)') 'start script defaults auto-resume with fallback script'
    Assert-True ($startText -match 'if \(\$effectiveAutoResume\) \{ \$arguments \+= ''-AutoResume'' \}') 'start script forwards -AutoResume'
    Assert-True ($startText -match '\[switch\]\$NoAutoResume') 'start script exposes -NoAutoResume opt-out'
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:fails -gt 0) {
    Write-Output ('RESULT FAIL failures=' + $script:fails)
    exit 1
}
Write-Output 'RESULT PASS'
exit 0
