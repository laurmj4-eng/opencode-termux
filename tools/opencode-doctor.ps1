# opencode-cli doctor — static health check for this config tree.
# Read-only by default. Pass -Fix to automatically remediate safe warnings.
[CmdletBinding()]
param(
    [switch]$Fix
)

$ErrorActionPreference = 'Stop'
$root = 'C:\xampp\htdocs\opencode-cli'
$errors = 0
$warns  = 0

function Err([string]$m) { Write-Host "  ERROR  $m" -ForegroundColor Red;   $script:errors++ }
function Warn([string]$m){ Write-Host "  WARN   $m" -ForegroundColor Yellow; $script:warns++ }
function Ok([string]$m)  { Write-Host "  ok     $m" -ForegroundColor DarkGreen }

Write-Host "`n[1] JSON validity" -ForegroundColor Cyan
$projectCfg = Join-Path $root 'opencode.json'
$personaCfg = Join-Path $root 'persona\opencode.hacker.jsonc'

$proj = $null
try { $proj = Get-Content -LiteralPath $projectCfg -Raw | ConvertFrom-Json; Ok 'opencode.json parses' }
catch { Err ("opencode.json INVALID: " + $_.Exception.Message) }

$pers = $null
try {
    $raw = Get-Content -LiteralPath $personaCfg -Raw
    $stripped = ($raw -split "`n" | Where-Object { $_ -notmatch '^\s*//' }) -join "`n"
    $pers = $stripped | ConvertFrom-Json
    Ok 'persona/opencode.hacker.jsonc parses'
} catch { Err ("persona config INVALID: " + $_.Exception.Message) }

if (-not $proj) { Write-Host "`nCannot continue without a valid project config." -ForegroundColor Red; exit 1 }

Write-Host "`n[2] Agent -> model resolution" -ForegroundColor Cyan
$declared = @{}
if ($proj.provider.opencode.models) {
    $proj.provider.opencode.models.PSObject.Properties | ForEach-Object { $declared[$_.Name] = $true }
}
if ($pers -and $pers.provider.opencode.models) {
    $pers.provider.opencode.models.PSObject.Properties | ForEach-Object { $declared[$_.Name] = $true }
}
Ok ("declared models: " + $declared.Count)

$agentProps = $proj.agent.PSObject.Properties | Where-Object { $_.Value -and $_.Value.model }
foreach ($a in $agentProps) {
    $m = [string]$a.Value.model
    if ($m -like 'opencode/*') {
        $short = $m.Substring(9)
        if (-not $declared.ContainsKey($short)) {
            Err ("agent '$($a.Name)' uses undeclared model '$short'")
        }
    }
}
if ($agentProps.Count -gt 0 -and $errors -eq 0) { Ok ("all " + $agentProps.Count + " agent models resolve") }

Write-Host "`n[3] Agent prompt files exist" -ForegroundColor Cyan
$missingPrompts = 0
foreach ($a in $proj.agent.PSObject.Properties) {
    $pr = $a.Value.prompt
    if ($pr -and $pr -match '\{file:([^}]+)\}') {
        $path = $Matches[1]
        if (-not (Test-Path -LiteralPath $path)) { Err ("agent '$($a.Name)' prompt missing: $path"); $missingPrompts++ }
    }
}
if ($missingPrompts -eq 0) { Ok 'all agent prompt paths resolve' }

Write-Host "`n[4] Loop / truncation guards per agent" -ForegroundColor Cyan
foreach ($a in $proj.agent.PSObject.Properties) {
    $v = $a.Value
    if (-not $v -or $v.disable) { continue }
    if (-not $v.steps)    { Warn ("agent '$($a.Name)' has no steps cap") }
    if ($v.max_tokens -and [int]$v.max_tokens -lt 4096) { Warn ("agent '$($a.Name)' max_tokens=" + $v.max_tokens + " (truncation risk)") }
}
if ($warns -eq 0) { Ok 'every agent has a steps cap and a sane token budget' }

