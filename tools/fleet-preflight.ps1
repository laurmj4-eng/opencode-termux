param(
    [string]$Model,
    [int]$TimeoutSeconds = 30,
    [string]$Registry = '',
    [string]$ProbeText = '',
    [switch]$DryRun
)

$ErrorActionPreference = 'Continue'

function Get-PSHostPath {
    $c = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($c -and $c.Source) { return $c.Source }
    $c = Get-Command powershell -ErrorAction SilentlyContinue
    if ($c -and $c.Source) { return $c.Source }
    return 'powershell.exe'
}
$repoRoot = Split-Path -Parent $PSScriptRoot

if (-not $Registry) {
    $Registry = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet/models.json'
}
$Registry = [IO.Path]::GetFullPath($Registry)

if ($DryRun) {
    Write-Output "PREFLIGHT_DRYRUN model=$Model"
    exit 0
}

# Registry cooldown gate: a model already cooled by fleet-models must never be
# dispatched, even when this script is called without fleet-job.ps1.
if ($Model -and (Test-Path -LiteralPath $Registry)) {
    $modelsScript = Join-Path $PSScriptRoot 'fleet-models.ps1'
    if (Test-Path -LiteralPath $modelsScript) {
        $registryCheck = & powershell -NoProfile -ExecutionPolicy Bypass -File $modelsScript -Registry $Registry -Get $Model 2>&1
        $registryExit = $LASTEXITCODE
        if ($registryExit -ne 0) {
            Write-Output "MODEL_COOLED model=$Model reason=registry"
            $registryCheck | ForEach-Object { Write-Output $_ }
            exit 1
        }
    }
}

$pattern = '(?i)free usage limit|free usage exceeded|usage limit|quota|rate limit|429|insufficient'

$probeOutput = ''
$exitCode = 0

if ($ProbeText -ne '') {
    $probeOutput = $ProbeText
    $exitCode = 0
} else {
    $cmd = Get-Command opencode -ErrorAction SilentlyContinue
    if (-not $cmd) {
        Write-Output 'PREFLIGHT_SKIPPED reason=opencode-missing'
        exit 0
    }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $exe = [string]$cmd.Source
        # The CLI expects a provider-qualified id; bare roster names resolve to UnknownError.
        $canaryModel = if ($Model -match '/') { $Model } else { 'opencode/' + $Model }
        $canaryArgs = 'run --model ' + $canaryModel + ' "Reply with exactly OK"'
        $ext = [IO.Path]::GetExtension($exe)
        if ($ext -ieq '.ps1') {
            $psi.FileName = Get-PSHostPath
            $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $exe + '" ' + $canaryArgs
        } elseif ($ext -ieq '.cmd' -or $ext -ieq '.bat') {
            $psi.FileName = $env:ComSpec
            $psi.Arguments = '/d /c ""' + $exe + '" ' + $canaryArgs + '"'
        } else {
            $psi.FileName = $exe
            $psi.Arguments = $canaryArgs
        }
        $psi.WorkingDirectory = $repoRoot
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
            try { $proc.Kill() } catch { }
            $proc.WaitForExit()
        }
        $exitCode = $proc.ExitCode
        $out = $stdoutTask.Result
        $err = $stderrTask.Result
        $probeOutput = ($out + "`n" + $err).Trim()
    } catch {
        $probeOutput = $_.Exception.Message
        $exitCode = 1
    }
}

$matched = $false
if ($probeOutput -match $pattern) { $matched = $true }
if ("$exitCode" -match $pattern) { $matched = $true }

# The canary prompt asks for exactly OK. The CLI can answer and then keep the
# TUI process alive past the timeout; WaitForExit/Kill then yields exit -1 even
# though the model responded. A standalone OK line is proof the model is alive.
$canaryOk = ($probeOutput -match '(?im)^\s*OK\s*$')

if ($matched) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'fleet-models.ps1') -Registry $Registry -Set $Model -Status cooled -CooldownMinutes 60 -Reason 'preflight usage limit'

    # A free-usage limit is a provider pool signal, not a per-model verdict.
    # Stamp the shared quota file so dispatch/fallbacks hold for the whole pool
    # instead of burning every hop in the chain.
    $quotaScript = Join-Path $PSScriptRoot 'fleet-quota.ps1'
    if (Test-Path -LiteralPath $quotaScript) {
        $quotaDir = Split-Path -Parent $Registry
        $detail = (($probeOutput -replace "`r?`n", ' | ') -replace '"', "'").Trim()
        if ($detail.Length -gt 300) { $detail = $detail.Substring(0, 300) }
        $quotaArgs = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $quotaScript,
            '-Dir', $quotaDir, '-Set', '-Source', 'preflight',
            '-Detail', $detail, '-TtlMinutes', '60', '-HoldFallback', '-Quiet'
        )
        if ($Model) { $quotaArgs += @('-Models', $Model) }
        & powershell @quotaArgs 2>&1 | Out-Null
        Write-Output ("PROVIDER_QUOTA_ACTIVE source=preflight model=" + $Model)
    }
    Write-Output "MODEL_COOLED model=$Model reason=preflight"
    exit 1
}

# Fail closed: a non-zero canary exit or a model-resolution error must never be
# reported as MODEL_OK. The quota regex above only covers usage-limit signals.
$modelErrorPattern = '(?i)model not found|unknown model|invalid model|not a valid model|no endpoints found|unauthorized|authentication failed|api key'
$modelError = ($probeOutput -match $modelErrorPattern)
if ($exitCode -ne 0 -or $modelError) {
    if ($canaryOk -and -not $modelError) {
        Write-Output "MODEL_OK model=$Model"
        exit 0
    }
    $reason = if ($modelError) { 'model not found' } else { 'canary exit ' + $exitCode }
    $cooldown = if ($modelError) { 1440 } else { 30 }
    $modelsScript = Join-Path $PSScriptRoot 'fleet-models.ps1'
    if ($Model -and (Test-Path -LiteralPath $Registry) -and (Test-Path -LiteralPath $modelsScript)) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $modelsScript -Registry $Registry -Set $Model -Status cooled -CooldownMinutes $cooldown -Reason $reason | Out-Null
    }
    $detail = (($probeOutput -replace "`r?`n", ' | ') -replace '"', "'").Trim()
    if ($detail.Length -gt 300) { $detail = $detail.Substring(0, 300) }
    Write-Output ("MODEL_INVALID model=" + $Model + " reason=" + $reason)
    if ($detail) { Write-Output ("MODEL_INVALID_DETAIL " + $detail) }
    exit 1
}

Write-Output "MODEL_OK model=$Model"
exit 0
