[CmdletBinding()]
param(
    [string]$Dir = '',

    [string]$LogPath = '',

    [string]$StateFile = '',

    # On the very first run, scan this much of the log tail instead of the whole
    # file. 256 KB is enough for the last few minutes of an active incident.
    [int]$LookbackBytes = 262144,

    # Hard cap per scan so a 10 GB log never blocks the watchdog.
    [int]$MaxReadBytes = 4194304,

    # Ignore log lines older than this. Guards first-run lookback against stale
    # quota errors from a previous day.
    [int]$LookbackMinutes = 30,

    [int]$TtlMinutes = 60,

    [switch]$Reset,

    [switch]$Json,

    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

if (-not $Dir) { $Dir = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet' }
$Dir = [IO.Path]::GetFullPath($Dir)
if (-not (Test-Path -LiteralPath $Dir)) {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
}
if (-not $StateFile) { $StateFile = Join-Path $Dir 'opencode-log.state.json' }
$StateFile = [IO.Path]::GetFullPath($StateFile)
$quotaScript = Join-Path $PSScriptRoot 'fleet-quota.ps1'

function Get-UtcNowText {
    return [DateTime]::UtcNow.ToString('o', $invariant)
}

function Write-AtomicText([string]$path, [string]$text) {
    $tmpPath = $path + '.tmp'
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($tmpPath, $text, $encoding)
    Move-Item -LiteralPath $tmpPath -Destination $path -Force
}

function Get-Key([string]$text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$text)
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash) -replace '-', '').Substring(0, 16)
    } finally {
        $sha.Dispose()
    }
}

function Resolve-OpenCodeLog {
    if ($LogPath) { return [IO.Path]::GetFullPath($LogPath) }
    if ($env:OPENCODE_LOG) { return [IO.Path]::GetFullPath([string]$env:OPENCODE_LOG) }
    $candidates = @()
    if ($env:USERPROFILE) {
        $candidates += (Join-Path $env:USERPROFILE '.local/share/opencode/log/opencode.log')
        $candidates += (Join-Path $env:USERPROFILE '.opencode/log/opencode.log')
    }
    if ($env:LOCALAPPDATA) {
        $candidates += (Join-Path $env:LOCALAPPDATA 'opencode/log/opencode.log')
    }
    if ($env:HOME) {
        $candidates += (Join-Path $env:HOME '.local/share/opencode/log/opencode.log')
    }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) { return [IO.Path]::GetFullPath($candidate) }
    }
    return ''
}

function Read-FileTail([string]$path, [long]$offset, [long]$maxBytes) {
    $stream = [System.IO.File]::Open($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete)
    try {
        $length = $stream.Length
        if ($offset -gt $length) { $offset = 0 }
        [void]$stream.Seek($offset, [System.IO.SeekOrigin]::Begin)
        $remaining = $length - $offset
        if ($remaining -le 0) { return [pscustomobject]@{ Offset = $length; Length = $length; Text = '' } }
        $readSize = [int][Math]::Min([long]$maxBytes, $remaining)
        $buffer = New-Object byte[] $readSize
        $read = $stream.Read($buffer, 0, $readSize)
        if ($read -le 0) { return [pscustomobject]@{ Offset = $length; Length = $length; Text = '' } }
        $text = [System.Text.Encoding]::UTF8.GetString($buffer, 0, $read)
        return [pscustomobject]@{ Offset = $offset; Length = $length; Bytes = $read; Text = $text }
    } finally {
        $stream.Dispose()
    }
}

# Find the first newline at or after approxOffset so the first line is complete.
function Get-AlignedOffset([string]$path, [long]$approxOffset) {
    if ($approxOffset -le 0) { return [long]0 }
    $stream = [System.IO.File]::Open($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete)
    try {
        $length = $stream.Length
        if ($approxOffset -ge $length) { return $length }
        [void]$stream.Seek($approxOffset, [System.IO.SeekOrigin]::Begin)
        $probe = New-Object byte[] 8192
        $read = $stream.Read($probe, 0, $probe.Length)
        for ($i = 0; $i -lt $read; $i++) {
            if ($probe[$i] -eq 10) { return [long]($approxOffset + $i + 1) }
        }
        return [long]($approxOffset + $read)
    } finally {
        $stream.Dispose()
    }
}

