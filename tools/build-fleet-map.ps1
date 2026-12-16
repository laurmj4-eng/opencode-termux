param(
  [switch]$Json,
  [string]$OutFile,
  [Alias("Config")]
  [string]$ConfigPath
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$overlayPath = if ($ConfigPath) { $ConfigPath } else { Join-Path $root 'persona/opencode.hacker.jsonc' }

$raw = Get-Content -Raw -Path $overlayPath

$sb = New-Object System.Text.StringBuilder
$i = 0
$n = $raw.Length
$inString = $false
$inLine = $false
$inBlock = $false
while ($i -lt $n) {
  $c = $raw[$i]
  $next = if ($i + 1 -lt $n) { $raw[$i + 1] } else { '' }
  if ($inLine) {
    if ($c -eq "`n") { $inLine = $false; [void]$sb.Append($c) }
    $i++
    continue
  }
  if ($inBlock) {
    if ($c -eq '*' -and $next -eq '/') { $inBlock = $false; $i += 2; continue }
    $i++
    continue
  }
  if ($inString) {
    [void]$sb.Append($c)
    if ($c -eq '\') { if ($i + 1 -lt $n) { [void]$sb.Append($raw[$i + 1]) }; $i += 2; continue }
    if ($c -eq '"') { $inString = $false }
    $i++
    continue
  }
  if ($c -eq '"') { $inString = $true; [void]$sb.Append($c); $i++; continue }
  if ($c -eq '/' -and $next -eq '/') { $inLine = $true; $i += 2; continue }
  if ($c -eq '/' -and $next -eq '*') { $inBlock = $true; $i += 2; continue }
  [void]$sb.Append($c)
  $i++
}
$text = $sb.ToString()

$sb2 = New-Object System.Text.StringBuilder
$i = 0
$n = $text.Length
$inString = $false
while ($i -lt $n) {
  $c = $text[$i]
  if ($inString) {
    [void]$sb2.Append($c)
    if ($c -eq '\') { if ($i + 1 -lt $n) { [void]$sb2.Append($text[$i + 1]) }; $i += 2; continue }
    if ($c -eq '"') { $inString = $false }
    $i++
    continue
  }
  if ($c -eq '"') { $inString = $true; [void]$sb2.Append($c); $i++; continue }
  if ($c -eq ',') {
    $j = $i + 1
    while ($j -lt $n -and [char]::IsWhiteSpace($text[$j])) { $j++ }
    if ($j -lt $n -and ($text[$j] -eq '}' -or $text[$j] -eq ']')) { $i++; continue }
  }
  [void]$sb2.Append($c)
  $i++
}
$clean = $sb2.ToString()

$config = $clean | ConvertFrom-Json

$bossName = $config.default_agent
$bossModel = $config.agent.$bossName.model
$subagentDepth = if ($null -ne $config.experimental -and $null -ne $config.experimental.subagent_depth) { $config.experimental.subagent_depth } else { $config.subagent_depth }

$excluded = @('title', 'compaction', $bossName)
$agentList = @()
foreach ($prop in $config.agent.PSObject.Properties) {
  $name = $prop.Name
  if ($excluded -contains $name) { continue }
  $a = $prop.Value
  if (-not $a.model) { continue }
  $agentList += [pscustomobject]@{ name = $name; model = $a.model }
}

$models = $agentList | ForEach-Object { $_.model }
$distinct = ($models | Sort-Object -Unique).Count

$dupGroups = @{}
foreach ($g in ($agentList | Group-Object -Property model)) {
  if ($g.Count -gt 1) {
    $dupGroups[$g.Name] = @($g.Group | ForEach-Object { $_.name })
  }
}

$bossUsed = $agentList | Where-Object { $_.model -eq $bossModel }
$quorumFeasible = ($distinct -ge 4) -and (-not $bossUsed)

$rosterStr = ($agentList | Sort-Object name | ForEach-Object { "$($_.name)=$($_.model)" }) -join ';'
$sha = [System.Security.Cryptography.SHA256]::Create()
$bytes = [System.Text.Encoding]::UTF8.GetBytes($rosterStr)
$hashBytes = $sha.ComputeHash($bytes)
$rosterHash = ([BitConverter]::ToString($hashBytes) -replace '-', '').ToLower()

$fleetMap = [ordered]@{
  bossModel = $bossModel
  subagentDepth = $subagentDepth
  agents = $agentList
  distinctModels = $distinct
  duplicateModelGroups = $dupGroups
  quorumFeasible = $quorumFeasible
  rosterHash = $rosterHash
}

$jsonText = $fleetMap | ConvertTo-Json -Depth 10

if ($OutFile) {
  $dir = Split-Path -Parent $OutFile
  if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  [System.IO.File]::WriteAllText($OutFile, $jsonText, (New-Object System.Text.UTF8Encoding($false)))
}
if (-not $OutFile -and -not $Json) {
  $defaultOut = Join-Path $root '.opencode/state/fleet-map.json'
  $dir = Split-Path -Parent $defaultOut
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  [System.IO.File]::WriteAllText($defaultOut, $jsonText, (New-Object System.Text.UTF8Encoding($false)))
  Write-Host "Wrote $defaultOut"
}
if ($Json) {
  Write-Output $jsonText
}
