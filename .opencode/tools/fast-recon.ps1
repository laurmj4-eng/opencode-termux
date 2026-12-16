# fast-recon.ps1 - collapse a first-pass recon sweep into ONE invocation = ONE model turn.
# A worker that runs 6 probes as 6 separate tool calls pays 6 model round-trips of latency
# (14-26s each on the free tier). This does the same work in one process.
#
# Usage: powershell -NoProfile -File .opencode\tools\fast-recon.ps1 -Target example.com
# Output is one compact block, greppable: DNS= / PORT= / HDR= / PATH= / TLS=

param(
    [Parameter(Mandatory = $true)][string]$Target,
    [int]$ConnectTimeoutMs = 1200,
    [int]$HttpTimeoutSec = 5,
    [string]$WordList = ''
)

$ErrorActionPreference = 'SilentlyContinue'
$sw = [System.Diagnostics.Stopwatch]::StartNew()

function Emit { param([string]$Line) Write-Output $Line }

# ---------- 1. DNS ----------
$ips = @()
try {
    $ips = @([System.Net.Dns]::GetHostAddresses($Target) | ForEach-Object { $_.IPAddressToString })
} catch { }
if ($ips.Count -eq 0) {
    Emit "DNS=NXDOMAIN target=$Target"
} else {
    Emit ("DNS=OK target={0} ips={1}" -f $Target, ($ips -join ','))
}

# ---------- 2. TCP ports ----------
$ports = @(21, 22, 25, 80, 443, 3306, 5432, 6379, 8080, 8443, 9200, 27017)
$open = @()
foreach ($p in $ports) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $task = $c.ConnectAsync($Target, $p)
        if ($task.Wait($ConnectTimeoutMs) -and $c.Connected) {
            $open += $p
            Emit "PORT=$p state=open"
        }
    } catch { }
    finally { $c.Close() }
}
if ($open.Count -eq 0) { Emit 'PORT=none_open' }

# ---------- 3. HTTP headers (follows redirect, no body) ----------
$schemes = @()
if ($open -contains 443 -or $open -contains 8443) { $schemes += 'https' }
if ($open -contains 80 -or $open -contains 8080) { $schemes += 'http' }
if ($schemes.Count -eq 0) { $schemes = @('https', 'http') }

$live = @()
foreach ($s in $schemes) {
    $url = "${s}://$Target/"
    $hdr = & curl.exe -k -sS -I -L --max-time $HttpTimeoutSec $url 2>$null
    if ($LASTEXITCODE -eq 0 -and $hdr) {
        $code = ($hdr | Select-String -Pattern '^HTTP/' | Select-Object -Last 1).ToString()
        $srv  = ($hdr | Select-String -Pattern '^(?i)server:' | Select-Object -First 1).ToString()
        $pow  = ($hdr | Select-String -Pattern '^(?i)x-powered-by:' | Select-Object -First 1).ToString()
        Emit ("HDR url={0} {1}" -f $url, $code.Trim())
        if ($srv) { Emit ("HDR server={0}" -f $srv.Trim()) }
        if ($pow) { Emit ("HDR powered_by={0}" -f $pow.Trim()) }
        $live += $s
    } else {
        Emit ("HDR url={0} unreachable" -f $url)
    }
}

# ---------- 4. TLS certificate ----------
foreach ($s in @('https')) {
    if ($live -notcontains $s) { continue }
    try {
        $req = [System.Net.HttpWebRequest]::Create("https://$Target/")
        $req.Timeout = $HttpTimeoutSec * 1000
        $req.ServerCertificateValidationCallback = { $true }
        $resp = $req.GetResponse()
        $cert = $req.ServicePoint.Certificate
        if ($cert) {
            Emit ("TLS subject={0} issuer={1} expires={2}" -f $cert.Subject, $cert.Issuer, $cert.GetExpirationDateString())
        }
        $resp.Close()
    } catch { }
}

# ---------- 5. Common paths ----------
$paths = @('/.git/config', '/.env', '/robots.txt', '/sitemap.xml', '/wp-login.php',
    '/admin', '/api', '/swagger.json', '/openapi.json', '/actuator', '/server-status')
if ($WordList -and (Test-Path -LiteralPath $WordList)) {
    $paths = @(Get-Content -LiteralPath $WordList | Where-Object { $_ -and $_.Trim() } | ForEach-Object { '/' + $_.Trim().TrimStart('/') })
}
foreach ($s in $live) {
    foreach ($p in $paths) {
        $u = "${s}://$Target$p"
        $code = & curl.exe -k -sS -o NUL -w '%{http_code}' --max-time $HttpTimeoutSec $u 2>$null
        if ($code -and $code -notin @('000', '404')) {
            Emit ("PATH={0} status={1}" -f $p, $code)
        }
    }
}

$sw.Stop()
Emit ("DONE target={0} elapsed_ms={1} open_ports={2} live_schemes={3}" -f $Target, $sw.ElapsedMilliseconds, $open.Count, ($live -join ','))