$logPath = Resolve-OpenCodeLog
if (-not $logPath -or -not (Test-Path -LiteralPath $logPath)) {
    $message = 'QUOTA_WATCH_SKIPPED reason=log-missing'
    if ($logPath) { $message += ' path=' + $logPath }
    if (-not $Quiet) { Write-Output $message }
    if ($Json) {
        Write-Output (@{ detected = $false; skipped = $true; reason = 'log-missing'; log_path = [string]$logPath } | ConvertTo-Json -Compress)
    }
    exit 3
}

$state = $null
if (-not $Reset -and (Test-Path -LiteralPath $StateFile)) {
    try {
        $state = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json
        if ([string]$state.path -ne $logPath) { $state = $null }
    } catch {
        $state = $null
    }
}

$fileLength = (Get-Item -LiteralPath $logPath).Length
$offset = [long]0
$seen = @()
if ($null -ne $state) {
    try { $offset = [long]$state.offset } catch { $offset = 0 }
    foreach ($item in @($state.seen)) {
        $text = [string]$item
        if ($text) { $seen += $text }
    }
} else {
    $approx = [Math]::Max([long]0, [long]($fileLength - $LookbackBytes))
    $offset = Get-AlignedOffset -path $logPath -approxOffset $approx
}

$tail = Read-FileTail -path $logPath -offset $offset -maxBytes $MaxReadBytes
$text = [string]$tail.Text
$newOffset = [long]$tail.Offset
if ($text.Length -gt 0) {
    $lastNewline = $text.LastIndexOf("`n")
    if ($lastNewline -ge 0) {
        $complete = $text.Substring(0, $lastNewline + 1)
        $consumedBytes = [System.Text.Encoding]::UTF8.GetByteCount($complete)
        $newOffset = [long]$tail.Offset + $consumedBytes
    } else {
        $complete = ''
    }
} else {
    $complete = ''
}

# Quota vocabulary only. The line must be an ERROR record: this deliberately
# ignores INFO lines that merely echo a command containing the word "quota".
$quotaPattern = '(?i)(free usage (limit|exceeded)|freeusagelimiterror|usage limit|quota exceeded|insufficient quota|subscribe to opencode go|too many requests|rate.?limit|\b429\b)'
$nowUtc = [DateTime]::UtcNow
$cutoff = $nowUtc.AddMinutes(-1 * [Math]::Abs($LookbackMinutes))

# session.id -> job id map (fleet-job stores the harness task session as task_id).
# Fallback: agent -> job, used only when exactly one open job has that worker.
# The real incident meta had no task_id, so session mapping alone missed the job.
$sessionToTask = @{}
$agentToTasks = @{}
foreach ($metaFile in @(Get-ChildItem -LiteralPath $Dir -Filter '*.meta.json' -File -ErrorAction SilentlyContinue)) {
    try {
        $meta = Get-Content -LiteralPath $metaFile.FullName -Raw | ConvertFrom-Json
        $jobId = $metaFile.Name -replace '\.meta\.json$', ''
        $sessionId = [string]$meta.task_id
        if ($sessionId) {
            $sessionToTask[$sessionId] = $jobId
        }
        $metaStatus = [string]$meta.status
        if ($metaStatus -notmatch '^(?i:done|cancelled|canceled)$') {
            $workerName = [string]$meta.worker
            if ($workerName) {
                if (-not $agentToTasks.ContainsKey($workerName)) {
                    $agentToTasks[$workerName] = New-Object System.Collections.Generic.List[string]
                }
                if (-not $agentToTasks[$workerName].Contains($jobId)) {
                    $agentToTasks[$workerName].Add($jobId)
                }
            }
        }
    } catch { }
}

