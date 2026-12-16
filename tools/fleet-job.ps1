[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$TaskId,

    [Parameter(Mandatory = $true)]
    [string]$Target,

    [Parameter(Mandatory = $true)]
    [string]$Slice,

    [string]$TaskSessionId,

    [string]$Worker,

    [string]$Model,

    [string[]]$FallbackChain = @(),
    [string]$Dir = '',

    [string]$Registry = '',
    [string]$PlanId = '',

    [switch]$Quiet,

    [switch]$Force,

    [switch]$Preflight,

    [string]$PreflightProbeText = '',

    # Provider-quota circuit breaker: refuse to dispatch into an exhausted free
    # pool. Override only after rotating the key/IP or confirming the window reset.
    [string]$QuotaFile,

    [switch]$SkipQuotaCheck
)

$ErrorActionPreference = 'Stop'

if (-not $Dir) { $Dir = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet' }

$invariant = [System.Globalization.CultureInfo]::InvariantCulture

$Dir = [IO.Path]::GetFullPath($Dir)
if (-not (Test-Path -LiteralPath $Dir)) {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
}

function Fail([string]$message, [int]$code = 2) {
    [Console]::Error.WriteLine('fleet-job: ' + $message)
    exit $code
}

function Invoke-Lease {
    param(
        [Parameter(Mandatory = $true)][string]$Mode,
        [Parameter(Mandatory = $true)][string]$JobId,
        [Parameter(Mandatory = $true)][string]$Owner,
        [int]$Epoch = 0
    )
    $leaseScript = Join-Path $PSScriptRoot 'fleet-lease.ps1'
    $leaseArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $leaseScript, '-Dir', $Dir, '-JobId', $JobId, '-TtlSeconds', '900', '-Json')
    if ($Mode -eq 'Acquire') {
        $leaseArgs += '-Acquire'
    } elseif ($Mode -eq 'Renew') {
        $leaseArgs += @('-Renew', '-Epoch', [string]$Epoch)
    } elseif ($Mode -eq 'Takeover') {
        $leaseArgs += @('-Takeover', '-Stale')
    } else {
        $leaseArgs += '-Check'
    }
    $leaseArgs += @('-Owner', $Owner)
    $output = & powershell @leaseArgs 2>&1
    $code = $LASTEXITCODE
    $text = (($output | ForEach-Object { [string]$_ }) -join "`n").Trim()
    $lease = $null
    try { $lease = $text | ConvertFrom-Json -ErrorAction Stop } catch { }
    return [pscustomobject]@{ Code = $code; Text = $text; Lease = $lease }
}

$TaskId = ([string]$TaskId).Trim()
if (-not $TaskId) { Fail 'TaskId is empty' }
if ($TaskId.Length -gt 80) { Fail ("TaskId is too long (max 80): " + $TaskId) }
if ($TaskId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
    Fail ("invalid TaskId '" + $TaskId + "': use letters, digits, dot, underscore, or hyphen; start alphanumeric")
}
if ($TaskId -match '\.$') {
    Fail ("invalid TaskId '" + $TaskId + "': trailing dot is not allowed (it creates a separate progress key)")
}

$safeId = $TaskId
$metaPath = Join-Path $Dir ($safeId + '.meta.json')
$progressPath = Join-Path $Dir ($safeId + '.progress')
$metaExists = Test-Path -LiteralPath $metaPath
$progressExists = Test-Path -LiteralPath $progressPath

$existing = $null
if ($metaExists) {
    try {
        $existing = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
    } catch {
        if (-not $Force) {
            Fail ("existing meta is unreadable at " + $metaPath + "; use -Force to replace it")
        }
    }

    if ($existing) {
        $existingJobId = [string]$existing.job_id
        if ($existingJobId -and $existingJobId -ne $TaskId) {
            Fail ("meta collision at " + $metaPath + ": it belongs to job " + $existingJobId)
        }
    }
}

