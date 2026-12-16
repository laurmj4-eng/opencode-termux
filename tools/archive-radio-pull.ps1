#requires -version 5.1
<#
  archive-radio-pull.ps1
  Open-source MP3 harvester for archive.org (Internet Archive).
  Buckets: Tagalog/OPM, OPM classics, public-domain oldies (78rpm), love songs, remix, CC netlabels.
  Resumable: counts existing .mp3 bytes in -Dest toward -TargetGB, so re-running continues.
#>
[CmdletBinding()]
param(
    [string]$Dest     = 'D:\Music',
    [double]$TargetGB = 1.72,
    [int]$MinFileKB   = 600,
    [int]$MaxFileMB   = 26,
    [string]$LogPath  = 'D:\Music\_pull-log.csv'
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$UA = @{ 'User-Agent' = 'archive-radio-pull/1.0' }

New-Item -ItemType Directory -Path $Dest -Force | Out-Null

$targetBytes = [int64]($TargetGB * 1GB)
$drive = Get-Volume | Where-Object { $_.DriveLetter -eq (Split-Path $Dest -Qualifier).TrimEnd(':') }
if ($drive) {
    $free = [int64]$drive.SizeRemaining
    if ($free -lt 150MB) { throw "Free space too low on $($drive.DriveLetter): $([math]::Round($free/1MB))MB" }
    if ($targetBytes -gt ($free - 120MB)) { $targetBytes = [int64]($free - 120MB) }
}

# --- resume: count what is already there -------------------------------------
$have = [int64]((Get-ChildItem -Path $Dest -Filter *.mp3 -Recurse -File -ErrorAction SilentlyContinue |
                 Measure-Object -Property Length -Sum).Sum)
if (-not $have) { $have = 0 }
Write-Host ("[RESUME] existing mp3 bytes: {0} MB" -f [math]::Round($have/1MB,1))
if ($have -ge $targetBytes) { Write-Host '[DONE] target already met.'; return }

$JunkSkip = 'bible|quran|koran|mass|rosary|sermon|preach|homily|novena|prayer|athkar|tafsir|podcast|reading|lecture|audiobook|interview|news'

$buckets = @(
    @{ Name = '01-Tagalog-OPM';    MB = 470; Q = 'mediatype:audio AND format:MP3 AND (title:tagalog OR title:OPM OR title:pinoy) AND NOT title:(bible OR mass OR quran OR podcast OR rosary OR sermon OR preach OR reading)' }
    @{ Name = '02-OPM-Classics';   MB = 220; Q = 'mediatype:audio AND format:MP3 AND (title:kundiman OR title:harana OR title:"OPM classics" OR title:"OPM band era" OR title:"OPM hits" OR title:"OPM playlist")' }
    @{ Name = '03-Oldies-78rpm';   MB = 300; Q = 'collection:78rpm AND format:MP3' }
    @{ Name = '04-Love-Songs';     MB = 250; Q = 'mediatype:audio AND format:MP3 AND (title:"love songs" OR title:"love song") AND NOT title:(podcast OR bible OR mass)' }
    @{ Name = '05-Remix';          MB = 250; Q = 'mediatype:audio AND format:MP3 AND (title:remix OR title:"dance mix" OR title:bootleg)' }
    @{ Name = '06-English-CC';     MB = 230; Q = 'collection:netlabels AND format:MP3' }
)

if (-not (Test-Path $LogPath)) {
    'ts,identifier,file,bytes,status' | Set-Content -LiteralPath $LogPath -Encoding UTF8
}

function Get-SearchIds {
    param([string]$Q, [int]$Rows = 120)
    $url = 'https://archive.org/advancedsearch.php?q={0}&fl%5B%5D=identifier&rows={1}&page=1&output=json&sort%5B%5D=downloads+desc' -f ([uri]::EscapeDataString($Q)), $Rows
    $r = Invoke-RestMethod -Uri $url -Headers $UA -TimeoutSec 60
    return @($r.response.docs | ForEach-Object { $_.identifier })
}

$grandStart = Get-Date
foreach ($b in $buckets) {
    if ($have -ge $targetBytes) { break }

    $bDir = Join-Path $Dest $b.Name
    New-Item -ItemType Directory -Path $bDir -Force | Out-Null
    $bHave = [int64]((Get-ChildItem $bDir -Filter *.mp3 -Recurse -File -ErrorAction SilentlyContinue |
                      Measure-Object -Property Length -Sum).Sum)
    if (-not $bHave) { $bHave = 0 }
    $bTarget = [int64]($b.MB * 1MB)

    Write-Host ("`n=== {0} | have {1}MB / target {2}MB" -f $b.Name, [math]::Round($bHave/1MB), $b.MB)
    if ($bHave -ge $bTarget) { Write-Host '  [skip] bucket satisfied'; continue }

    try { $ids = Get-SearchIds -Q $b.Q } catch { Write-Host "  [warn] search failed: $($_.Exception.Message)"; continue }
    Write-Host ("  candidates: {0}" -f $ids.Count)

    foreach ($id in $ids) {
        if ($have -ge $targetBytes -or $bHave -ge $bTarget) { break }
        try {
            $meta = Invoke-RestMethod -Uri "https://archive.org/metadata/$id" -Headers $UA -TimeoutSec 45
        } catch { continue }

        $files = @($meta.files | Where-Object {
            $_.name -match '\.mp3$' -and $_.size -and
            $_.name -notmatch $JunkSkip -and
            [int64]$_.size -ge ($MinFileKB * 1KB) -and [int64]$_.size -le ($MaxFileMB * 1MB)
        })
        if ($files.Count -eq 0) { continue }

        foreach ($f in $files) {
            if ($have -ge $targetBytes -or $bHave -ge $bTarget) { break }

            $safe = ($f.name -replace '[<>:"/\\|?*]', '_')
            if ($safe.Length -gt 150) { $safe = $safe.Substring($safe.Length - 150) }
            $out = Join-Path $bDir $safe
            if (Test-Path -LiteralPath $out) { continue }

            $url = 'https://archive.org/download/{0}/{1}' -f $id, [uri]::EscapeDataString($f.name)
            $tmp = "$out.part"
            try {
                curl.exe -sSL --max-time 240 --retry 1 -A "archive-radio-pull/1.0" -o "$tmp" "$url" 2>$null
                if ((Test-Path -LiteralPath $tmp) -and (Get-Item -LiteralPath $tmp).Length -gt ($MinFileKB * 1KB)) {
                    Move-Item -LiteralPath $tmp -Destination $out -Force
                    $sz = (Get-Item -LiteralPath $out).Length
                    $have += $sz; $bHave += $sz
                    "{0},{1},{2},{3},ok" -f (Get-Date -Format s), $id, $safe, $sz | Add-Content -LiteralPath $LogPath -Encoding UTF8
                    Write-Host ("  +{0,6}MB  [{1}]  {2}" -f [math]::Round($sz/1MB,1), $b.Name.Substring(0,2), $safe.Substring(0, [Math]::Min(60, $safe.Length)))
                } else {
                    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                    "{0},{1},{2},0,short" -f (Get-Date -Format s), $id, $safe | Add-Content -LiteralPath $LogPath -Encoding UTF8
                }
            } catch {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                "{0},{1},{2},0,err" -f (Get-Date -Format s), $id, $safe | Add-Content -LiteralPath $LogPath -Encoding UTF8
            }
        }
        Write-Host ("    running total: {0} MB" -f [math]::Round($have/1MB))
    }
}

$elapsed = (Get-Date) - $grandStart
$count = (Get-ChildItem $Dest -Filter *.mp3 -Recurse -File -ErrorAction SilentlyContinue).Count
Write-Host ("`n[SUMMARY] files={0} total={1}MB target={2}MB elapsed={3}min" -f $count, [math]::Round($have/1MB), [math]::Round($targetBytes/1MB), [math]::Round($elapsed.TotalMinutes,1))
