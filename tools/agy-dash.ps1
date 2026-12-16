#!/usr/bin/env pwsh
<#
.SYNOPSIS
    agy pool dashboard: account rotation + Gemini/Claude remaining quota.
.DESCRIPTION
    Serves http://127.0.0.1:4100/ reading the shared Antigravity pool file
    (~/.config/opencode/antigravity-accounts.json) - the same file the web
    pool and the opencode plugin rotate. Secrets (refreshToken, fingerprint)
    are NEVER emitted; only whitelisted metadata leaves this process.
    Endpoints: GET / | GET /api/accounts | POST /api/switch | POST /api/toggle
#>

param([int]$Port = 4100)

$ErrorActionPreference = "Stop"
$store = Join-Path $HOME ".config\opencode\antigravity-accounts.json"

function Read-Store {
    Get-Content -LiteralPath $store -Raw | ConvertFrom-Json
}

function Write-Store($data) {
    # atomic-ish: temp + move so concurrent readers never see half a file.
    # MUST be BOM-less UTF-8: the opencode antigravity plugin parses this file
    # with a strict JSON.parse, and a leading U+FEFF throws
    # AccountStorageUnreadableError, which 500s the provider list and aborts
    # the TUI on startup. `Set-Content -Encoding UTF8` writes a BOM under
    # Windows PowerShell 5.1, so write the bytes explicitly instead.
    $tmp = "$store.tmp-$PID"
    $json = $data | ConvertTo-Json -Depth 32
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $store -Force
}

