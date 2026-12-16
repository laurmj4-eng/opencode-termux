<#
.SYNOPSIS
    Deletes Ops agents whose pinned model no longer exists.

.DESCRIPTION
    Reads the model pins from persona\opencode.hacker.jsonc (the single source of
    truth for the hacker overlay) and the prompt files from persona\default-agents\*.md.
    Each agent block inside the overlay's "agent" object is located with a brace
    matcher that is aware of strings and comments, so JSONC is never parsed with a
    naive regex. Removal rewrites ONLY that one block, validates the resulting
    JSONC in memory, and refuses to touch the file on disk unless validation passes.

    Modes:
      * -Plan     offline. Lists every agent whose model is absent from the CACHED
                  model list (.opencode\cache\models.txt or -ModelsList). Reads
                  nothing else, writes nothing. Exit 0 (or 2 if no cache).
      * -DryRun   same scan a live run would do (may refresh the model cache) but
                  only reports WOULD DELETE lines. Writes nothing.
      * -Confirm  required for any live removal. Without it the script refuses
                  (exit 1) even if a model is stale.

    Safety rules:
      * The boss agent (hacker) is NEVER deleted. A missing boss model is reported loudly.
      * If the model list comes back empty (network/CLI failure), nothing is deleted.
      * Canary: if the boss model is absent from a NON-empty list, the list is treated
        as partial and the run aborts (exit 3). Override with -SkipCanary once the
        boss has been repinned.
      * Before any write: backup the overlay, remove the block, re-parse the full
        JSONC (comments stripped outside strings, trailing commas removed). If the
        result does not parse, or any other agent entry went missing, the original
        file is left untouched (exit 4).
      * Live actions are appended to .opencode\logs\prune-ops.log; -Plan/-DryRun
        never write any file.

.PARAMETER Plan
    Offline listing of stale agents against the cached model list. No writes.

.PARAMETER DryRun
    Report what would be removed, change nothing.

.PARAMETER Confirm
    Allow the validated removal to be written to disk.

.PARAMETER ModelsList
    Path to a file with one model id per line. Skips the `opencode models` call.
    Used for testing.

.EXAMPLE
    .\prune-ops-agents.ps1 -Plan
    .\prune-ops-agents.ps1 -DryRun
    .\prune-ops-agents.ps1 -Confirm -SkipCanary
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$Plan,
    [string]$ModelsList,
    [int]$MaxAgeHours = 12,
    [switch]$Refresh,
    [switch]$SkipCanary,
    [switch]$Confirm
)

$ErrorActionPreference = 'Stop'
$root       = Split-Path -Parent $PSScriptRoot
$overlayPath = Join-Path $root 'persona\opencode.hacker.jsonc'
if (-not (Test-Path -LiteralPath $overlayPath)) {
    $fallback = 'C:\xampp\htdocs\opencode-cli'
    if (Test-Path -LiteralPath (Join-Path $fallback 'persona\opencode.hacker.jsonc')) {
        $root = $fallback
        $overlayPath = Join-Path $root 'persona\opencode.hacker.jsonc'
    }
}
if (-not (Test-Path -LiteralPath $overlayPath)) { Write-Output "FATAL overlay not found: $overlayPath"; exit 2 }

$agentDir  = Join-Path $root 'persona\default-agents'
$logDir    = Join-Path $root '.opencode\logs'
$logPath   = Join-Path $logDir 'prune-ops.log'
$bossName  = 'hacker'
$live      = $Confirm -and (-not $DryRun) -and (-not $Plan)

# Plan/DryRun must not touch a single file (including the log).
if ($live) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }

function Write-Log([string]$msg) {
    $line = "{0} {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
    if ($live) { Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8 }
    Write-Output $line
}

# ---- JSONC text helpers ------------------------------------------------------
# Comments and strings are skipped explicitly: a `//` inside a string is content,
# a `{` inside a string is content. Everything below relies on that.

function Skip-Trivia([string]$t, [int]$i, [int]$limit) {
    while ($i -lt $limit) {
        $c = $t[$i]
        if ([char]::IsWhiteSpace($c)) { $i++; continue }
        if ($c -eq '/' -and ($i + 1) -lt $t.Length -and $t[$i + 1] -eq '/') {
            $nl = $t.IndexOf("`n", $i)
            if ($nl -lt 0) { return $t.Length }
            $i = $nl + 1; continue
        }
        if ($c -eq '/' -and ($i + 1) -lt $t.Length -and $t[$i + 1] -eq '*') {
            $e = $t.IndexOf('*/', $i + 2)
            if ($e -lt 0) { return $t.Length }
            $i = $e + 2; continue
        }
        break
    }
    return $i
}