Write-Host "`n[5] Duplicate prompt/config files" -ForegroundColor Cyan
$promptDir = Join-Path $root '.opencode\prompts'
$seen = @{}
foreach ($f in Get-ChildItem -LiteralPath $promptDir -Filter '*.md' -File) {
    $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $key = [System.BitConverter]::ToString($sha.ComputeHash($bytes))
    $sha.Dispose()
    if ($seen.ContainsKey($key)) { Err ("duplicate prompt: $($f.Name) == $($seen[$key])") }
    else { $seen[$key] = $f.Name }
}
Ok ("prompt files checked: " + $seen.Count)

Write-Host "`n[6] Stale backups inside live config dirs" -ForegroundColor Cyan
$stale = @()
foreach ($d in @('.opencode\agent','.opencode\prompts','.opencode\plugin')) {
    $full = Join-Path $root $d
    if (Test-Path -LiteralPath $full) {
        $stale += Get-ChildItem -LiteralPath $full -File -Filter '*.bak*'
        $stale += Get-ChildItem -LiteralPath $full -File -Filter '*.orig'
    }
}
$stale += Get-ChildItem -LiteralPath $root -File -Filter 'opencode.json.bak-*' -ErrorAction SilentlyContinue
$stale += Get-ChildItem -LiteralPath $root -File -Filter 'opencode.ps1.bak-*' -ErrorAction SilentlyContinue

if ($stale.Count -gt 0) {
    if ($Fix) {
        $backupDir = Join-Path $root '.opencode\backup'
        New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
        foreach ($s in $stale) {
            Move-Item -LiteralPath $s.FullName -Destination (Join-Path $backupDir $s.Name) -Force
            Ok ("moved stale file to backup: " + $s.Name)
        }
    } else {
        foreach ($s in $stale) { Warn ("stale file in live dir: " + $s.FullName.Replace($root,'') ) }
    }
} else { Ok 'no stale backups in live dirs' }

Write-Host "`n[7] Session state orphans" -ForegroundColor Cyan
$stateDir = Join-Path $root '.opencode/state'
if (Test-Path -LiteralPath $stateDir) {
    $all = Get-ChildItem -LiteralPath $stateDir -File
    $orphans = $all | Where-Object { $_.Length -lt 400 }
    if ($Fix -and $orphans.Count -gt 0) {
        foreach ($o in $orphans) {
            Remove-Item -LiteralPath $o.FullName -Force -ErrorAction SilentlyContinue
        }
        $remaining = (Get-ChildItem -LiteralPath $stateDir -File).Count
        Ok ("pruned $($orphans.Count) orphan state files | remaining active: $remaining")
    } else {
        Ok ("state files: " + $all.Count + " | orphans(<400B): " + $orphans.Count)
        if ($orphans.Count -gt 20) { Warn 'many orphan state files — pass -Fix to prune' }
    }
}

Write-Host "`n[8] Skill integrity" -ForegroundColor Cyan
$skillDir = Join-Path $root '.opencode\skills'
$noSkillMd = @()
foreach ($d in Get-ChildItem -LiteralPath $skillDir -Directory) {
    if (-not (Test-Path -LiteralPath (Join-Path $d.FullName 'SKILL.md'))) { $noSkillMd += $d.Name }
}
if ($noSkillMd.Count -gt 0) { foreach ($n in $noSkillMd) { Warn ("skill dir without SKILL.md: $n") } }
else { Ok 'all skill dirs have SKILL.md' }

Write-Host "`n[9] Plugin integrity & exports" -ForegroundColor Cyan
$pluginCount = 0
$pluginErrors = 0
if ($proj.plugin) {
    foreach ($p in $proj.plugin) {
        $pPath = $p
        if ($pPath -like 'file:///*') { $pPath = $pPath -replace '^file:///[a-zA-Z]:','' }
        if (-not [System.IO.Path]::IsPathRooted($pPath)) { $pPath = Join-Path $root $pPath }
        if (-not (Test-Path -LiteralPath $pPath)) {
            Err ("plugin file missing: $p")
            $pluginErrors++
        } else {
            $pluginCount++
        }
    }
}
if ($pluginErrors -eq 0 -and $pluginCount -gt 0) { Ok ("all $pluginCount declared plugins exist on disk") }

Write-Host "`n=== RESULT ===" -ForegroundColor Cyan
Write-Host ("errors: " + $errors + " | warnings: " + $warns)
if ($errors -gt 0) { exit 1 } else { exit 0 }
