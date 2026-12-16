# agy-quota-refresh.ps1 - pull LIVE quota for every pool account and write it
# back into antigravity-accounts.json (the same fields the dashboard renders).
#
# Why this exists: agy reads its credential once per process and never writes
# quota. The pool's cachedQuota was frozen at 2026-10-17, so the dashboard was
# displaying a 3-day-old snapshot. This calls the Google Cloud Code endpoint
# directly with each account's stored refreshToken.
#
# Endpoint: POST https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary
#           body {"project":"<projectId>"}  (an empty body is license-gated -> 403)
#
# Usage:
#   agy-quota-refresh.ps1                    # every eligible account
#   agy-quota-refresh.ps1 -Index 2,5
#   agy-quota-refresh.ps1 -Serving           # only the account agy is using
#   agy-quota-refresh.ps1 -DryRun            # fetch + print, write nothing
#
# The OAuth client secret comes from $env:GOCSPX_CLIENT_SECRET, or from the
# first line of ~/.config/opencode/agy-quota.secret (a bare value or
# GOCSPX_CLIENT_SECRET=value). A missing secret is a soft skip: this script is
# called from the dashboard timer and from agy-autoswitch, so it must never
# throw or hang up the caller.
param(
    [int[]]$Index,
    [switch]$All,
    [switch]$Serving,
    [int]$Port = 4100,
    [int]$Concurrency = 6,
    [int]$TimeoutSec = 25,
    [switch]$DryRun,
    [switch]$Quiet,
    [string]$Pool = 'C:\Users\emili\.config\opencode\antigravity-accounts.json'
)

# ForEach-Object -Parallel is PS7-only. The dashboard runs on Windows
# PowerShell 5.1, so re-exec under pwsh instead of silently doing nothing.
if ($PSVersionTable.PSVersion.Major -lt 7) {
    $pwshExe = (Get-Command pwsh.exe -ErrorAction SilentlyContinue).Source
    if (-not $pwshExe) { Write-Host '[::QUOTA] requires PowerShell 7+ (pwsh) - skipping' -ForegroundColor DarkYellow; exit 1 }
    $fwd = @{}
    foreach ($k in $PSBoundParameters.Keys) { $fwd[$k] = $PSBoundParameters[$k] }
    & $pwshExe -NoProfile -File $PSCommandPath @fwd
    exit $LASTEXITCODE
}

$ClientId     = '1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com'
$SecretFile   = Join-Path $HOME '.config\opencode\agy-quota.secret'
$ClientSecret = $env:GOCSPX_CLIENT_SECRET
if (-not $ClientSecret -and (Test-Path -LiteralPath $SecretFile)) {
    $first = Get-Content -LiteralPath $SecretFile -TotalCount 1
    if ($first -match '^\s*(?:GOCSPX_CLIENT_SECRET\s*=\s*)?(\S+)\s*$') { $ClientSecret = $Matches[1] }
}
if (-not $ClientSecret) {
    # Not a fatal error: callers rotate on cached quota instead.
    if (-not $Quiet) {
        Write-Host ("[::QUOTA] skipped: no client secret (set GOCSPX_CLIENT_SECRET or write it to {0})" -f $SecretFile) -ForegroundColor DarkYellow
    }
    exit 0
}
$TokenUrl     = 'https://oauth2.googleapis.com/token'
$QuotaUrl     = 'https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary'

if (-not (Test-Path -LiteralPath $Pool)) { Write-Host "[::QUOTA] pool not found: $Pool" -ForegroundColor DarkYellow; exit 1 }

# One refresh at a time: the dashboard can fire this from a timer while a
# manual run is still in flight. Process exit releases the mutex, so a crash
# can never leave the pool permanently locked.
$mutex = New-Object System.Threading.Mutex($false, 'Local\agy-quota-refresh')
if (-not $mutex.WaitOne(0)) {
    Write-Host '[::QUOTA] another refresh is already running - skipping' -ForegroundColor DarkYellow
    exit 0
}