if (-not $Force) {
    if ($metaExists) {
        if (-not $TaskSessionId) {
            Fail ("duplicate task '" + $TaskId + "': meta already exists at " + $metaPath + "; use -Force to replace it")
        }
        $existingTaskId = if ($existing) { [string]$existing.task_id } else { '' }
        if ($existingTaskId -and $existingTaskId -ne $TaskSessionId) {
            Fail ("task '" + $TaskId + "' is already bound to session " + $existingTaskId + "; refusing " + $TaskSessionId)
        }

        $mismatch = @()
        if ([string]$existing.target -ne $Target) { $mismatch += 'target' }
        if ([string]$existing.slice -ne $Slice) { $mismatch += 'slice' }
        if ($Worker -and [string]$existing.worker -and [string]$existing.worker -ne $Worker) { $mismatch += 'worker' }
        if ($Model -and [string]$existing.model -and [string]$existing.model -ne $Model) { $mismatch += 'model' }
        if ($mismatch.Count -gt 0) {
            Fail ("task '" + $TaskId + "' identity mismatch (" + ($mismatch -join ', ') + "); use -Force to replace it")
        }
    } elseif ($progressExists) {
        Fail ("progress already exists without meta at " + $progressPath + "; use -Force to attach a new meta")
    }
}

# Cooled-model gate: refuse to dispatch to a cooled model unless -Force.
$resolvedRegistry = if ($Registry) { [IO.Path]::GetFullPath($Registry) } else { Join-Path $Dir 'models.json' }
if ($Model -and -not $Force) {
    $modelsScript = Join-Path $PSScriptRoot 'fleet-models.ps1'
    & powershell -NoProfile -ExecutionPolicy Bypass -File $modelsScript -Registry $resolvedRegistry -Get $Model 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Output ("MODEL_COOLED model=" + $Model)
        exit 1
    }
}

# Provider-quota circuit breaker: a live quota window blocks dispatch before any
# meta or lease is written. This is provider-wide, not per-model.
if (-not $SkipQuotaCheck) {
    $quotaPath = if ($QuotaFile) { [IO.Path]::GetFullPath($QuotaFile) } else { Join-Path $Dir 'provider-quota.json' }
    if (Test-Path -LiteralPath $quotaPath) {
        $quotaBlocked = $false
        $quotaUntil = ''
        $quotaSource = ''
        $quotaModels = ''
        try {
            $quota = Get-Content -LiteralPath $quotaPath -Raw | ConvertFrom-Json
            $expires = [DateTime]::MinValue
            if ($quota.expires_at) {
                try {
                    $expires = [DateTime]::Parse([string]$quota.expires_at, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
                } catch { }
            }
            $hold = $true
            if ($null -ne $quota.PSObject.Properties['hold_fallback']) { $hold = [bool]$quota.hold_fallback }
            if ([bool]$quota.active -and $hold -and $expires -gt [DateTime]::UtcNow) {
                $quotaBlocked = $true
                $quotaUntil = [string]$quota.expires_at
                $quotaSource = [string]$quota.source
                $quotaModels = (@($quota.models) -join ',')
            }
        } catch { }
        if ($quotaBlocked) {
            Write-Output ('PROVIDER_QUOTA_ACTIVE until=' + $quotaUntil + ' source=' + $quotaSource + ' models=' + $quotaModels)
            exit 4
        }
    }
}

# Optional preflight canary: a live usage-limit signal blocks dispatch before any meta is written.
if ($Preflight -and $Model) {
    $preflightScript = Join-Path $PSScriptRoot 'fleet-preflight.ps1'
    if (Test-Path -LiteralPath $preflightScript) {
        $preflightArgs = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $preflightScript,
            '-Model', $Model,
            '-Registry', $resolvedRegistry
        )
        if ($PreflightProbeText) { $preflightArgs += @('-ProbeText', $PreflightProbeText) }
        & powershell @preflightArgs 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Output ("MODEL_COOLED model=" + $Model)
            exit 1
        }
    } else {
        Write-Output 'PREFLIGHT_SKIPPED reason=missing'
    }
}

