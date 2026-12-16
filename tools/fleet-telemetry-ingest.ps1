[CmdletBinding()]
param(
    [string]$Dir = '',
    [switch]$Once,
    [switch]$Quiet,
    [int]$MaxBytes = 10485760,
    [int]$LockTimeoutMs = 2000
)

# P1.4 telemetry ingest. Reads new complete lines from telemetry.jsonl, validates
# the batch through fleet-events.ps1 -AppendFile into events.jsonl, and records a
# byte offset in .ingested so reruns never duplicate. Malformed lines are skipped
# with TELEMETRY_INVALID line=<n> reason=<...> and force exit 1.

$ErrorActionPreference = 'Stop'
$enc = New-Object System.Text.UTF8Encoding($false)

if (-not $Dir) {
    $Dir = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet'
}
$Dir = [IO.Path]::GetFullPath($Dir)
$telemetryPath = Join-Path $Dir 'telemetry.jsonl'
$statePath = Join-Path $Dir '.ingested'
$rotatePath = Join-Path $Dir 'telemetry.jsonl.1'
$lockPath = Join-Path $Dir '.ingested.lock'
$eventsScript = Join-Path $PSScriptRoot 'fleet-events.ps1'

$script:invalidCount = 0

function Get-State {
    if ([IO.File]::Exists($statePath)) {
        try {
            $obj = [IO.File]::ReadAllText($statePath, $enc) | ConvertFrom-Json
            $o = [long]$obj.offset
            $l = [int]$obj.lines
            if ($o -ge 0 -and $l -ge 0) { return @{ Offset = $o; Lines = $l } }
        } catch { }
    }
    return @{ Offset = [long]0; Lines = 0 }
}

function Set-State([long]$Offset, [int]$Lines) {
    $json = @{ offset = $Offset; lines = $Lines } | ConvertTo-Json -Compress
    $tmpPath = $statePath + '.tmp.' + $PID + '.' + [guid]::NewGuid().ToString('N')
    try {
        [IO.File]::WriteAllText($tmpPath, $json, $enc)
        Move-Item -LiteralPath $tmpPath -Destination $statePath -Force
    } catch {
        Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
        throw
    }
}

function Initialize-State {
    if (-not [IO.File]::Exists($statePath)) { Set-State 0 0 }
}

function Enter-IngestLock {
    $deadline = [DateTime]::UtcNow.AddMilliseconds([Math]::Max(1, $LockTimeoutMs))
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            return [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        } catch [System.IO.IOException] {
            Start-Sleep -Milliseconds 25
        }
    }
    return $null
}

function Exit-IngestLock($stream) {
    if ($null -ne $stream) { try { $stream.Dispose() } catch { } }
}

function Invoke-AppendBatch([string]$BatchPath) {
    # One child process validates and appends the whole batch. This keeps a
    # 257-line live telemetry drain under a second instead of spawning 257
    # PowerShell processes.
    $sq = "'"
    $scriptPath = $eventsScript.Replace($sq, $sq + $sq)
    $dirPath = $Dir.Replace($sq, $sq + $sq)
    $batch = $BatchPath.Replace($sq, $sq + $sq)
    $inner = "& '" + $scriptPath + "' -Dir '" + $dirPath + "' -AppendFile '" + $batch + "'"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($inner))
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand $encoded 2>&1
    return [pscustomobject]@{ Out = @($out); Code = $LASTEXITCODE }
}

function Report-Invalid([int]$LineNo, [string]$Reason) {
    $script:invalidCount++
    # Console.WriteLine bypasses the PowerShell pipeline: Invoke-Pass is called
    # in an expression (`$code = Invoke-Pass`), so Write-Output would be captured
    # into $code instead of reaching the caller's stdout.
    [Console]::Out.WriteLine("TELEMETRY_INVALID line=$LineNo reason=$Reason")
}

