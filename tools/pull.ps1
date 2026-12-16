#requires -version 5.1
<#
  pull.ps1 - parallel open-source MP3 harvester (archive.org)
  Live progress bar with %, MB done, speed and ETA.
  Resumable: re-run continues where it stopped.
#>
[CmdletBinding()]
param(
    [string]$Dest     = 'D:\Music',
    [double]$TargetGB = 1.72,
    [int]$Parallel    = 16,
    [int]$MinFileKB   = 600,
    [int]$MaxFileMB   = 26
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$UA = 'archive-radio-pull/1.0'
$JunkSkip = 'bible|quran|koran|mass|rosary|sermon|preach|homily|novena|prayer|athkar|tafsir|podcast|reading|lecture|audiobook|interview|news'

New-Item -ItemType Directory -Path $Dest -Force | Out-Null
Get-ChildItem -Path $Dest -Filter *.part -Recurse -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue

$targetBytes = [int64]($TargetGB * 1GB)
$vol  = Get-Volume -DriveLetter ((Split-Path $Dest -Qualifier).TrimEnd(':')) -ErrorAction SilentlyContinue
$free = if ($vol) { [int64]$vol.SizeRemaining } else { [int64]0 }
if ($free -gt 0 -and $targetBytes -gt ($free - 100MB)) { $targetBytes = [int64]($free - 100MB) }

function Get-DoneBytes {
    $s = (Get-ChildItem -Path $Dest -Filter *.mp3 -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
    if ($s) { [int64]$s } else { [int64]0 }
}

$have = Get-DoneBytes
Write-Host ("[RESUME] already on disk: {0} MB / target {1} MB" -f [math]::Round($have/1MB,1), [math]::Round($targetBytes/1MB,1))

# ---------------------------------------------------------------- PHASE 1: manifest
$manifestPath = Join-Path $Dest '_manifest.json'
$buckets = @(
    @{ Name='01-Tagalog-OPM';  MB=470; Q='mediatype:audio AND format:MP3 AND (title:tagalog OR title:OPM OR title:pinoy) AND NOT title:(bible OR mass OR quran OR podcast OR rosary OR sermon OR preach OR reading)' }
    @{ Name='02-OPM-Classics'; MB=220; Q='mediatype:audio AND format:MP3 AND (title:kundiman OR title:harana OR title:"OPM classics" OR title:"OPM band era" OR title:"OPM hits" OR title:"OPM playlist")' }
    @{ Name='03-Oldies-78rpm'; MB=300; Q='collection:78rpm AND format:MP3' }
    @{ Name='04-Love-Songs';   MB=250; Q='mediatype:audio AND format:MP3 AND (title:"love songs" OR title:"love song") AND NOT title:(podcast OR bible OR mass)' }
    @{ Name='05-Remix';        MB=250; Q='mediatype:audio AND format:MP3 AND (title:remix OR title:"dance mix" OR title:bootleg)' }
    @{ Name='06-English-CC';   MB=230; Q='collection:netlabels AND format:MP3' }
)

if (Test-Path -LiteralPath $manifestPath) {
    Write-Host '[MANIFEST] reusing cached _manifest.json'
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
} else {
    Write-Host "[MANIFEST] building (parallel $Parallel)..."
    $pool = [runspacefactory]::CreateRunspacePool(1, $Parallel)
    $pool.Open()
    $jobs = New-Object System.Collections.ArrayList

    foreach ($b in $buckets) {
        $url = 'https://archive.org/advancedsearch.php?q={0}&fl%5B%5D=identifier&rows=150&page=1&output=json&sort%5B%5D=downloads+desc' -f [uri]::EscapeDataString($b.Q)
        try { $r = Invoke-RestMethod -Uri $url -Headers @{'User-Agent'=$UA} -TimeoutSec 60 } catch { Write-Host "  [warn] search failed $($b.Name)"; continue }
        foreach ($d in $r.response.docs) {
            $ps = [powershell]::Create()
            $ps.RunspacePool = $pool
            [void]$ps.AddScript({
                param($id, $bucket, $junk, $minKb, $maxMb, $ua)
                try {
                    $m = Invoke-RestMethod -Uri "https://archive.org/metadata/$id" -Headers @{'User-Agent'=$ua} -TimeoutSec 45
                } catch { return }
                $out = @()
                foreach ($f in $m.files) {
                    if ($f.name -notmatch '\.mp3$') { continue }
                    if (-not $f.size) { continue }
                    if ($f.name -match $junk) { continue }
                    $sz = [int64]$f.size
                    if ($sz -lt ($minKb * 1KB) -or $sz -gt ($maxMb * 1MB)) { continue }
                    $out += [pscustomobject]@{ bucket=$bucket; id=$id; name=$f.name; size=$sz }
                }
                return $out
            }).AddArgument($d.identifier).AddArgument($b.Name).AddArgument($JunkSkip).AddArgument($MinFileKB).AddArgument($MaxFileMB).AddArgument($UA)
            [void]$jobs.Add([pscustomobject]@{ PS=$ps; H=$ps.BeginInvoke() })
        }
    }

    $manifest = New-Object System.Collections.ArrayList
    $n = 0
    foreach ($j in $jobs) {
        $n++
        try { foreach ($o in $j.PS.EndInvoke($j.H)) { [void]$manifest.Add($o) } } catch { }
        $j.PS.Dispose()
        if ($n % 50 -eq 0) { Write-Host "  metadata $n/$($jobs.Count) -> $($manifest.Count) files" }
    }
    $pool.Close(); $pool.Dispose()
    $manifest | ConvertTo-Json -Compress | Set-Content -LiteralPath $manifestPath -Encoding UTF8
    Write-Host "[MANIFEST] $($manifest.Count) mp3 candidates cached"
}

# ---------------------------------------------------------------- PHASE 2: parallel pull
$byBucket = $manifest | Group-Object bucket
$plan = New-Object System.Collections.ArrayList
foreach ($b in $buckets) {
    $g = $byBucket | Where-Object Name -eq $b.Name
    if (-not $g) { continue }
    $budget = [int64]($b.MB * 1MB) * 1.25   # 25% reserve for failures
    $acc = [int64]0
    foreach ($f in ($g.Group | Sort-Object { Get-Random })) {
        if ($acc -ge $budget) { break }
        [void]$plan.Add([pscustomobject]@{ bucket=$b.Name; id=$f.id; name=$f.name; size=[int64]$f.size })
        $acc += [int64]$f.size
    }
}
Write-Host "[PLAN] $($plan.Count) files queued, $([math]::Round((($plan|Measure-Object size -Sum).Sum)/1MB,1)) MB of candidates`n"

$sw = [Diagnostics.Stopwatch]::StartNew()
$startBytes = Get-DoneBytes
$have = $startBytes
$i = 0
$ok = 0; $fail = 0

function Show-Bar($have, $target, $startBytes, $sw) {
    $pct = [math]::Min(100, [math]::Round(($have / $target) * 100, 1))
    $fill = [int]([math]::Floor($pct / 2.5))
    $bar = ('#' * $fill).PadRight(40, '-')
    $mb = [math]::Round($have / 1MB, 1); $tm = [math]::Round($target / 1MB, 1)
    $secs = $sw.Elapsed.TotalSeconds
    $speed = if ($secs -gt 0) { ($have - $startBytes) / 1MB / $secs } else { 0 }
    $eta = if ($speed -gt 0.05) { ($target - $have) / 1MB / $speed } else { 0 }
    $etaTxt = if ($eta -gt 0) { '{0:mm\:ss}' -f [TimeSpan]::FromSeconds($eta) } else { '--:--' }
    Write-Host ("`r[$bar] {0,5}%  {1}/{2} MB  {3,5:N1} MB/s  ETA {4} " -f $pct, $mb, $tm, $speed, $etaTxt) -NoNewline
    "$pct% $mb/$tm MB ${speed}MB/s ETA $etaTxt" | Set-Content -LiteralPath (Join-Path $Dest '_progress.txt') -Encoding UTF8
}

while ($i -lt $plan.Count -and $have -lt $targetBytes) {
    $remain = $targetBytes - $have
    $batchSize = if ($remain -lt 150MB) { 4 } else { $Parallel }
    $batch = @()
    while ($batch.Count -lt $batchSize -and $i -lt $plan.Count) { $batch += $plan[$i]; $i++ }

    $cargs = @('--parallel', '--parallel-max', "$batchSize", '--retry', '2', '--retry-delay', '1', '--max-time', '600', '-sS', '-A', $UA, '--create-dirs')
    $map = @()
    foreach ($f in $batch) {
        $dir = Join-Path $Dest $f.bucket
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $safe = ($f.name -replace '[<>:"/\\|?*]', '_')
        if ($safe.Length -gt 150) { $safe = $safe.Substring($safe.Length - 150) }
        $out = Join-Path $dir $safe
        if (Test-Path -LiteralPath $out) { continue }
        $url = 'https://archive.org/download/{0}/{1}' -f $f.id, [uri]::EscapeDataString($f.name)
        $cargs += @('-o', $out, $url)
        $map += [pscustomobject]@{ out=$out; size=$f.size }
    }
    if ($map.Count -eq 0) { continue }

    $p = Start-Process -FilePath 'curl.exe' -ArgumentList $cargs -WindowStyle Hidden -PassThru -RedirectStandardError (Join-Path $env:TEMP 'curl.err')
    while (-not $p.HasExited) {
        $have = Get-DoneBytes
        Show-Bar $have $targetBytes $startBytes $sw
        Start-Sleep -Milliseconds 900
    }
    foreach ($m in $map) {
        if ((Test-Path -LiteralPath $m.out) -and (Get-Item -LiteralPath $m.out).Length -gt ($MinFileKB * 1KB)) { $ok++ } else { $fail++; Remove-Item -LiteralPath $m.out -Force -ErrorAction SilentlyContinue }
    }
    $have = Get-DoneBytes
    Show-Bar $have $targetBytes $startBytes $sw
}

Write-Host "`n"
$final = Get-DoneBytes
$count = (Get-ChildItem -Path $Dest -Filter *.mp3 -Recurse -File -ErrorAction SilentlyContinue).Count
Show-Bar $final $targetBytes $startBytes $sw
Write-Host ("`n[DONE] files={0} ok={1} fail={2} total={3}MB / {4}MB  elapsed={5}min" -f $count, $ok, $fail, [math]::Round($final/1MB,1), [math]::Round($targetBytes/1MB,1), [math]::Round($sw.Elapsed.TotalMinutes,1))
Write-Host "[DONE] folder: $Dest"