# Job leases: a new job must acquire cleanly; an existing bound job renews its
# lease. Failure is fail-closed so two workers cannot both own the same job.
$leaseOwner = if ($Worker) { $Worker } elseif ($existing -and $existing.lease -and $existing.lease.owner) { [string]$existing.lease.owner } else { 'job' }
$leaseEpoch = 0
if ($existing -and $existing.lease -and $existing.lease.epoch) {
    $leaseEpoch = [int]$existing.lease.epoch
}
if ($metaExists) {
    $leaseView = Invoke-Lease -Mode 'Check' -JobId $TaskId -Owner $leaseOwner
    if ($leaseView.Code -ne 0 -and $null -eq $leaseView.Lease) {
        Fail ("lease check failed for job " + $TaskId + ": " + $leaseView.Text)
    }
    $leaseStatus = if ($leaseView.Lease) { [string]$leaseView.Lease.status } else { 'free' }
    if ($leaseStatus -eq 'held') {
        $heldOwner = [string]$leaseView.Lease.owner
        if ($Worker -and $heldOwner -and $heldOwner -ne $Worker) {
            Fail ("lease renew failed for job " + $TaskId + ": LEASE_HELD owner=" + $heldOwner)
        }
        if (-not $Worker -and $heldOwner) { $leaseOwner = $heldOwner }
        if ($leaseEpoch -le 0 -and $leaseView.Lease.epoch) { $leaseEpoch = [int]$leaseView.Lease.epoch }
        $leaseResult = Invoke-Lease -Mode 'Renew' -JobId $TaskId -Owner $leaseOwner -Epoch $leaseEpoch
        $leaseAction = 'renew'
    } elseif ($leaseStatus -eq 'expired') {
        $leaseResult = Invoke-Lease -Mode 'Takeover' -JobId $TaskId -Owner $leaseOwner -Epoch $leaseEpoch
        $leaseAction = 'takeover'
    } else {
        $leaseResult = Invoke-Lease -Mode 'Acquire' -JobId $TaskId -Owner $leaseOwner
        $leaseAction = 'legacy-acquisition'
    }
} else {
    $leaseResult = Invoke-Lease -Mode 'Acquire' -JobId $TaskId -Owner $leaseOwner
    $leaseAction = 'acquisition'
}
if ($leaseResult.Code -ne 0 -or $null -eq $leaseResult.Lease) {
    Fail ("lease " + $leaseAction + " failed for job " + $TaskId + ": " + $leaseResult.Text)
}

$meta = [ordered]@{}
if ($existing) {
    foreach ($property in $existing.PSObject.Properties) {
        $meta[$property.Name] = $property.Value
    }
}

# A forced replacement without a new session binding must not retain a stale one.
if ($Force -and -not $TaskSessionId -and $meta.Contains('task_id')) {
    $meta.Remove('task_id')
}

$meta['ts'] = [DateTime]::UtcNow.ToString('o', $invariant)
$meta['job_id'] = $TaskId
if ($TaskSessionId) { $meta['task_id'] = $TaskSessionId }
$meta['target'] = $Target
$meta['slice'] = $Slice
if ($Worker) { $meta['worker'] = $Worker }
if ($Model) { $meta['model'] = $Model }
if ($FallbackChain.Count -gt 0) {
    $chain = @()
    foreach ($item in $FallbackChain) {
        foreach ($part in ([string]$item -split ',')) {
            if ($part.Trim()) { $chain += $part.Trim() }
        }
    }
    if ($chain.Count -gt 0) { $meta['fallback_chain'] = @($chain) }
}
$meta['progress_file'] = $progressPath
$meta['commands_readonly'] = $true
if ($PlanId) { $meta['plan_id'] = $PlanId }
$meta['lease'] = [ordered]@{
    job_id      = [string]$leaseResult.Lease.job_id
    owner       = [string]$leaseResult.Lease.owner
    epoch       = [int]$leaseResult.Lease.epoch
    acquired_at = [string]$leaseResult.Lease.acquired_at
    renewed_at  = [string]$leaseResult.Lease.renewed_at
    expires_at  = [string]$leaseResult.Lease.expires_at
}