$newHits = @()
if ($complete) {
    foreach ($line in ($complete -split "`r?`n")) {
        $clean = ([string]$line).Trim()
        if (-not $clean) { continue }
        if ($clean -notmatch '(^|\s)level=ERROR(\s|$)') { continue }
        if ($clean -notmatch 'message="stream error"|error\.error=') { continue }
        if ($clean -notmatch $quotaPattern) { continue }

        $tsText = ''
        if ($clean -match '^timestamp=([^\s]+)') { $tsText = [string]$Matches[1] }
        if (-not $tsText) { continue }
        $ts = [DateTime]::MinValue
        try {
            $ts = [DateTime]::Parse($tsText, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        } catch {
            continue
        }
        if ($ts -lt $cutoff) { continue }

        $model = ''
        if ($clean -match 'modelID=([^\s]+)') { $model = [string]$Matches[1] }
        $sessionId = ''
        if ($clean -match 'session\.id=([^\s]+)') { $sessionId = [string]$Matches[1] }
        $agent = ''
        if ($clean -match '(?:^|\s)agent=([^\s]+)') { $agent = [string]$Matches[1] }
        $task = ''
        $mappedBy = 'none'
        if ($sessionId -and $sessionToTask.ContainsKey($sessionId)) {
            $task = [string]$sessionToTask[$sessionId]
            $mappedBy = 'session'
        } elseif ($agent -and $agentToTasks.ContainsKey($agent) -and $agentToTasks[$agent].Count -eq 1) {
            $task = [string]$agentToTasks[$agent][0]
            $mappedBy = 'agent'
        }

        $hitKey = Get-Key ($tsText + '|' + $model + '|' + $sessionId + '|' + $clean)
        if ($seen -contains $hitKey) { continue }
        $seen += $hitKey
        $newHits += [pscustomobject]@{
            ts = $ts.ToString('o', $invariant)
            model = $model
            session_id = $sessionId
            agent = $agent
            task = $task
            mapped_by = $mappedBy
            line = $clean.Substring(0, [Math]::Min(300, $clean.Length))
            key = $hitKey
        }
    }
}

if ($seen.Count -gt 200) {
    $seen = @($seen[($seen.Count - 200)..($seen.Count - 1)])
}

$newState = [ordered]@{
    path = $logPath
    offset = $newOffset
    size = $fileLength
    aligned = $true
    scanned_at = (Get-UtcNowText)
    seen = @($seen)
}
try {
    Write-AtomicText -path $StateFile -text ($newState | ConvertTo-Json -Compress -Depth 6)
} catch {
    if (-not $Quiet) { Write-Output ('QUOTA_WATCH_STATE_FAILED error=' + $_.Exception.Message) }
}

$quotaState = $null
if ($newHits.Count -gt 0) {
    $models = @()
    foreach ($hit in $newHits) {
        if ($hit.model -and $models -notcontains $hit.model) { $models += $hit.model }
    }
    $detail = [string]$newHits[0].line
    # Native powershell.exe argument passing mangles embedded double quotes:
    # the detail is split and fleet-quota.ps1 fails with "positional parameter
    # not found", so the quota file was never written from a real log line.
    $detail = ($detail -replace '"', "'") -replace '\s+', ' '
    if ($models.Count -gt 0) { $detail = 'models=' + ($models -join ',') + ' ' + $detail }
    $quotaArgs = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $quotaScript,
        '-Dir', $Dir, '-Set', '-Source', 'opencode-log', '-Detail', $detail,
        '-TtlMinutes', [string]$TtlMinutes, '-HoldFallback', '-Quiet'
    )
    if ($models.Count -gt 0) {
        $quotaArgs += @('-Models', ($models -join ','))
    }
    $out = & powershell @quotaArgs 2>&1
    $textOut = (($out | ForEach-Object { [string]$_ }) -join "`n").Trim()
    if ($LASTEXITCODE -ne 0) {
        if (-not $Quiet) { Write-Output ('QUOTA_SET_FAILED ' + $textOut) }
    }
    if (Test-Path -LiteralPath (Join-Path $Dir 'provider-quota.json')) {
        try { $quotaState = Get-Content -LiteralPath (Join-Path $Dir 'provider-quota.json') -Raw | ConvertFrom-Json } catch { }
    }
}

if ($Json) {
    $payload = [ordered]@{
        detected = ($newHits.Count -gt 0)
        log_path = $logPath
        new_hits = @($newHits)
        quota = $quotaState
        state_file = $StateFile
        offset = $newOffset
    }
    Write-Output ($payload | ConvertTo-Json -Compress -Depth 8)
} elseif (-not $Quiet) {
    if ($newHits.Count -eq 0) {
        Write-Output ('QUOTA_NONE log=' + $logPath + ' offset=' + $newOffset)
    } else {
        foreach ($hit in $newHits) {
            $line = 'QUOTA_HIT ts=' + $hit.ts + ' model=' + $hit.model + ' session=' + $hit.session_id
            if ($hit.task) { $line += ' task=' + $hit.task }
            Write-Output $line
            Write-Output ('  ' + $hit.line)
        }
    }
}

if ($newHits.Count -gt 0) { exit 0 }
exit 1
