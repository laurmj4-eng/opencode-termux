#requires -Version 5.1
<#
.SYNOPSIS
  Call Jev 1.13 (System One decision model) through OpenCode Zen.

.DESCRIPTION
  Sends a `state` plus typed questions to the Jev endpoint and prints one
  answer per question id. Jev does not generate text:
    noul   -> probability the answer is yes (0-1)
    choice -> label + full probability map + confidence
    score  -> position on your rubric + probability map + confidence

  Successful responses are cached by default (5 minutes). A 429 writes a
  short backoff marker so repeated advisory calls do not hammer the endpoint.
  Use -NoCache to skip the cache, or -Force to bypass both cache and backoff.

  Key resolution order: -Key, $env:OPENCODE_API_KEY, active account in
  $env:USERPROFILE\.config\opencode\opencode-accounts.json.

.PARAMETER State
  The text (or JSON string) Jev evaluates.

.PARAMETER Questions
  Raw JSON for the questions map. Defaults to a small triage demo.

.PARAMETER QuestionsFile
  Path to a JSON file holding the questions map. Overrides -Questions.

.PARAMETER Model
  jev-1.13-free (default, limited-time free) or jev-1.13.

.PARAMETER ViaProxy
  Send through the local OpenCode dashboard proxy (127.0.0.1:8099) instead of
  hitting Zen directly. The proxy rotates account keys on 429.

.EXAMPLE
  .\tools/jev.ps1 -State "My payments have failed for three days and I am losing sales."

.EXAMPLE
  .\tools/jev.ps1 -State "..." -Questions '{"is_urgent":{"type":"noul","instructions":"Does this require urgent attention?"}}'

.EXAMPLE
  .\tools/jev.ps1 -State "..." -QuestionsFile .\questions.json -Raw
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$State,
    [string]$Questions = "",
    [string]$QuestionsFile = "",
    [string]$Model = "jev-1.13-free",
    [string]$Key = "",
    [switch]$ViaProxy,
    [switch]$Raw,
    [string]$CacheDir = "",
    [int]$CacheSeconds = 300,
    [int]$BackoffSeconds = 60,
    [switch]$NoCache,
    [switch]$Force
)

$ErrorActionPreference = "Stop"
$invariant = [System.Globalization.CultureInfo]::InvariantCulture
$repo = Split-Path -Parent $PSScriptRoot
if (-not $CacheDir) {
    $CacheDir = Join-Path $repo "piso-evidence/jev-cache"
}
$CacheDir = [IO.Path]::GetFullPath($CacheDir)

function Get-ZenKey {
    if ($Key -and $Key.Trim()) { return $Key }
    if ($env:OPENCODE_API_KEY -and $env:OPENCODE_API_KEY.Trim()) { return $env:OPENCODE_API_KEY }
    $homeDir = if ($env:HOME) { $env:HOME } elseif ($env:USERPROFILE) { $env:USERPROFILE } else { '' }
    if (-not $homeDir) { throw "No -Key, no OPENCODE_API_KEY, and no HOME/USERPROFILE to locate the account file." }
    $f = Join-Path $homeDir ".config/opencode/opencode-accounts.json"
    if (-not (Test-Path -LiteralPath $f)) {
        throw "No -Key, no OPENCODE_API_KEY, and $f not found."
    }
    $j = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
    $acc = $null
    if ($j.PSObject.Properties.Name -contains 'activeAccountId') {
        $acc = $j.accounts | Where-Object { $_.id -eq $j.activeAccountId } | Select-Object -First 1
    }
    if (-not $acc -and $j.accounts) { $acc = $j.accounts[0] }
    if (-not $acc) { throw "No accounts in $f." }
    $apiKey = [string]$acc.apiKey
    if (-not $apiKey.Trim()) { throw "Active account has no apiKey in $f." }
    return $apiKey
}