$tmpMetaPath = $metaPath + '.tmp'
try {
    $json = $meta | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($tmpMetaPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmpMetaPath -Destination $metaPath -Force
    if (-not $progressExists) {
        $seed = 'QUEUED ' + [DateTime]::UtcNow.ToString('o', $invariant) + ' ' + $safeId
        [System.IO.File]::WriteAllText($progressPath, $seed + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false)))
    }

    # Best-effort canonical event append. Never affects stdout or exit code.
    try {
        $eventsScript = Join-Path $PSScriptRoot 'fleet-events.ps1'
        if (Test-Path -LiteralPath $eventsScript) {
            function Sq([string]$s) { return "'" + ($s -replace "'", "''") + "'" }
            function Invoke-FleetEvent([hashtable]$p) {
                $parts = @("& $(Sq $eventsScript)")
                $parts += '-Append'
                $parts += ('-Dir ' + (Sq $p.Dir))
                $parts += ('-Event ' + (Sq $p.Event))
                $parts += ('-EventId ' + (Sq $p.EventId))
                $parts += ('-JobId ' + (Sq $p.JobId))
                $parts += ('-Status ' + (Sq $p.Status))
                if ($p.ContainsKey('PlanId') -and $p.PlanId) { $parts += ('-PlanId ' + (Sq $p.PlanId)) }
                if ($p.ContainsKey('TaskId') -and $p.TaskId) { $parts += ('-TaskId ' + (Sq $p.TaskId)) }
                if ($p.ContainsKey('Worker') -and $p.Worker) { $parts += ('-Worker ' + (Sq $p.Worker)) }
                if ($p.ContainsKey('Model') -and $p.Model) { $parts += ('-Model ' + (Sq $p.Model)) }
                if ($p.ContainsKey('Target')) { $parts += ('-Target ' + (Sq $p.Target)) }
                if ($p.ContainsKey('Slice')) { $parts += ('-Slice ' + (Sq $p.Slice)) }
                if ($p.ContainsKey('DataJson')) { $parts += ('-DataJson ' + (Sq $p.DataJson)) }
                $sb = $parts -join ' '
                $bytes = [System.Text.Encoding]::Unicode.GetBytes($sb)
                $enc = [Convert]::ToBase64String($bytes)
                & powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand $enc 2>&1 | Out-Null
            }

            $createdEventId = $TaskId + '-created-' + [DateTime]::UtcNow.Ticks
            $dataObj = [ordered]@{ dir = $Dir; progress_file = $progressPath }
            $dataJson = ($dataObj | ConvertTo-Json -Compress -Depth 6)
            Invoke-FleetEvent @{
                Dir = $Dir; Event = 'job.created'; EventId = $createdEventId; JobId = $TaskId
                Status = 'created'; PlanId = $PlanId
                TaskId = $(if ($TaskSessionId) { $TaskSessionId } else { $TaskId })
                Worker = $Worker; Model = $Model; Target = $Target; Slice = $Slice; DataJson = $dataJson
            }
        }
        if ($TaskSessionId) {
            $assignedEventId = $TaskId + '-assigned-' + [DateTime]::UtcNow.Ticks
            $dataObj2 = [ordered]@{ dir = $Dir; progress_file = $progressPath }
            $dataJson2 = ($dataObj2 | ConvertTo-Json -Compress -Depth 6)
            Invoke-FleetEvent @{
                Dir = $Dir; Event = 'job.assigned'; EventId = $assignedEventId; JobId = $TaskId
                Status = 'assigned'; PlanId = $PlanId; TaskId = $TaskSessionId
                Worker = $Worker; Model = $Model; Target = $Target; Slice = $Slice; DataJson = $dataJson2
            }
        }
    } catch {
        # best-effort: ignore
    }

    if (-not $Quiet) { Write-Output $metaPath }
    exit 0
} catch {
    Remove-Item -LiteralPath $tmpMetaPath -Force -ErrorAction SilentlyContinue
    [Console]::Error.WriteLine('fleet-job: meta write failed path=' + $metaPath + ' error=' + $_.Exception.Message)
    exit 1
}