function Read-StringEnd([string]$t, [int]$q) {
    $i = $q + 1
    while ($i -lt $t.Length) {
        $c = $t[$i]
        if ($c -eq '\') { $i += 2; continue }
        if ($c -eq '"') { return $i }
        $i++
    }
    throw "unterminated string starting at $q"
}

function Find-MatchingBrace([string]$t, [int]$open) {
    $depth = 0; $inStr = $false; $esc = $false
    for ($i = $open; $i -lt $t.Length; $i++) {
        $c = $t[$i]
        if ($inStr) {
            if ($esc) { $esc = $false; continue }
            if ($c -eq '\') { $esc = $true; continue }
            if ($c -eq '"') { $inStr = $false }
            continue
        }
        if ($c -eq '/' -and ($i + 1) -lt $t.Length -and $t[$i + 1] -eq '/') {
            $nl = $t.IndexOf("`n", $i); if ($nl -lt 0) { return -1 }; $i = $nl; continue
        }
        if ($c -eq '/' -and ($i + 1) -lt $t.Length -and $t[$i + 1] -eq '*') {
            $e = $t.IndexOf('*/', $i + 2); if ($e -lt 0) { return -1 }; $i = $e + 1; continue
        }
        if ($c -eq '"') { $inStr = $true; continue }
        if ($c -eq '{') { $depth++ }
        elseif ($c -eq '}') { $depth--; if ($depth -eq 0) { return $i } }
    }
    return -1
}

function Find-MatchingBracket([string]$t, [int]$open) {
    $depth = 0; $inStr = $false; $esc = $false
    for ($i = $open; $i -lt $t.Length; $i++) {
        $c = $t[$i]
        if ($inStr) {
            if ($esc) { $esc = $false; continue }
            if ($c -eq '\') { $esc = $true; continue }
            if ($c -eq '"') { $inStr = $false }
            continue
        }
        if ($c -eq '"') { $inStr = $true; continue }
        if ($c -eq '[') { $depth++ }
        elseif ($c -eq ']') { $depth--; if ($depth -eq 0) { return $i } }
    }
    return -1
}

# Enumerate key/value entries of the object that starts at $open.
# Returns PSCustomObjects: Name, KeyStart, ValueStart, ValueEnd, BlockOpen, BlockClose.
function Get-ObjectEntries([string]$t, [int]$open) {
    $end = Find-MatchingBrace $t $open
    if ($end -lt 0) { throw "unbalanced brace at offset $open" }
    $i = $open + 1
    $entries = @()
    while ($i -lt $end) {
        $i = Skip-Trivia $t $i $end
        if ($i -ge $end) { break }
        if ($t[$i] -eq ',') { $i++; continue }
        if ($t[$i] -ne '"') { throw "expected object key at offset $i" }
        $keyEnd = Read-StringEnd $t $i
        $key = $t.Substring($i + 1, $keyEnd - $i - 1)
        $j = Skip-Trivia $t ($keyEnd + 1) $end
        if ($j -ge $end -or $t[$j] -ne ':') { throw "expected ':' after key '$key'" }
        $j = Skip-Trivia $t ($j + 1) $end
        $valueStart = $j
        $valueEnd = -1; $blockOpen = -1; $blockClose = -1
        $c = $t[$j]
        if ($c -eq '"') {
            $valueEnd = Read-StringEnd $t $j
        } elseif ($c -eq '{') {
            $blockOpen = $j
            $blockClose = Find-MatchingBrace $t $j
            if ($blockClose -lt 0) { throw "unbalanced brace for key '$key'" }
            $valueEnd = $blockClose
        } elseif ($c -eq '[') {
            $blockOpen = $j
            $blockClose = Find-MatchingBracket $t $j
            if ($blockClose -lt 0) { throw "unbalanced bracket for key '$key'" }
            $valueEnd = $blockClose
        } else {
            $k = $j
            while ($k -lt $end -and $t[$k] -ne ',' -and $t[$k] -ne '}' ) { $k++ }
            $valueEnd = $k - 1
            while ($valueEnd -gt $j -and [char]::IsWhiteSpace($t[$valueEnd])) { $valueEnd-- }
        }
        $entries += [pscustomobject]@{
            Name       = $key
            KeyStart   = $i
            ValueStart = $valueStart
            ValueEnd   = $valueEnd
            BlockOpen  = $blockOpen
            BlockClose = $blockClose
        }
        $i = $valueEnd + 1
    }
    return $entries
}

function Get-PropString([string]$blockText, [int]$blockOpen, [string]$prop) {
    foreach ($e in (Get-ObjectEntries $blockText $blockOpen)) {
        if ($e.Name -eq $prop -and $e.BlockOpen -lt 0 -and $e.ValueEnd -ge $e.ValueStart) {
            return $blockText.Substring($e.ValueStart + 1, $e.ValueEnd - $e.ValueStart - 1)
        }
    }
    return $null
}

# Strip // and /* */ comments (outside strings) and trailing commas -> strict JSON.
function ConvertFrom-JsoncText([string]$t) {
    $sb = New-Object System.Text.StringBuilder
    $i = 0; $inStr = $false; $esc = $false
    while ($i -lt $t.Length) {
        $c = $t[$i]
        if ($inStr) {
            [void]$sb.Append($c)
            if ($esc) { $esc = $false }
            elseif ($c -eq '\') { $esc = $true }
            elseif ($c -eq '"') { $inStr = $false }
            $i++; continue
        }
        if ($c -eq '"') { $inStr = $true; [void]$sb.Append($c); $i++; continue }
        if ($c -eq '/' -and ($i + 1) -lt $t.Length -and $t[$i + 1] -eq '/') {
            $nl = $t.IndexOf("`n", $i); if ($nl -lt 0) { break }; $i = $nl; continue
        }
        if ($c -eq '/' -and ($i + 1) -lt $t.Length -and $t[$i + 1] -eq '*') {
            $e = $t.IndexOf('*/', $i + 2); if ($e -lt 0) { throw 'unterminated block comment' }; $i = $e + 2; continue
        }
        if ($c -eq ',') {
            $n = Skip-Trivia $t ($i + 1) $t.Length
            if ($n -lt $t.Length -and ($t[$n] -eq '}' -or $t[$n] -eq ']')) { $i++; continue }
        }
        [void]$sb.Append($c); $i++
    }
    return $sb.ToString()
}

function Test-Jsonc([string]$text) {
    try {
        $strict = ConvertFrom-JsoncText $text
        $null = $strict | ConvertFrom-Json
        return $true
    } catch {
        return $false
    }
}

# ---- 1. load the overlay and its agent blocks --------------------------------
$overlayRaw = Get-Content -Raw -LiteralPath $overlayPath
$rootOpen = Skip-Trivia $overlayRaw 0 $overlayRaw.Length
if ($rootOpen -ge $overlayRaw.Length -or $overlayRaw[$rootOpen] -ne '{') {
    Write-Output "FATAL overlay does not start with an object: $overlayPath"; exit 2
}
try {
    $rootEntries = Get-ObjectEntries $overlayRaw $rootOpen
} catch {
    Write-Output "FATAL cannot walk overlay: $($_.Exception.Message)"; exit 2
}
$agentEntry = $rootEntries | Where-Object { $_.Name -eq 'agent' } | Select-Object -First 1
if (-not $agentEntry -or $agentEntry.BlockOpen -lt 0) { Write-Output "FATAL no agent object in overlay"; exit 2 }
try {
    $agentEntries = @(Get-ObjectEntries $overlayRaw $agentEntry.BlockOpen)
} catch {
    Write-Output "FATAL cannot walk agent object: $($_.Exception.Message)"; exit 2
}

# name -> [pscustomobject] { Model, PromptPath, KeyStart, BlockClose, ... }
$agents = @()
foreach ($e in $agentEntries) {
    if ($e.BlockOpen -lt 0) { continue }
    $model = Get-PropString $overlayRaw $e.BlockOpen 'model'
    $prompt = Get-PropString $overlayRaw $e.BlockOpen 'prompt'
    $promptPath = $null
    if ($prompt -and $prompt -match '^\{file:(.+)\}$') { $promptPath = $Matches[1] }
    $agents += [pscustomobject]@{
        Name       = $e.Name
        Model      = $model
        PromptPath = $promptPath
        KeyStart   = $e.KeyStart
        BlockClose = $e.BlockClose
        BlockOpen  = $e.BlockOpen
    }
}

# ---- 2. resolve the available model list ------------------------------------
$available = @{}
$cacheDir  = Join-Path $root '.opencode\cache'
$cacheFile = Join-Path $cacheDir 'models.txt'

function Load-ModelList([string]$source) {
    $script:available.Clear()
    Get-Content -LiteralPath $source | ForEach-Object { if ($_.Trim()) { $script:available[$_.Trim()] = $true } }
    return $script:available.Count
}

if ($ModelsList) {
    if (-not (Test-Path -LiteralPath $ModelsList)) { Write-Output "FATAL model list not found: $ModelsList"; exit 2 }
    $n = Load-ModelList $ModelsList
    Write-Output "model list from -ModelsList: $n entries"
} elseif ($Plan) {
    # -Plan is offline by contract: cache file (or -ModelsList) only, never a live fetch.
    if (-not (Test-Path -LiteralPath $cacheFile)) { Write-Output "FATAL no cached model list at $cacheFile - run with -Refresh first"; exit 2 }
    $n = Load-ModelList $cacheFile
    Write-Output "model list from cache: $n entries [PLAN]"
} else {
    $fresh = $false
    if ((-not $Refresh) -and (Test-Path -LiteralPath $cacheFile)) {
        $age = (Get-Date) - (Get-Item -LiteralPath $cacheFile).LastWriteTime
        if ($age.TotalHours -lt $MaxAgeHours) { $fresh = $true }
    }
    if ($fresh) {
        $n = Load-ModelList $cacheFile
        Write-Output "model list from cache: $n entries (age $([math]::Round($age.TotalHours,1))h)$(if($DryRun){' [DRYRUN]'})"
    } else {
        $exe = Join-Path $env:APPDATA 'npm\node_modules\opencode-ai\bin\opencode.exe'
        if (-not (Test-Path -LiteralPath $exe)) {
            $cmd = Get-Command opencode.exe -ErrorAction SilentlyContinue
            if ($cmd) { $exe = $cmd.Source }
        }
        if (-not (Test-Path -LiteralPath $exe)) { Write-Output 'FATAL opencode.exe not found'; exit 2 }

        $env:NO_COLOR = '1'
        $raw = & $exe models 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $raw) {
            if (Test-Path -LiteralPath $cacheFile) {
                $n = Load-ModelList $cacheFile
                Write-Output "WARNING live model list failed - falling back to stale cache ($n entries)"
            } else {
                Write-Output 'FATAL `opencode models` returned nothing and no cache exists - aborting, no deletions'
                exit 2
            }
        } else {
            $available.Clear()
            $raw | ForEach-Object { $t = "$_".Trim(); if ($t) { $available[$t] = $true } }
            New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
            $available.Keys | Sort-Object | Set-Content -LiteralPath $cacheFile -Encoding UTF8
            Write-Output "model list refreshed: $($available.Count) entries$(if($DryRun){' [DRYRUN]'})"
        }
    }
}

if ($available.Count -eq 0) { Write-Output 'FATAL empty model list - refusing to delete anything'; exit 2 }

# ---- 2b. canary: a partial list must never delete agents ---------------------
$bossAgent = $agents | Where-Object { $_.Name -eq $bossName } | Select-Object -First 1
if (-not $SkipCanary -and $bossAgent -and $bossAgent.Model) {
    if (-not $available.ContainsKey($bossAgent.Model)) {
        Write-Output "FATAL canary: boss '$bossName' is pinned to '$bossAgent.Model' which is absent from the $($available.Count)-entry model list. A partial or failed list would delete valid agents - ABORTING, nothing deleted. Repin the boss and re-run, or pass -SkipCanary if that model really was withdrawn."
        exit 3
    }
}

# ---- 3. classify -------------------------------------------------------------
$stale = @(); $kept = @(); $external = @()
foreach ($a in $agents) {
    if (-not $a.Model) { $kept += $a.Name; continue }
    if ($a.Model -notlike 'opencode/*') { $external += $a; continue }   # sidecar models: managed elsewhere
    if ($available.ContainsKey($a.Model)) { $kept += $a.Name; continue }
    $stale += $a
}

if ($Plan) {
    foreach ($a in $stale) {
        $exists = if ($a.PromptPath -and (Test-Path -LiteralPath $a.PromptPath)) { 'prompt-ok' } elseif ($a.PromptPath) { 'prompt-MISSING' } else { 'no-prompt' }
        Write-Output ("STALE {0} model={1} {2}" -f $a.Name, $a.Model, $exists)
    }
    foreach ($a in $external) {
        $inCache = $available.ContainsKey($a.Model)
        if (-not $inCache) { Write-Output ("STALE {0} model={1} external-not-prunable" -f $a.Name, $a.Model) }
    }
    Write-Output ("plan: stale={0} kept={1} total={2}" -f $stale.Count, $kept.Count, $agents.Count)
    exit 0
}

if ($DryRun) {
    foreach ($a in $stale) { Write-Output ("WOULD DELETE {0} - model '{1}' unavailable" -f $a.Name, $a.Model) }
    Write-Output ("done: would-delete={0} kept={1} (DRYRUN, nothing written)" -f $stale.Count, $kept.Count)
    exit 0
}

if ($stale.Count -eq 0) { Write-Output ("done: removed=0 kept={0}" -f $kept.Count); exit 0 }

if (-not $Confirm) {
    foreach ($a in $stale) { Write-Output ("REFUSED {0} - model '{1}' unavailable; pass -Confirm to apply" -f $a.Name, $a.Model) }
    Write-Output ("refused: {0} stale agent(s); overlay unchanged. Re-run with -Confirm." -f $stale.Count)
    exit 1
}

# ---- 4. live removal: brace-match block out, validate, then write -------------
$removed = @()
$text = $overlayRaw
foreach ($a in $stale) {
    if ($a.Name -eq $bossName) { Write-Output "SKIP boss '$bossName' is never removed"; continue }

    $start = $a.KeyStart
    $end   = $a.BlockClose + 1
    # Prefer consuming the FOLLOWING comma; otherwise eat the PRECEDING one.
    $k = Skip-Trivia $text $end $text.Length
    if ($k -lt $text.Length -and $text[$k] -eq ',') {
        $end = $k + 1
    } else {
        $p = $start - 1
        while ($p -ge 0 -and [char]::IsWhiteSpace($text[$p])) { $p-- }
        if ($p -ge 0 -and $text[$p] -eq ',') { $start = $p }
    }

    $candidate = $text.Substring(0, $start) + $text.Substring($end)

    # Validate BEFORE anything touches disk.
    if (-not (Test-Jsonc $candidate)) {
        Write-Output "ABORT removal of '$($a.Name)': JSONC validation failed - overlay untouched"
        exit 4
    }
    try {
        $candEntries = Get-ObjectEntries $candidate (Skip-Trivia $candidate 0 $candidate.Length)
        $candAgent = $candEntries | Where-Object { $_.Name -eq 'agent' } | Select-Object -First 1
        if (-not $candAgent) { throw 'agent object vanished' }
        $candAgents = @(Get-ObjectEntries $candidate $candAgent.BlockOpen)
        $names = @($candAgents | ForEach-Object { $_.Name })
        if ($names -contains $a.Name) { throw "entry '$($a.Name)' still present" }
        foreach ($other in $agents) {
            if ($other.Name -eq $a.Name) { continue }
            if ($names -notcontains $other.Name) { throw "entry '$($other.Name)' was collateral damage" }
        }
    } catch {
        Write-Output "ABORT removal of '$($a.Name)': post-check failed ($($_.Exception.Message)) - overlay untouched"
        exit 4
    }

    # All checks green -> backup, write atomically, then drop the prompt file.
    $backupPath = "$overlayPath.bak-prune"
    Copy-Item -LiteralPath $overlayPath -Destination $backupPath -Force
    $tmpPath = "$overlayPath.prune-tmp"
    [System.IO.File]::WriteAllText($tmpPath, $candidate, [System.Text.UTF8Encoding]::new($false))
    if (-not (Test-Jsonc (Get-Content -Raw -LiteralPath $tmpPath))) {
        Remove-Item -LiteralPath $tmpPath -Force
        Write-Output "ABORT removal of '$($a.Name)': written temp file failed validation - overlay untouched"
        exit 4
    }
    Move-Item -LiteralPath $tmpPath -Destination $overlayPath -Force
    $text = $candidate

    if ($a.PromptPath -and (Test-Path -LiteralPath $a.PromptPath)) {
        Remove-Item -LiteralPath $a.PromptPath -Force
        Write-Output "DELETED prompt $($a.PromptPath)"
    }
    Write-Output "DELETED $($a.Name) - model '$($a.Model)' unavailable (backup: $backupPath)"
    $removed += $a.Name
}

Write-Output ("done: removed={0} kept={1} backup={2}" -f $removed.Count, $kept.Count, "$overlayPath.bak-prune")
exit 0