$store = Get-Content -LiteralPath $Pool -Raw | ConvertFrom-Json
$count = @($store.accounts).Count

# ---- which accounts ------------------------------------------------------
$targets = @()
if ($Serving) {
    try {
        $cur = (Invoke-WebRequest -Uri "http://127.0.0.1:$Port/api/agy-current" -UseBasicParsing -TimeoutSec 5).Content | ConvertFrom-Json
        if ($cur.ok -and $cur.serving) { $targets = @([int]$cur.serving.index) }
    } catch { }
    if (-not $targets) { Write-Host '[::QUOTA] dashboard unavailable and -Serving given - nothing to do' -ForegroundColor DarkYellow; exit 1 }
} elseif ($Index) {
    $targets = @($Index)
} else {
    $targets = 0..($count - 1)
}

$eligible = @()
foreach ($i in $targets) {
    if ($i -lt 0 -or $i -ge $count) { continue }
    $a = $store.accounts[$i]
    if (-not $a.enabled) { continue }
    if (-not $a.email) { continue }
    if (-not $a.refreshToken) { continue }
    $eligible += [PSCustomObject]@{ index = [int]$i; email = [string]$a.email; rt = [string]$a.refreshToken; project = [string]$a.projectId }
}

if (-not $eligible) { Write-Host '[::QUOTA] no eligible accounts' -ForegroundColor DarkYellow; exit 0 }

# ---- fetch (parallel) ----------------------------------------------------
$results = $eligible | ForEach-Object -Parallel {
    $acc = $_
    $ClientId     = $using:ClientId
    $ClientSecret = $using:ClientSecret
    $TokenUrl     = $using:TokenUrl
    $QuotaUrl     = $using:QuotaUrl
    $TimeoutSec   = $using:TimeoutSec

    $out = [PSCustomObject]@{ index = $acc.index; ok = $false; gem = $null; ngem = $null; gemReset = $null; ngemReset = $null; err = '' }

    try {
        $tok = $null
        foreach ($attempt in 1..2) {
            try {
                $tok = (Invoke-RestMethod -Method Post -Uri $TokenUrl -ContentType 'application/x-www-form-urlencoded' -Body @{
                    client_id     = $ClientId
                    client_secret = $ClientSecret
                    refresh_token = $acc.rt
                    grant_type    = 'refresh_token'
                } -TimeoutSec $TimeoutSec -ErrorAction Stop).access_token
                break
            } catch {
                if ($attempt -eq 2) { throw }
                Start-Sleep -Milliseconds 700
            }
        }

        $body = '{"project":"' + $acc.project + '"}'
        $resp = Invoke-RestMethod -Method Post -Uri $QuotaUrl -Headers @{
            Authorization       = "Bearer $tok"
            'X-Goog-Api-Client' = 'gl-go/1.24.0 grpc/1.60.0'
            'User-Agent'        = 'antigravity/1.4.3'
        } -ContentType 'application/json' -Body $body -TimeoutSec $TimeoutSec -ErrorAction Stop

        foreach ($g in @($resp.groups)) {
            $buckets = @($g.buckets)
            if (-not $buckets) { continue }
            $id = [string]$buckets[0].bucketId
            $frac = ($buckets | Measure-Object -Property remainingFraction -Minimum).Minimum
            $win  = $buckets | Sort-Object { [double]$_.remainingFraction } | Select-Object -First 1
            if ($id -like 'gemini*') {
                $out.gem = $frac; $out.gemReset = [string]$win.resetTime
            } elseif ($id -like '3p*' -or $g.displayName -match '(?i)claude|gpt') {
                $out.ngem = $frac; $out.ngemReset = [string]$win.resetTime
            }
        }
        $out.ok = ($null -ne $out.gem -or $null -ne $out.ngem)
        if (-not $out.ok) { $out.err = 'no quota groups in response' }
    }
    catch {
        $sc = try { [int]$_.Exception.Response.StatusCode } catch { 0 }
        $msg = ''
        try { $msg = [string](($_.ErrorDetails.Message | ConvertFrom-Json).error.message) } catch { }
        if (-not $msg) { $msg = $_.Exception.Message }
        $out.err = "$sc " + $msg.Substring(0, [Math]::Min(120, $msg.Length))
    }
    $out
} -ThrottleLimit $Concurrency