function Get-SHA256Hex([string]$value) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($value)
    $hash = [System.Security.Cryptography.SHA256]::Create().ComputeHash($bytes)
    return (($hash | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Get-BackoffPath {
    return (Join-Path $CacheDir 'backoff.json')
}

function Read-Backoff {
    $path = Get-BackoffPath
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        return (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Write-Backoff([string]$reason) {
    try {
        if (-not (Test-Path -LiteralPath $CacheDir)) {
            New-Item -ItemType Directory -Path $CacheDir -Force | Out-Null
        }
        $now = [DateTime]::UtcNow
        $record = [ordered]@{
            at = $now.ToString('o', $invariant)
            until = $now.AddSeconds([Math]::Max(0, $BackoffSeconds)).ToString('o', $invariant)
            endpoint = $endpoint
            model = $Model
            reason = $reason
        }
        $json = $record | ConvertTo-Json -Compress
        [System.IO.File]::WriteAllText((Get-BackoffPath), $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

function Clear-Backoff {
    $current = Read-Backoff
    if ($current -and $current.endpoint -and ([string]$current.endpoint -ne $endpoint)) {
        return
    }
    Remove-Item -LiteralPath (Get-BackoffPath) -Force -ErrorAction SilentlyContinue
}

function Write-JevResponse($resp) {
    "model=$($resp.model)"
    foreach ($p in $resp.answers.PSObject.Properties) {
        $a = $p.Value
        $probs = (($a.probabilities.PSObject.Properties | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join " ")
        switch ($a.type) {
            "noul" { "{0,-14} noul   {1}   (P(yes))" -f $p.Name, $a.noul }
            "choice" { "{0,-14} {1}   confidence {2}   {3}" -f $p.Name, $a.choice, $a.confidence, $probs }
            "score" { "{0,-14} {1}   confidence {2}   {3}" -f $p.Name, $a.score, $a.confidence, $probs }
            default { "{0,-14} {1}" -f $p.Name, ($a | ConvertTo-Json -Compress) }
        }
    }
    if ($resp.usage) {
        "usage input=$($resp.usage.input_tokens) output=$($resp.usage.output_tokens)"
    }
}

if ($ViaProxy) {
    $endpoint = "http://127.0.0.1:8099/v1/systemone"
} else {
    $endpoint = "https://opencode.ai/inference/systemone/v1/systemone"
}

if ($QuestionsFile) {
    if (-not (Test-Path -LiteralPath $QuestionsFile)) { throw "Questions file not found: $QuestionsFile" }
    $qRaw = Get-Content -LiteralPath $QuestionsFile -Raw
}
elseif ($Questions) {
    $qRaw = $Questions
}
else {
    $qRaw = @'
{
  "is_urgent": { "type": "noul", "instructions": "Does this request require urgent attention?" },
  "department": {
    "type": "choice",
    "instructions": "Which team should handle this?",
    "criteria": {
      "incident": "Production outage, exploit activity, or active compromise",
      "triage": "Needs validation or scoping before it is actionable",
      "report": "Finding writeup, documentation, or non-urgent review"
    }
  },
  "severity": {
    "type": "score",
    "instructions": "How severe is the issue described?",
    "criteria": [
      "Informational; no impact",
      "Degraded or limited impact, workaround exists",
      "Direct impact, no workaround",
      "Critical; domain or data compromise"
    ]
  }
}
'@
}

try {
    $questionsObj = $qRaw | ConvertFrom-Json
}
catch {
    throw "Questions JSON does not parse: $($_.Exception.Message)"
}

$cacheKey = Get-SHA256Hex ("v1`n" + $endpoint + "`n" + $Model + "`n" + $State + "`n" + $qRaw)
$cachePath = Join-Path $CacheDir ($cacheKey + '.json')

if (-not $Force) {
    $backoff = Read-Backoff
    $applies = $backoff -and $backoff.until -and ((-not $backoff.endpoint) -or ([string]$backoff.endpoint -eq $endpoint))
    if ($applies) {
        try {
            $until = [DateTime]::Parse([string]$backoff.until, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
            if ($until -gt [DateTime]::UtcNow) {
                [Console]::Error.WriteLine("[JEV: SKIPPED] backoff until $($backoff.until) (last 429)")
                exit 1
            }
        } catch { }
    }
}

if (-not $NoCache -and -not $Force -and $CacheSeconds -gt 0 -and (Test-Path -LiteralPath $cachePath)) {
    try {
        $cached = Get-Content -LiteralPath $cachePath -Raw | ConvertFrom-Json
        $cachedTs = [DateTime]::Parse([string]$cached.ts, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        if ($cached.response -and (([DateTime]::UtcNow - $cachedTs).TotalSeconds -le $CacheSeconds)) {
            if ($Raw) {
                $cached.response | ConvertTo-Json -Depth 20
            } else {
                Write-JevResponse $cached.response
            }
            exit 0
        }
    } catch { }
}

if (-not $ViaProxy) {
    try {
        $auth = "Bearer $(Get-ZenKey)"
    } catch {
        [Console]::Error.WriteLine("Request failed: $($_.Exception.Message)")
        exit 1
    }
} else {
    $auth = "Bearer proxy"
}

$payload = @{ model = $Model; state = $State; questions = $questionsObj } | ConvertTo-Json -Depth 20 -Compress

try {
    $resp = Invoke-RestMethod -Uri $endpoint -Method Post -ContentType "application/json; charset=utf-8" `
        -Headers @{ Authorization = $auth } -Body $payload -TimeoutSec 60
}
catch {
    $r = $_.Exception.Response
    if ($r) {
        $code = [int]$r.StatusCode
        $body = $null
        try { if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $body = [string]$_.ErrorDetails.Message } } catch { }
        if (-not $body) {
            try {
                if ($r -is [System.Net.Http.HttpResponseMessage]) {
                    $body = $r.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                } elseif ($r.PSObject.Methods['GetResponseStream']) {
                    $reader = New-Object System.IO.StreamReader($r.GetResponseStream())
                    $body = $reader.ReadToEnd()
                }
            } catch { }
        }
        $msg = "HTTP $code from $endpoint"
        if ($body) { $msg += " body=$body" }
        if ($code -eq 429) {
            Write-Backoff ("HTTP 429 from " + $endpoint)
            $msg += " (Zen rate limit / pool exhausted; retry later, or add -ViaProxy for key rotation)"
        }
        [Console]::Error.WriteLine($msg)
    }
    else {
        [Console]::Error.WriteLine("Request failed: $($_.Exception.Message)")
    }
    exit 1
}

if (-not $NoCache) {
    try {
        if (-not (Test-Path -LiteralPath $CacheDir)) {
            New-Item -ItemType Directory -Path $CacheDir -Force | Out-Null
        }
        $record = [ordered]@{
            ts = [DateTime]::UtcNow.ToString('o', $invariant)
            endpoint = $endpoint
            model = $Model
            response = $resp
        }
        $json = $record | ConvertTo-Json -Depth 20 -Compress
        [System.IO.File]::WriteAllText($cachePath, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}
Clear-Backoff

if ($Raw) {
    $resp | ConvertTo-Json -Depth 20
    exit 0
}

Write-JevResponse $resp
exit 0
