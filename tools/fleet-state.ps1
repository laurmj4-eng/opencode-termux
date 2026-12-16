[CmdletBinding()]
param(
    [string]$Dir = '',

    [string]$JobId = '',

    [string]$PlanId = '',

    [string]$Since = '',

    [switch]$Json,

    [string]$OutFile = '',

    [switch]$Legacy,

    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

if (-not $Dir) { $Dir = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet' }
$Dir = [IO.Path]::GetFullPath($Dir)

# Usage validation
$sinceUtc = $null
if ($Since) {
    try {
        $sinceUtc = [DateTime]::Parse($Since, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    } catch {
        try {
            $sinceUtc = [DateTime]::Parse($Since, $invariant, [System.Globalization.DateTimeStyles]::AssumeUniversal).ToUniversalTime()
        } catch {
            [Console]::Error.WriteLine('fleet-state: invalid -Since value: ' + $Since)
            exit 2
        }
    }
}

function Parse-IsoUtc([string]$value) {
    try { return [DateTime]::Parse($value, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() } catch { }
    try { return [DateTime]::Parse($value, $invariant, [System.Globalization.DateTimeStyles]::AssumeUniversal).ToUniversalTime() } catch { }
    return $null
}

function Get-LeaseInfo([string]$jobId, $meta = $null) {
    $lease = [ordered]@{
        job_id      = $jobId
        owner       = $null
        epoch       = 0
        acquired_at = $null
        renewed_at  = $null
        expires_at  = $null
    }
    if ($meta -and $meta.lease) {
        foreach ($field in @('owner', 'epoch', 'acquired_at', 'renewed_at', 'expires_at')) {
            if ($meta.lease.PSObject.Properties.Name -contains $field) { $lease[$field] = $meta.lease.$field }
        }
    }
    $leasePath = Join-Path (Join-Path $Dir 'leases') ($jobId + '.json')
    if (Test-Path -LiteralPath $leasePath) {
        try {
            $raw = Get-Content -LiteralPath $leasePath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            foreach ($field in @('owner', 'epoch', 'acquired_at', 'renewed_at', 'expires_at')) {
                if ($raw.PSObject.Properties.Name -contains $field) { $lease[$field] = $raw.$field }
            }
        } catch { }
    }
    $lease.epoch = [int]$lease.epoch
    return $lease
}

try {
    $eventsPath = Join-Path $Dir 'events.jsonl'

    $rawLines = @()
    if (Test-Path -LiteralPath $eventsPath) {
        $rawLines = @(Get-Content -LiteralPath $eventsPath -ErrorAction Stop)
    }

    $invalidLines = 0
    $parsedEvents = @()
    $fileIndex = 0
    foreach ($line in $rawLines) {
        $text = [string]$line
        if (-not $text.Trim()) { continue }
        $fileIndex++
        $obj = $null
        try {
            $obj = $text | ConvertFrom-Json -ErrorAction Stop
        } catch {
            $invalidLines++
            continue
        }
        if ($null -eq $obj -or $obj -is [string] -or $obj -is [array]) {
            $invalidLines++
            continue
        }
        $ts = [string]$obj.ts
        $ev = [string]$obj.event
        $eid = [string]$obj.event_id
        if (-not $ts -or -not $ev -or -not $eid) {
            $invalidLines++
            continue
        }
        $tsUtc = Parse-IsoUtc $ts
        if ($null -eq $tsUtc) {
            $invalidLines++
            continue
        }
        $parsedEvents += [pscustomobject]@{
            _index = $fileIndex
            _tsUtc = $tsUtc
            ts = $ts
            event = $ev
            event_id = $eid
            job_id = if ($obj.PSObject.Properties.Name -contains 'job_id') { [string]$obj.job_id } else { '' }
            plan_id = if ($obj.PSObject.Properties.Name -contains 'plan_id') { $obj.plan_id } else { $null }
            task_id = if ($obj.PSObject.Properties.Name -contains 'task_id') { $obj.task_id } else { $null }
            worker = if ($obj.PSObject.Properties.Name -contains 'worker') { $obj.worker } else { $null }
            model = if ($obj.PSObject.Properties.Name -contains 'model') { $obj.model } else { $null }
            target = if ($obj.PSObject.Properties.Name -contains 'target') { $obj.target } else { $null }
            slice = if ($obj.PSObject.Properties.Name -contains 'slice') { $obj.slice } else { $null }
            step = if ($obj.PSObject.Properties.Name -contains 'step') { $obj.step } else { $null }
            status = if ($obj.PSObject.Properties.Name -contains 'status') { $obj.status } else { $null }
            data = if ($obj.PSObject.Properties.Name -contains 'data') { $obj.data } else { $null }
            raw = $obj
        }
    }

    # Since filter
    if ($sinceUtc) {
        $parsedEvents = @($parsedEvents | Where-Object { $_._tsUtc -ge $sinceUtc })
    }

    # Sort by ts then file order
    $sorted = @($parsedEvents | Sort-Object -Property @{Expression={ $_._tsUtc }; Ascending=$true }, @{Expression={ $_._index }; Ascending=$true })

    # Fold per job_id
    $jobs = [ordered]@{}
    foreach ($ev in $sorted) {
        $jid = [string]$ev.job_id
        if (-not $jid) { continue }
        if (-not $jobs.Contains($jid)) {
            $jobs[$jid] = [ordered]@{
                job_id = $jid
                plan_id = $null
                task_id = $null
                worker = $null
                model = $null
                target = $null
                slice = $null
                status = $null
                terminal = $false
                last_event = $null
                last_event_ts = $null
                step_count = 0
                last_step = 0
                fallback_count = 0
                attempts = 0
                models = @()
                source = 'events'
                needs_attention = $false
                lease = $null
                lease_owner = $null
                lease_epoch = 0
                lease_expires_at = $null
                _modelsSeen = @{}
            }
        }
        $j = $jobs[$jid]

        foreach ($f in @('plan_id','task_id','worker','model','target','slice')) {
            $v = $ev.$f
            if ($null -ne $v -and [string]$v -ne '') { $j[$f] = $v }
        }

        if ($ev.model) {
            $m = [string]$ev.model
            if (-not $j._modelsSeen.Contains($m)) {
                $j._modelsSeen[$m] = $true
                $j.models = @($j.models) + $m
            }
        }

        if ($ev.event -eq 'job.step') { $j.step_count = [int]$j.step_count + 1 }
        if ($null -ne $ev.step) {
            try {
                $sv = [int]$ev.step
                if ($sv -gt [int]$j.last_step) { $j.last_step = $sv }
            } catch { }
        }

        if ($ev.event -eq 'fallback.ran') { $j.fallback_count = [int]$j.fallback_count + 1 }

        if ($null -ne $ev.data) {
            $attempt = $null
            try { $attempt = $ev.data.attempt } catch { $attempt = $null }
            if ($null -ne $attempt) {
                try {
                    $av = [int]$attempt
                    if ($av -gt [int]$j.attempts) { $j.attempts = $av }
                } catch { }
            }
        }

        # status
        $newStatus = $j.status
        if ($ev.event -like 'job.*') {
            $newStatus = $ev.event.Substring(4)
        }
        if ($null -ne $ev.status -and [string]$ev.status -ne '') {
            $newStatus = [string]$ev.status
        }
        if ($null -ne $newStatus -and [string]$newStatus -ne '') {
            $j.status = [string]$newStatus
        }

        $j.terminal = ($j.status -in @('done','limit','cancelled','blocked'))
        $j.needs_attention = ($j.status -in @('error','blocked'))

        $j.last_event = [string]$ev.event
        $j.last_event_ts = [string]$ev.ts

        if ([int]$j.fallback_count -gt [int]$j.attempts) { $j.attempts = [int]$j.fallback_count }
    }

    # Legacy fallback
    if ($Legacy) {
        $legacyIds = @()
        if (Test-Path -LiteralPath $Dir) {
            foreach ($f in (Get-ChildItem -LiteralPath $Dir -Filter '*.meta.json' -ErrorAction SilentlyContinue)) {
                $name = $f.Name
                $id = $name -replace '\.meta\.json$', ''
                if ($id) { $legacyIds += $id }
            }
            foreach ($f in (Get-ChildItem -LiteralPath $Dir -Filter '*.progress' -ErrorAction SilentlyContinue)) {
                $id = $f.BaseName
                if ($id) { $legacyIds += $id }
            }
        }
        $legacyIds = @($legacyIds | Select-Object -Unique)
        foreach ($lid in $legacyIds) {
            if ($jobs.Contains($lid)) { continue }
            $metaPath = Join-Path $Dir ($lid + '.meta.json')
            $progressPath = Join-Path $Dir ($lid + '.progress')
            $hasMeta = Test-Path -LiteralPath $metaPath
            $hasProgress = Test-Path -LiteralPath $progressPath
            if (-not $hasMeta -and -not $hasProgress) { continue }

            $meta = $null
            if ($hasMeta) {
                try { $meta = Get-Content -LiteralPath $metaPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop } catch { $meta = $null }
            }

            $state = [ordered]@{
                job_id = $lid
                plan_id = $null
                task_id = $null
                worker = $null
                model = $null
                target = $null
                slice = $null
                status = $null
                terminal = $false
                last_event = $null
                last_event_ts = $null
                step_count = 0
                last_step = 0
                fallback_count = 0
                attempts = 0
                models = @()
                source = 'legacy'
                needs_attention = $false
                lease = $null
                lease_owner = $null
                lease_epoch = 0
                lease_expires_at = $null
            }

            if ($meta) {
                foreach ($f in @('plan_id','task_id','worker','model','target','slice')) {
                    if ($meta.PSObject.Properties.Name -contains $f) {
                        $v = $meta.$f
                        if ($null -ne $v -and [string]$v -ne '') { $state[$f] = $v }
                    }
                }
                if ($meta.PSObject.Properties.Name -contains 'model' -and $meta.model) {
                    $state.models = @([string]$meta.model)
                }
            }

            if ($hasProgress) {
                $lines = @()
                try { $lines = @(Get-Content -LiteralPath $progressPath -ErrorAction Stop) } catch { $lines = @() }
                $stepCount = 0
                $lastStep = 0
                $status = $state.status
                $terminal = $false
                $needsAttention = $false
                $lastEvent = $null
                $lastTs = $null
                foreach ($pline in $lines) {
                    $clean = ([string]$pline).Trim()
                    if (-not $clean) { continue }
                    $clean = $clean.TrimStart([char]0xFEFF)
                    if (-not $clean) { continue }
                    $kw = ''
                    if ($clean -match '^(START|STEP|DONE|LIMIT|ERROR|CANCELLED|CANCELED|QUEUED)\b') {
                        $kw = $matches[1]
                    } else {
                        continue
                    }
                    $lastEvent = $kw
                    # extract ts
                    $tsVal = $null
                    if ($kw -eq 'STEP') {
                        if ($clean -match '^STEP\s+\d+\s+(\S+)') { $tsVal = $matches[1] }
                        elseif ($clean -match '^STEP\s+(\S+)') { $tsVal = $matches[1] }
                    } else {
                        if ($clean -match '^\S+\s+(\S+)') { $tsVal = $matches[1] }
                    }
                    if ($tsVal) {
                        $p = Parse-IsoUtc $tsVal
                        if ($p) { $lastTs = $tsVal }
                    }

                    switch ($kw) {
                        'START' { $status = 'started'; $terminal = $false; $needsAttention = $false }
                        'STEP' {
                            $stepCount++
                            $n = 0
                            if ($clean -match '^STEP\s+(\d+)') { $n = [int]$matches[1] }
                            if ($n -le 0) { $n = $stepCount }
                            if ($n -gt $lastStep) { $lastStep = $n }
                            $status = 'step'
                            $terminal = $false
                            $needsAttention = $false
                        }
                        'DONE' { $status = 'done'; $terminal = $true; $needsAttention = $false }
                        'LIMIT' { $status = 'limit'; $terminal = $true; $needsAttention = $false }
                        'ERROR' { $status = 'error'; $terminal = $false; $needsAttention = $true }
                        'CANCELLED' { $status = 'cancelled'; $terminal = $true; $needsAttention = $false }
                        'CANCELED' { $status = 'cancelled'; $terminal = $true; $needsAttention = $false }
                        'QUEUED' { $status = 'queued'; $terminal = $false; $needsAttention = $false }
                    }
                }
                $state.step_count = $stepCount
                $state.last_step = $lastStep
                $state.status = if ($status) { $status } else { $state.status }
                $state.terminal = $terminal
                $state.needs_attention = $needsAttention
                $state.last_event = if ($lastEvent) { $lastEvent } else { $state.last_event }
                $state.last_event_ts = if ($lastTs) { $lastTs } else { $state.last_event_ts }
            }

            if (-not $state.status) { $state.status = 'unknown' }
            $state.terminal = ($state.status -in @('done','limit','cancelled','blocked'))
            $state.needs_attention = ($state.status -in @('error','blocked'))
            $lease = Get-LeaseInfo $lid $meta
            $state.lease = $lease
            $state.lease_owner = $lease.owner
            $state.lease_epoch = [int]$lease.epoch
            $state.lease_expires_at = $lease.expires_at

            $jobs[$lid] = $state
        }
    }

    # Expose lease state for every job, whether it came from events or legacy files.
    foreach ($key in @($jobs.Keys)) {
        $lease = Get-LeaseInfo ([string]$key) $null
        $jobs[$key].lease = $lease
        $jobs[$key].lease_owner = $lease.owner
        $jobs[$key].lease_epoch = [int]$lease.epoch
        $jobs[$key].lease_expires_at = $lease.expires_at
    }

    # Clean helper keys and normalize
    $cleanJobs = [ordered]@{}
    foreach ($key in $jobs.Keys) {
        $j = $jobs[$key]
        $copy = [ordered]@{}
        foreach ($p in $j.Keys) {
            if ($p -eq '_modelsSeen') { continue }
            $copy[$p] = $j[$p]
        }
        if ($null -eq $copy.status -or [string]$copy.status -eq '') { $copy.status = 'unknown' }
        $copy.terminal = [bool]$copy.terminal
        $copy.needs_attention = [bool]$copy.needs_attention
        $copy.step_count = [int]$copy.step_count
        $copy.last_step = [int]$copy.last_step
        $copy.fallback_count = [int]$copy.fallback_count
        $copy.attempts = [int]$copy.attempts
        $copy.models = @($copy.models)
        $cleanJobs[$key] = $copy
    }

    # JobId filter
    if ($JobId) {
        $filtered = [ordered]@{}
        if ($cleanJobs.Contains($JobId)) { $filtered[$JobId] = $cleanJobs[$JobId] }
        $cleanJobs = $filtered
    }

    # PlanId filter (scope filter)
    if ($PlanId) {
        $filtered = [ordered]@{}
        foreach ($key in $cleanJobs.Keys) {
            $j = $cleanJobs[$key]
            $jp = ''
            if ($j.PSObject.Properties.Name -contains 'plan_id') { $jp = [string]$j.plan_id }
            if ($jp -eq $PlanId) { $filtered[$key] = $j }
        }
        $cleanJobs = $filtered
    }

    $result = [ordered]@{
        version = 1
        generated_at = [DateTime]::UtcNow.ToString('o', $invariant)
        dir = $Dir
        event_count = $parsedEvents.Count
        invalid_lines = $invalidLines
        jobs = $cleanJobs
    }

    $jsonText = $result | ConvertTo-Json -Depth 10

    if ($OutFile) {
        $outFull = [IO.Path]::GetFullPath($OutFile)
        $parent = Split-Path -Parent $outFull
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        $tmpPath = $outFull + '.tmp'
        $encoding = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($tmpPath, $jsonText, $encoding)
        Move-Item -LiteralPath $tmpPath -Destination $outFull -Force
    }

    if (-not $Quiet) {
        if ($Json) {
            Write-Output $jsonText
        } else {
            foreach ($key in $cleanJobs.Keys) {
                $j = $cleanJobs[$key]
                $termStr = if ($j.terminal) { 'true' } else { 'false' }
                Write-Output ("JOB " + $key + " status=" + $j.status + " terminal=" + $termStr + " step=" + $j.last_step + " model=" + [string]$j.model + " source=" + $j.source)
            }
        }
    }

    exit 0
} catch {
    [Console]::Error.WriteLine('fleet-state: ' + $_.Exception.Message)
    exit 1
}