# ---- apply ---------------------------------------------------------------
$now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
$applied = 0
$failed = 0

foreach ($r in $results) {
    $a = $store.accounts[$r.index]
    if (-not $r.ok) {
        $failed++
        if (-not $Quiet) { Write-Host ("[::QUOTA] idx {0,-2} FAIL {1}" -f $r.index, $r.err) -ForegroundColor DarkYellow }
        continue
    }

    $prev = $a.cachedQuota
    $gemModelCount = 2; $ngModelCount = 3
    if ($prev -and $prev.gemini -and $prev.gemini.modelCount) { $gemModelCount = [int]$prev.gemini.modelCount }
    if ($prev -and $prev.'non-gemini' -and $prev.'non-gemini'.modelCount) { $ngModelCount = [int]$prev.'non-gemini'.modelCount }

    $gem = $null
    if ($null -ne $r.gem) {
        $gem = [PSCustomObject]@{
            remainingFraction = [double]$r.gem
            resetTime         = [string]$r.gemReset
            modelCount        = $gemModelCount
            windows           = @([PSCustomObject]@{ window = 'weekly'; remainingFraction = [double]$r.gem; resetTime = [string]$r.gemReset })
        }
    }
    $ng = $null
    if ($null -ne $r.ngem) {
        $ng = [PSCustomObject]@{
            remainingFraction = [double]$r.ngem
            resetTime         = [string]$r.ngemReset
            modelCount        = $ngModelCount
            windows           = @([PSCustomObject]@{ window = 'weekly'; remainingFraction = [double]$r.ngem; resetTime = [string]$r.ngemReset })
        }
    }

    $a | Add-Member -Force -NotePropertyName cachedQuota -NotePropertyValue ([PSCustomObject]@{ gemini = $gem; 'non-gemini' = $ng })
    # Preserve the id the plugin already assigned; only fill a missing one.
    if (-not $a.cachedQuotaAccountId) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $hash = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes([string]$a.email))
        $a | Add-Member -Force -NotePropertyName cachedQuotaAccountId -NotePropertyValue (($hash | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0, 16)
    }
    $a | Add-Member -Force -NotePropertyName cachedQuotaUpdatedAt -NotePropertyValue $now

    $applied++
    if (-not $Quiet) {
        $g = if ($null -ne $r.gem) { '{0,6:P1}' -f $r.gem } else { '   n/a' }
        $n = if ($null -ne $r.ngem) { '{0,6:P1}' -f $r.ngem } else { '   n/a' }
        Write-Host ("[::QUOTA] idx {0,-2} gemini {1}  claude/gpt {2}" -f $r.index, $g, $n) -ForegroundColor Green
    }
}

if ($DryRun) {
    Write-Host ("[::QUOTA] dry-run: {0} fetched, {1} failed, nothing written" -f $applied, $failed) -ForegroundColor DarkYellow
    exit 0
}

if ($applied -gt 0) {
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    Copy-Item -LiteralPath $Pool -Destination "$Pool.bak-quota-$stamp" -Force
    $tmp = "$Pool.$PID.tmp"
    $store | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $tmp -Encoding utf8
    Move-Item -LiteralPath $tmp -Destination $Pool -Force
}

Write-Host ("[::QUOTA] live: {0} updated, {1} failed" -f $applied, $failed) -ForegroundColor Green
exit 0