function Invoke-Pass {
    $lock = Enter-IngestLock
    if ($null -eq $lock) { return 0 }
    try {
        Initialize-State
        $state = Get-State
        $offset = [long]$state.Offset
        if (-not [IO.File]::Exists($telemetryPath)) { return 0 }

        $fs = [IO.File]::Open($telemetryPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $length = $fs.Length
            if ($offset -gt $length) {
                # Truncation or replacement: restart from the beginning.
                $offset = 0
                $state = @{ Offset = [long]0; Lines = 0 }
                Set-State 0 0
            }
            if ($offset -ge $length) { return 0 }
            $fs.Seek($offset, [IO.SeekOrigin]::Begin) | Out-Null
            $count = [int]($length - $offset)
            $chunk = New-Object byte[] $count
            $read = 0
            while ($read -lt $count) {
                $n = $fs.Read($chunk, $read, $count - $read)
                if ($n -le 0) { break }
                $read += $n
            }
        } finally {
            $fs.Dispose()
        }
        if ($read -le 0) { return 0 }

        $text = $enc.GetString($chunk, 0, $read)
        $lastN = $text.LastIndexOf("`n")
        if ($lastN -lt 0) { return 0 }  # wait for a complete line

        $complete = $text.Substring(0, $lastN + 1)
        $newOffset = $offset + $enc.GetByteCount($complete)
        $batch = @($complete -split "`n")
        if ($batch.Count -gt 0 -and [string]$batch[-1] -eq '') {
            $batch = @($batch[0..($batch.Count - 2)])
        }

        $appended = 0
        $validLines = New-Object 'System.Collections.Generic.List[string]'
        for ($i = 0; $i -lt $batch.Count; $i++) {
            $line = ([string]$batch[$i]).Trim()
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            $lineNo = [int]$state.Lines + $i + 1

            try {
                $obj = $line | ConvertFrom-Json
            } catch {
                Report-Invalid $lineNo 'json-parse'
                continue
            }
            if ($null -eq $obj -or ($obj -isnot [System.Management.Automation.PSCustomObject] -and $obj -isnot [System.Collections.IDictionary])) {
                Report-Invalid $lineNo 'not-an-object'
                continue
            }
            if ([string]$obj.event -ne 'telemetry.event') {
                Report-Invalid $lineNo 'event-not-telemetry'
                continue
            }
            if ([string]::IsNullOrWhiteSpace([string]$obj.event_id)) {
                Report-Invalid $lineNo 'missing-event_id'
                continue
            }
            $validLines.Add($line)
        }

        if ($validLines.Count -gt 0) {
            $batchPath = Join-Path $Dir ('.ingest-batch.' + $PID + '.' + [guid]::NewGuid().ToString('N') + '.jsonl')
            try {
                [IO.File]::WriteAllText($batchPath, (($validLines -join "`n") + "`n"), $enc)
                $result = Invoke-AppendBatch $batchPath
                foreach ($entry in $result.Out) {
                    if (-not $Quiet) { [Console]::Out.WriteLine([string]$entry) }
                }
                if ($result.Code -ne 0) {
                    $detail = (@($result.Out | ForEach-Object { $_.ToString() }) -join ' ')
                    Report-Invalid 0 ("batch-rejected:$detail")
                } else {
                    foreach ($entry in $result.Out) {
                        if ([string]$entry -match 'EVENT_BATCH_APPENDED appended=(\d+)') {
                            $appended = [int]$Matches[1]
                        }
                    }
                }
            } finally {
                if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
            }
        }

        Set-State $newOffset ([int]$state.Lines + $batch.Count)
        if ($MaxBytes -gt 0 -and $newOffset -ge $MaxBytes) {
            try {
                Move-Item -LiteralPath $telemetryPath -Destination $rotatePath -Force
                [IO.File]::WriteAllText($telemetryPath, '', $enc)
                Set-State 0 0
                if (-not $Quiet) { [Console]::Out.WriteLine("TELEMETRY_ROTATED bytes=$newOffset") }
            } catch {
                [Console]::Error.WriteLine("TELEMETRY_ROTATE_FAILED error=" + $_.Exception.Message)
            }
        }
        if (-not $Quiet) {
            [Console]::Out.WriteLine("TELEMETRY_INGEST lines=$($batch.Count) appended=$appended invalid=$script:invalidCount")
        }
        if ($script:invalidCount -gt 0) { return 1 }
        return 0
    } finally {
        Exit-IngestLock $lock
    }
}

if ($Once) {
    $code = Invoke-Pass
    exit $code
}

while ($true) {
    $null = Invoke-Pass
    Start-Sleep -Milliseconds 1500
}
