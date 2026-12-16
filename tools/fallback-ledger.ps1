param(
    [Parameter(Mandatory=$false, ValueFromPipeline=$true, ValueFromPipelineByPropertyName=$true)]
    [string]$Append,

    [Parameter()]
    [switch]$Read,

    [Parameter()]
    [Alias('StateFile','StatePath','Path','Ledger','OutFile','OutputPath','LedgerFile','State')]
    [string]$LedgerPath
)

$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)

# Resolve ledger path (param -> env -> default)
if (-not $LedgerPath) {
    foreach ($v in @('FALLBACK_LEDGER_PATH','FALLBACK_LEDGER','LEDGER_PATH','STATE_FILE','STATE_PATH')) {
        $val = [Environment]::GetEnvironmentVariable($v)
        if ($val) { $LedgerPath = $val; break }
    }
}
if (-not $LedgerPath) {
    $LedgerPath = Join-Path $repo '.opencode/state/fallback-ledger.jsonl'
}

# Ensure parent directory exists (supports temp state files)
$parent = Split-Path -Parent $LedgerPath
if ($parent -and -not (Test-Path -LiteralPath $parent)) {
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
}

# Acquire raw JSON from -Append (inline/file/-) or stdin
$raw = $null
if ([string]::IsNullOrWhiteSpace($Append) -or $Append -eq '-') {
    try { $raw = [Console]::In.ReadToEnd() } catch { $raw = $null }
    if ([string]::IsNullOrWhiteSpace($raw)) {
        # also try pipeline input
        $collected = @($input)
        if ($collected.Count -gt 0) { $raw = ($collected -join "`n") }
    }
} elseif (Test-Path -LiteralPath $Append) {
    $raw = Get-Content -LiteralPath $Append -Raw
} else {
    $raw = $Append
}

# If nothing to append and -Read requested, just read
if ([string]::IsNullOrWhiteSpace($raw)) {
    if ($Read) {
        if (Test-Path -LiteralPath $LedgerPath) {
            Get-Content -LiteralPath $LedgerPath
        }
        exit 0
    }
    Write-Error "Invalid JSON in -Append"
    exit 1
}

$rawTrim = $raw.Trim()

# Strip a single layer of surrounding quotes (common under external invocation)
if ($rawTrim.Length -ge 2 -and (($rawTrim.StartsWith("'") -and $rawTrim.EndsWith("'")) -or ($rawTrim.StartsWith('"') -and $rawTrim.EndsWith('"')))) {
    $rawTrim = $rawTrim.Substring(1, $rawTrim.Length - 2).Trim()
}

# Parse JSON (with repair for quote-stripped inline input)
$slice = $null
try {
    $slice = $rawTrim | ConvertFrom-Json
} catch {
    $slice = $null
}

if (-not $slice -and $rawTrim -match '^\s*\{') {
    $fields = @('slice','from_worker','from_model','to_worker','to_model','reason')
    $pairs = @()
    foreach ($f in $fields) {
        $rx = [regex]::new("(?s)\b$f\s*:\s*(.*?)(?=,\s*(?:" + ($fields -join '|') + ")\s*:|\s*\}\s*$)")
        $m = $rx.Match($rawTrim)
        if ($m.Success) {
            $val = $m.Groups[1].Value.Trim().Trim('"').Trim("'")
            $esc = $val -replace '\\','\\\\' -replace '"','\"'
            $pairs += "`"$f`":`"$esc`""
        }
    }
    if ($pairs.Count -gt 0) {
        $candidate = '{' + ($pairs -join ',') + '}'
        try { $slice = $candidate | ConvertFrom-Json } catch { $slice = $null }
    }
}

if (-not $slice) {
    Write-Error "Invalid JSON in -Append"
    exit 1
}

# Required fields
$required = @('slice', 'from_worker', 'from_model', 'to_worker', 'to_model', 'reason')
foreach ($f in $required) {
    if (-not $slice.PSObject.Properties[$f] -or -not $slice.PSObject.Properties[$f].Value) {
        Write-Error "Missing required field: $f"
        exit 1
    }
}

# Determine same_model flag
$same_model = ($slice.from_model -eq $slice.to_model)

# Build the record
$record = @{
    ts = (Get-Date).ToString('o')
    slice = $slice.slice
    from_worker = $slice.from_worker
    from_model = $slice.from_model
    to_worker = $slice.to_worker
    to_model = $slice.to_model
    reason = $slice.reason
    same_model = $same_model
}

# Append to ledger
$line = ($record | ConvertTo-Json -Compress)
Add-Content -LiteralPath $LedgerPath -Value $line -Encoding utf8

if ($Read) {
    if (Test-Path -LiteralPath $LedgerPath) {
        Get-Content -LiteralPath $LedgerPath
    }
    exit 0
}

exit 0