$agyCredTarget = "gemini:antigravity"
$agyCredBackup = Join-Path $HOME ".config\opencode\agy-cred.bak"

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class CredMan {
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
  public struct CRED { public int Flags; public int Type; public string TargetName; public string Comment; public long LastWritten; public int BlobSize; public IntPtr Blob; public int Persist; public int AttrCount; public IntPtr Attrs; public string TargetAlias; public string UserName; }
  [DllImport("advapi32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
  public static extern bool CredReadW(string t, int y, int f, out IntPtr c);
  [DllImport("advapi32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
  public static extern bool CredWriteW(ref CRED c, uint f);
  [DllImport("advapi32.dll")] public static extern void CredFree(IntPtr c);
}
"@

function Read-AgyBlob {
    $p = [IntPtr]::Zero
    if (-not [CredMan]::CredReadW($agyCredTarget, 1, 0, [ref]$p)) { throw "agy credential not found in Windows Credential Manager" }
    try {
        $sz = [Runtime.InteropServices.Marshal]::ReadInt32($p, 32)
        $bp = [Runtime.InteropServices.Marshal]::ReadIntPtr($p, 40)
        $persist = [Runtime.InteropServices.Marshal]::ReadInt32($p, 48)
        $bytes = New-Object byte[] $sz
        [Runtime.InteropServices.Marshal]::Copy($bp, $bytes, 0, $sz)
        return @{ bytes = $bytes; persist = $persist }
    } finally { [CredMan]::CredFree($p) }
}

function Write-AgyBlob([byte[]]$bytes, [int]$persist) {
    $c = New-Object CredMan+CRED
    $c.Flags = 0; $c.Type = 1; $c.TargetName = $agyCredTarget
    $c.UserName = "antigravity"; $c.Persist = $persist
    $c.BlobSize = $bytes.Length
    $c.Blob = [Runtime.InteropServices.Marshal]::AllocHGlobal($bytes.Length)
    try {
        [Runtime.InteropServices.Marshal]::Copy($bytes, 0, $c.Blob, $bytes.Length)
        if (-not [CredMan]::CredWriteW([ref]$c, 0)) { throw "CredWriteW failed" }
    } finally { [Runtime.InteropServices.Marshal]::FreeHGlobal($c.Blob) }
}

function Public-Accounts($data) {
    $fam = $data.activeIndexByFamily
    $i = 0
    foreach ($a in $data.accounts) {
        $q = $a.cachedQuota
        [PSCustomObject]@{
            index        = $i
            email        = $a.email
            enabled      = ($a.enabled -ne $false)
            activeClaude = ($fam -and $fam.claude -eq $i)
            activeGemini = ($fam -and $fam.gemini -eq $i)
            gemRemain    = $(if ($q -and $q.gemini) { $q.gemini.remainingFraction } else { $null })
            gemReset     = $(if ($q -and $q.gemini) { $q.gemini.resetTime } else { $null })
            clRemain     = $(if ($q -and $q.'non-gemini') { $q.'non-gemini'.remainingFraction } else { $null })
            clReset      = $(if ($q -and $q.'non-gemini') { $q.'non-gemini'.resetTime } else { $null })
            quotaUpdated = $a.cachedQuotaUpdatedAt
            dailyClaude  = $(if ($a.dailyRequestCounts) { $a.dailyRequestCounts.claude } else { $null })
            dailyGemini  = $(if ($a.dailyRequestCounts) { $a.dailyRequestCounts.gemini } else { $null })
        }
        $i++
    }
}

$htmlPath = Join-Path $PSScriptRoot "agy-dash.html"
if (Test-Path -LiteralPath $htmlPath) {
    $html = Get-Content -LiteralPath $htmlPath -Raw
} else {
    # Minimal fallback: the server must still answer if the asset is missing.
    $html = '<!doctype html><html><body style="background:#05070a;color:#00ff9c;font-family:monospace;padding:20px">AGY :: dashboard asset missing (agy-dash.html)</body></html>'
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
$listener.Start()

# Warm the egress cache before serving the first request. Otherwise the very
# first /api/ip blocks on two ipify lookups and the panel shows "-" for ~10s.
$script:ipCache = $null
$script:ipCache6 = $null
$script:ipCacheTs = 0
try { $script:ipCache = (Invoke-RestMethod "https://api.ipify.org?format=json" -TimeoutSec 4).ip } catch { }
try {
    $c = (Invoke-RestMethod "https://api64.ipify.org?format=json" -TimeoutSec 4).ip
    if ($c -and ([string]$c).Contains(":")) { $script:ipCache6 = [string]$c }
} catch { }
$script:ipCacheTs = [int64](((Get-Date).ToUniversalTime() - [datetime]"1970-01-01").TotalMilliseconds)

Write-Output "agy-dash listening on http://127.0.0.1:$Port/"

function Send-Json($ctx, $obj, $code = 200) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($obj | ConvertTo-Json -Depth 16))
    $ctx.Response.StatusCode = $code
    $ctx.Response.ContentType = "application/json"
    $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $ctx.Response.Close()
}

while ($true) {
    try { if (-not $listener.IsListening) { $listener.Start() } } catch { Start-Sleep -Seconds 2; continue }
    try {
        $ctx = $listener.GetContext()
    } catch { Start-Sleep -Seconds 1; continue }
    try {
        $req = $ctx.Request
        if ($req.HttpMethod -eq "GET" -and $req.Url.AbsolutePath -eq "/") {
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($html)
            $ctx.Response.ContentType = "text/html"
            # The page is regenerated on every dash restart; never let the
            # browser hold an old copy with a stale script.
            $ctx.Response.Headers.Add("Cache-Control", "no-store, max-age=0")
            $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
            $ctx.Response.Close()
        } elseif ($req.HttpMethod -eq "GET" -and $req.Url.AbsolutePath -eq "/api/accounts") {
            $data = Read-Store
            $accs = @(Public-Accounts $data)
            Send-Json $ctx @{
                ok           = $true
                total        = $accs.Count
                enabledCount = @($accs | Where-Object { $_.enabled }).Count
                activeIndex  = $data.activeIndex
                accounts     = $accs
            }
        } elseif ($req.HttpMethod -eq "POST" -and $req.Url.AbsolutePath -eq "/api/switch") {
            $body = (New-Object System.IO.StreamReader($req.InputStream)).ReadToEnd() | ConvertFrom-Json
            $data = Read-Store
            $n = $data.accounts.Count
            $idx = [int]$body.index
            if ($idx -lt 0 -or $idx -ge $n) { throw "Invalid index $idx" }
            if ($data.accounts[$idx].enabled -eq $false) { throw "Account disabled - enable first" }
            $fam = if ($body.family) { [string]$body.family } else { "all" }
            if (-not $data.activeIndexByFamily) { $data | Add-Member -NotePropertyName activeIndexByFamily -NotePropertyValue (@{ claude = $idx; gemini = $idx }) }
            if ($fam -eq "claude") { $data.activeIndexByFamily.claude = $idx }
            elseif ($fam -eq "gemini") { $data.activeIndexByFamily.gemini = $idx }
            else { $data.activeIndex = $idx; $data.activeIndexByFamily.claude = $idx; $data.activeIndexByFamily.gemini = $idx }
            Write-Store $data
            Send-Json $ctx @{ ok = $true; activeIndex = $idx; family = $fam }
        } elseif ($req.HttpMethod -eq "POST" -and $req.Url.AbsolutePath -eq "/api/toggle") {
            $body = (New-Object System.IO.StreamReader($req.InputStream)).ReadToEnd() | ConvertFrom-Json
            $data = Read-Store
            $idx = [int]$body.index
            if ($idx -lt 0 -or $idx -ge $data.accounts.Count) { throw "Invalid index $idx" }
            $data.accounts[$idx].enabled = [bool]$body.enabled
            Write-Store $data
            Send-Json $ctx @{ ok = $true; index = $idx; enabled = [bool]$body.enabled }
        } elseif ($req.HttpMethod -eq "POST" -and $req.Url.AbsolutePath -eq "/api/agy-use") {
            # Point agy CLI at this pool account: backup current credential,
            # then write the account's refreshToken in agy's own blob schema.
            # agy refreshes the access token itself on next use (standard
            # OAuth: stale access + valid refresh -> 401 -> refresh -> serve).
            $body = (New-Object System.IO.StreamReader($req.InputStream)).ReadToEnd() | ConvertFrom-Json
            $data = Read-Store
            $idx = [int]$body.index
            if ($idx -lt 0 -or $idx -ge $data.accounts.Count) { throw "Invalid index $idx" }
            $acc = $data.accounts[$idx]
            if (-not $acc.refreshToken) { throw "No refresh token on account $idx" }
            if ($acc.enabled -eq $false) { throw "Account disabled - enable first" }
            $cur = Read-AgyBlob
            [System.IO.File]::WriteAllBytes($agyCredBackup, $cur.bytes)
            $authMethod = "oauth"
            try {
                $old = [System.Text.Encoding]::UTF8.GetString($cur.bytes) | ConvertFrom-Json
                if ($old.auth_method) { $authMethod = [string]$old.auth_method }
            } catch {}
            $doc = @{
                token       = @{ access_token = ""; token_type = "Bearer"; refresh_token = [string]$acc.refreshToken; expiry = "2000-01-01T00:00:00Z" }
                auth_method = $authMethod
                id_token    = ""
            } | ConvertTo-Json -Depth 8 -Compress
            Write-AgyBlob ([System.Text.Encoding]::UTF8.GetBytes($doc)) ([int]$cur.persist)
            Send-Json $ctx @{ ok = $true; index = $idx; email = $acc.email; backup = $true }
        } elseif ($req.HttpMethod -eq "GET" -and $req.Url.AbsolutePath -eq "/api/agy-current") {
            # Which pool account is agy CLI actually serving right now? Hash the
            # live Windows credential and match it to a pool refreshToken.
            # Hashes only - no secret bytes ever leave this process.
            try { $cur = Read-AgyBlob } catch { Send-Json $ctx @{ ok = $false; error = "agy credential unreadable" } 400; continue }
            $hh = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($cur.bytes)).Replace("-", "")
            $data = Read-Store
            $found = $null; $i = 0
            foreach ($a in $data.accounts) {
                if ($a.refreshToken) {
                    $tb = [System.Text.Encoding]::UTF8.GetBytes([string]$a.refreshToken)
                    $hb = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($tb)).Replace("-", "")
                    if ($hb -eq $hh) { $found = @{ index = $i; email = $a.email }; break }
                }
                $i++
            }
            # Also match JSON-schema blobs: hash the embedded refresh_token field.
            if (-not $found) {
                try {
                    $doc = [System.Text.Encoding]::UTF8.GetString($cur.bytes) | ConvertFrom-Json
                    if ($doc.token.refresh_token) {
                        $tb2 = [System.Text.Encoding]::UTF8.GetBytes([string]$doc.token.refresh_token)
                        $hb2 = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($tb2)).Replace("-", "")
                        $j = 0
                        foreach ($a in $data.accounts) {
                            if ($a.refreshToken) {
                                $tb3 = [System.Text.Encoding]::UTF8.GetBytes([string]$a.refreshToken)
                                $hb3 = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($tb3)).Replace("-", "")
                                if ($hb3 -eq $hb2) { $found = @{ index = $j; email = $a.email }; break }
                            }
                            $j++
                        }
                    }
                } catch {}
            }
            Send-Json $ctx @{ ok = $true; serving = $found }
        } elseif ($req.HttpMethod -eq "POST" -and $req.Url.AbsolutePath -eq "/api/agy-restore") {
            if (-not (Test-Path -LiteralPath $agyCredBackup)) { throw "No backup present" }
            $cur = Read-AgyBlob
            Write-AgyBlob ([System.IO.File]::ReadAllBytes($agyCredBackup)) ([int]$cur.persist)
            Send-Json $ctx @{ ok = $true; restored = $true }
        } elseif ($req.HttpMethod -eq "POST" -and $req.Url.AbsolutePath -eq "/api/quota-refresh") {
            $mode = [string]$req.QueryString['mode']
            if (-not $mode) { $mode = 'serving' }
            $qs = Join-Path $PSScriptRoot 'agy-quota-refresh.ps1'
            if (-not (Test-Path -LiteralPath $qs)) { Send-Json $ctx @{ ok = $false; error = "refresher missing" } 404; continue }
            # Always run the refresher as a CHILD process. Running it in-process
            # would keep the named mutex acquired for the dashboard's lifetime,
            # so every later refresh would silently skip.
            $exe = (Get-Command pwsh.exe -ErrorAction SilentlyContinue).Source
            if (-not $exe) { $exe = (Get-Process -Id $PID).Path }
            $argList = @('-NoProfile', '-File', ('"' + $qs + '"'), '-Quiet')
            if ($mode -eq 'all') { $argList += '-All' } else { $argList += '-Serving' }
            Start-Process -FilePath $exe -ArgumentList $argList -WindowStyle Hidden
            Send-Json $ctx @{ ok = $true; mode = $mode; started = $true }
        } elseif ($req.HttpMethod -eq "GET" -and $req.Url.AbsolutePath -eq "/api/ip") {
            $warpExe = "C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe"
            $warpOut = ""
            try { $warpOut = (& $warpExe status 2>&1 | Out-String).Trim() } catch { $warpOut = "warp-cli unavailable" }
            $warpState = if ($warpOut -match "Status update:\s*(\w+)") { $Matches[1] } else { "unknown" }

            $rotState = $null
            $rotPath = Join-Path $env:TEMP "agy-ip-rotate.status.json"
            if (Test-Path -LiteralPath $rotPath) {
                try { $rotState = Get-Content -LiteralPath $rotPath -Raw | ConvertFrom-Json } catch { }
            }

            # Cache the egress lookup: polling every 1.5s must not hammer ipify.
            $nowMs = [int64](((Get-Date).ToUniversalTime() - [datetime]"1970-01-01").TotalMilliseconds)
            if (-not $script:ipCache -or ($nowMs - $script:ipCacheTs) -gt 10000) {
                $v4 = $null; $v6 = $null
                try { $v4 = (Invoke-RestMethod "https://api.ipify.org?format=json" -TimeoutSec 6).ip } catch { }
                try {
                    $cand = (Invoke-RestMethod "https://api64.ipify.org?format=json" -TimeoutSec 6).ip
                    if ($cand -and ([string]$cand).Contains(":")) { $v6 = [string]$cand }
                } catch { }
                $script:ipCache = $v4
                $script:ipCache6 = $v6
                $script:ipCacheTs = $nowMs
            }
            $display = if ($script:ipCache6) { $script:ipCache6 } else { $script:ipCache }

            Send-Json $ctx @{
                ok       = $true
                ip       = $script:ipCache
                ip6      = $script:ipCache6
                display  = $display
                warp     = @{ status = $warpState; raw = $warpOut }
                rotation = $rotState
            }
        } elseif ($req.HttpMethod -eq "POST" -and $req.Url.AbsolutePath -eq "/api/ip/rotate") {
            $rotPath = Join-Path $env:TEMP "agy-ip-rotate.status.json"
            if (Test-Path -LiteralPath $rotPath) {
                try {
                    $prev = Get-Content -LiteralPath $rotPath -Raw | ConvertFrom-Json
                    if ($prev.state -eq "running") {
                        $alive = Get-Process -Id ([int]$prev.pid) -ErrorAction SilentlyContinue
                        if ($alive) { Send-Json $ctx @{ ok = $false; error = "rotation already running"; pid = $prev.pid } 409; continue }
                    }
                } catch { }
            }
            $rotScript = Join-Path $PSScriptRoot "ip-rotate.ps1"
            if (-not (Test-Path -LiteralPath $rotScript)) { Send-Json $ctx @{ ok = $false; error = "ip-rotate.ps1 missing" } 404; continue }
            $exe = (Get-Command pwsh.exe -ErrorAction SilentlyContinue).Source
            if (-not $exe) { $exe = (Get-Process -Id $PID).Path }
            # Child process: a rotation takes 10-40s and this listener is single-threaded.
            Start-Process -FilePath $exe -ArgumentList @("-NoProfile", "-File", ('"' + $rotScript + '"'), "-Quiet") -WindowStyle Hidden
            Send-Json $ctx @{ ok = $true; started = $true }
        } else {
            Send-Json $ctx @{ ok = $false; error = "not found" } 404
        }
    } catch {
        try { Send-Json $ctx @{ ok = $false; error = $_.Exception.Message } 400 } catch {}
    }
}
