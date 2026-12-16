#requires -Version 5.1
<#
.SYNOPSIS
    Drift + coverage test for the canonical fleet roster (P1.5).
.DESCRIPTION
    PowerShell 5.1 compatible, no external modules.
    Temp-copies persona/fleet.json + both overlays, then verifies:
      - temp-copy -Check passes
      - mutating one model in a temp config -> ROSTER_DRIFT ... field=model, exit 1
      - removing one agent from a temp config -> drift, exit 1
      - -Write produces valid JSON at a temp -Out
      - source covers every modeled agent in both overlays
      - routing groups reference known agent ids
      - duplicate model inside a routing group is a warning
      - a group with fewer than 4 distinct models is a failure
    Emits PASS ... lines and a final RESULT line. Exit 1 on any failure.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$scriptRoot = $PSScriptRoot
if ([string]::IsNullOrEmpty($scriptRoot)) { $scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path }
$repoRoot = Split-Path -Parent $scriptRoot

$genScript = Join-Path $repoRoot 'tools\generate-fleet-roster.ps1'
$personaRoot = Join-Path $repoRoot 'persona'
$srcRepo = Join-Path $personaRoot 'fleet.json'
$defRepo = Join-Path $personaRoot 'opencode.default.jsonc'
$hakRepo = Join-Path $personaRoot 'opencode.hacker.jsonc'

$script:failures = 0
$script:warnings = 0

function Pass([string]$msg) { Write-Output ("PASS " + $msg) }
function Warn([string]$msg) { $script:warnings++; Write-Output ("WARN " + $msg) }
function Fail([string]$msg) { $script:failures++; Write-Output ("FAIL " + $msg) }

# ---- JSONC helpers (PowerShell 5.1 safe) ----------------------------------

function Remove-JsoncComments {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $sb = New-Object System.Text.StringBuilder
    $len = $Text.Length; $i = 0; $inString = $false; $escape = $false
    while ($i -lt $len) {
        $c = $Text[$i]
        if ($inString) {
            [void]$sb.Append($c)
            if ($escape) { $escape = $false } elseif ($c -eq '\') { $escape = $true } elseif ($c -eq '"') { $inString = $false }
            $i++; continue
        }
        if ($c -eq '"') { $inString = $true; [void]$sb.Append($c); $i++; continue }
        if ($c -eq '/' -and ($i + 1) -lt $len) {
            $n = $Text[$i + 1]
            if ($n -eq '/') { $i += 2; while ($i -lt $len -and $Text[$i] -ne "`n" -and $Text[$i] -ne "`r") { $i++ }; continue }
            if ($n -eq '*') { $i += 2; while (($i + 1) -lt $len -and -not ($Text[$i] -eq '*' -and $Text[$i + 1] -eq '/')) { $i++ }; $i += 2; if ($i -gt $len) { $i = $len }; continue }
        }
        [void]$sb.Append($c); $i++
    }
    return $sb.ToString()
}

function Remove-TrailingCommas {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $sb = New-Object System.Text.StringBuilder
    $len = $Text.Length; $i = 0; $inString = $false; $escape = $false
    while ($i -lt $len) {
        $c = $Text[$i]
        if ($inString) {
            [void]$sb.Append($c)
            if ($escape) { $escape = $false } elseif ($c -eq '\') { $escape = $true } elseif ($c -eq '"') { $inString = $false }
            $i++; continue
        }
        if ($c -eq '"') { $inString = $true; [void]$sb.Append($c); $i++; continue }
        if ($c -eq ',') {
            $j = $i + 1
            while ($j -lt $len -and [char]::IsWhiteSpace($Text[$j])) { $j++ }
            if ($j -lt $len -and ($Text[$j] -eq '}' -or $Text[$j] -eq ']')) { $i++; continue }
        }
        [void]$sb.Append($c); $i++
    }
    return $sb.ToString()
}

function Read-Jsonc {
    param([string]$Path)
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    return (Remove-TrailingCommas (Remove-JsoncComments $text) | ConvertFrom-Json)
}

function Get-Field {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) { if ($Object.Contains($Name)) { return $Object[$Name] }; return $null }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p) { return $null }
    return $p.Value
}

function Get-Names {
    param($Object)
    if ($null -eq $Object) { return @() }
    if ($Object -is [System.Collections.IDictionary]) { return @($Object.Keys | ForEach-Object { [string]$_ }) }
    return @($Object.PSObject.Properties.Name | ForEach-Object { [string]$_ })
}

function Get-ModeledAgents {
    param($Config)
    $result = @{}
    $node = Get-Field $Config 'agent'
    if ($null -eq $node) { $node = Get-Field $Config 'agents' }
    if ($null -eq $node) { return $result }
    foreach ($name in (Get-Names $node)) {
        $a = Get-Field $node $name
        if ($null -eq $a) { continue }
        $model = Get-Field $a 'model'
        if ($model -is [string] -and -not [string]::IsNullOrWhiteSpace($model)) { $result[$name] = $a }
    }
    return $result
}

function Get-PersonaAgents {
    param($Src, [string]$Persona)
    $result = @{}
    $personas = Get-Field $Src 'personas'
    if ($null -eq $personas) { return $result }
    $node = Get-Field $personas $Persona
    if ($null -eq $node) { return $result }
    $agents = Get-Field $node 'agents'
    if ($null -eq $agents) { return $result }
    foreach ($name in (Get-Names $agents)) { $result[$name] = Get-Field $agents $name }
    return $result
}

function Save-JsonNoBom {
    param([string]$Path, [string]$Content)
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}

# ---- generator invocation -------------------------------------------------

function Invoke-Gen {
    param([string[]]$GenArgs)
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $genScript @GenArgs 2>&1 | Out-String
    $code = $LASTEXITCODE
    return [pscustomobject]@{ Output = $o; ExitCode = $code }
}

# ---- routing validation ---------------------------------------------------

function Get-KnownAgentModels {
    param($Src)
    $map = @{}
    $personas = Get-Field $Src 'personas'
    if ($null -ne $personas) {
        foreach ($pn in (Get-Names $personas)) {
            $agents = Get-Field (Get-Field $personas $pn) 'agents'
            if ($null -eq $agents) { continue }
            foreach ($name in (Get-Names $agents)) {
                $model = Get-Field (Get-Field $agents $name) 'model'
                $m = ''
                if ($model -is [string]) { $m = $model }
                if (-not $map.ContainsKey($name)) { $map[$name] = $m }
                elseif ([string]::IsNullOrEmpty($map[$name]) -and -not [string]::IsNullOrEmpty($m)) { $map[$name] = $m }
            }
        }
    }
    return $map
}

function Test-RoutingGroups {
    param($Src)
    $messages = @(); $f = 0; $w = 0
    $known = Get-KnownAgentModels $Src
    $routing = Get-Field $Src 'routing'
    $required = @('Web', 'Net', 'AD', 'Cloud', 'DOM')

    if ($null -eq $routing) {
        $messages += 'FAIL routing missing'; $f++
        return [pscustomobject]@{ Failures = $f; Warnings = $w; Messages = $messages }
    }

    foreach ($group in $required) {
        $g = Get-Field $routing $group
        if ($null -eq $g) { $messages += "FAIL routing group $group missing"; $f++; continue }
        $ids = @($g | ForEach-Object { [string]$_ })
        $models = @()
        foreach ($id in $ids) {
            if (-not $known.ContainsKey($id)) {
                $messages += "FAIL routing group $group references unknown agent $id"; $f++
                continue
            }
            $m = $known[$id]
            if (-not [string]::IsNullOrEmpty($m)) { $models += $m.Trim().ToLowerInvariant() }
        }
        # duplicate model inside a routing group -> warning
        $dupes = @($models | Group-Object | Where-Object { $_.Count -gt 1 })
        foreach ($d in $dupes) { $messages += "WARN routing group $group duplicate model $($d.Name)"; $w++ }
        $distinct = @($models | Sort-Object -Unique).Count
        if ($distinct -lt 4) { $messages += "FAIL routing group $group has fewer than 4 distinct models ($distinct)"; $f++ }
    }
    return [pscustomobject]@{ Failures = $f; Warnings = $w; Messages = $messages }
}

function Clone-Object {
    param($Object)
    return ($Object | ConvertTo-Json -Depth 50 | ConvertFrom-Json)
}

# ============================================================================
# Setup temp copies
# ============================================================================

foreach ($p in @($genScript, $srcRepo, $defRepo, $hakRepo)) {
    if (-not (Test-Path -LiteralPath $p)) { Fail "required file missing: $p" }
}

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('fleet-roster-test-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null

$tmpSrc = Join-Path $tmp 'fleet.json'
$tmpDef = Join-Path $tmp 'opencode.default.jsonc'
$tmpHak = Join-Path $tmp 'opencode.hacker.jsonc'
Copy-Item -LiteralPath $srcRepo -Destination $tmpSrc -Force
Copy-Item -LiteralPath $defRepo -Destination $tmpDef -Force
Copy-Item -LiteralPath $hakRepo -Destination $tmpHak -Force

# ============================================================================
# 1. temp-copy source + configs; -Check passes
# ============================================================================

$r = Invoke-Gen @('-Check', '-Source', $tmpSrc, '-DefaultConfig', $tmpDef, '-HackerConfig', $tmpHak)
if ($r.ExitCode -eq 0 -and $r.Output -match 'ROSTER_OK agents=\d+') {
    Pass 'temp-copy -Check passes (ROSTER_OK)'
} else {
    Fail ("temp-copy -Check failed exit=" + $r.ExitCode + " out=" + ($r.Output.Trim() -replace '\s+', ' '))
}

# ============================================================================
# helpers to mutate a temp config
# ============================================================================

function Find-ModeledId {
    param([string]$ConfigPath)
    $cfg = Read-Jsonc $ConfigPath
    $m = Get-ModeledAgents $cfg
    $ids = @($m.Keys | Sort-Object)
    if ($ids.Count -eq 0) { return $null }
    return $ids[0]
}

function Write-MutatedConfig {
    param([string]$SrcPath, [string]$DstPath, [scriptblock]$Mutate)
    $cfg = Read-Jsonc $SrcPath
    & $Mutate $cfg | Out-Null
    Save-JsonNoBom -Path $DstPath -Content ($cfg | ConvertTo-Json -Depth 50)
}

# ============================================================================
# 2. mutate one model in temp config -> ROSTER_DRIFT field=model, exit 1
# ============================================================================

$mutModel = Join-Path $tmp 'mut-model.default.jsonc'
$idModel = Find-ModeledId $tmpDef
if ([string]::IsNullOrEmpty($idModel)) {
    Fail 'no modeled agent found to mutate model'
} else {
    Write-MutatedConfig -SrcPath $tmpDef -DstPath $mutModel -Mutate ({
        param($cfg)
        $node = Get-Field $cfg 'agent'
        (Get-Field $node $idModel).model = 'opencode/__mutated_model__'
    }.GetNewClosure())
    $r = Invoke-Gen @('-Check', '-Source', $tmpSrc, '-DefaultConfig', $mutModel, '-HackerConfig', $tmpHak)
    $needle = 'ROSTER_DRIFT agent=' + $idModel + ' field=model'
    if ($r.ExitCode -eq 1 -and $r.Output -match [regex]::Escape($needle)) {
        Pass ("mutate one model -> $needle exit 1")
    } else {
        Fail ("mutate one model: exit=" + $r.ExitCode + " out=" + ($r.Output.Trim() -replace '\s+', ' '))
    }
}

# ============================================================================
# 3. remove one agent from temp config -> drift, exit 1
# ============================================================================

$mutRemove = Join-Path $tmp 'mut-remove.default.jsonc'
$idRemove = Find-ModeledId $tmpDef
if ([string]::IsNullOrEmpty($idRemove)) {
    Fail 'no modeled agent found to remove'
} else {
    Write-MutatedConfig -SrcPath $tmpDef -DstPath $mutRemove -Mutate ({
        param($cfg)
        $node = Get-Field $cfg 'agent'
        $node.PSObject.Properties.Remove($idRemove)
    }.GetNewClosure())
    $r = Invoke-Gen @('-Check', '-Source', $tmpSrc, '-DefaultConfig', $mutRemove, '-HackerConfig', $tmpHak)
    $needle = 'ROSTER_DRIFT agent=' + $idRemove
    if ($r.ExitCode -eq 1 -and $r.Output -match [regex]::Escape($needle)) {
        Pass ("remove one agent -> $needle exit 1")
    } else {
        Fail ("remove one agent: exit=" + $r.ExitCode + " out=" + ($r.Output.Trim() -replace '\s+', ' '))
    }
}

# ============================================================================
# 4. -Write produces valid JSON at temp -Out
# ============================================================================

$tmpOut = Join-Path $tmp 'fleet.generated.json'
$r = Invoke-Gen @('-Write', '-Source', $tmpSrc, '-DefaultConfig', $tmpDef, '-HackerConfig', $tmpHak, '-Out', $tmpOut)
if ($r.ExitCode -eq 0 -and (Test-Path -LiteralPath $tmpOut)) {
    try {
        $null = (Get-Content -LiteralPath $tmpOut -Raw | ConvertFrom-Json)
        if ($r.Output -match 'ROSTER_WRITTEN agents=\d+') { Pass '-Write produces valid JSON at temp -Out' }
        else { Fail ('-Write output unexpected: ' + ($r.Output.Trim() -replace '\s+', ' ')) }
    } catch {
        Fail ('-Write produced invalid JSON: ' + $_.Exception.Message)
    }
} else {
    Fail ("-Write failed exit=" + $r.ExitCode + " out=" + ($r.Output.Trim() -replace '\s+', ' '))
}

# ============================================================================
# 5. source covers all modeled agents in both overlays
# ============================================================================

$src = Read-Jsonc $tmpSrc
$defCfg = Read-Jsonc $tmpDef
$hakCfg = Read-Jsonc $tmpHak

$defModeled = Get-ModeledAgents $defCfg
$hakModeled = Get-ModeledAgents $hakCfg
$srcDef = Get-PersonaAgents $src 'default'
$srcHak = Get-PersonaAgents $src 'hacker'

$coverOk = $true
foreach ($id in @($defModeled.Keys)) {
    if (-not $srcDef.ContainsKey($id)) { Fail "source missing modeled agent (default): $id"; $coverOk = $false }
    elseif ([string]::IsNullOrWhiteSpace([string](Get-Field $srcDef[$id] 'model'))) { Fail "source agent missing model (default): $id"; $coverOk = $false }
}
foreach ($id in @($hakModeled.Keys)) {
    if (-not $srcHak.ContainsKey($id)) { Fail "source missing modeled agent (hacker): $id"; $coverOk = $false }
    elseif ([string]::IsNullOrWhiteSpace([string](Get-Field $srcHak[$id] 'model'))) { Fail "source agent missing model (hacker): $id"; $coverOk = $false }
}
$defTotal = @($defModeled.Keys).Count; $hakTotal = @($hakModeled.Keys).Count
if ($coverOk) { Pass ("source covers all modeled agents in both overlays (default=$defTotal hacker=$hakTotal)") }

# source has no job log / status fields
$srcNames = @((Get-Names $src) + (Get-Names (Get-Field $src 'personas')))
$badTop = @($srcNames | Where-Object { $_ -in @('jobs', 'status', 'progress') })
if ($badTop.Count -gt 0) { Fail ("source contains job/status fields: " + ($badTop -join ',')) } else { Pass 'source is a roster (no jobs/status/progress)' }

# ============================================================================
# 6-8. routing validation
# ============================================================================

$res = Test-RoutingGroups $src
foreach ($m in $res.Messages) { Write-Output $m }
if ($res.Failures -eq 0) { Pass 'routing groups reference known agents; >=4 distinct models; duplicates warned' } else { $script:failures += $res.Failures }
$script:warnings += $res.Warnings

# synthetic: duplicate model inside a routing group -> warning (not failure)
$synthDup = Clone-Object $src
$webArr = @($synthDup.routing.Web | ForEach-Object { [string]$_ })
$synthDup.routing.Web = @($webArr + $webArr[0])
$rd = Test-RoutingGroups $synthDup
$dupWarn = @($rd.Messages | Where-Object { $_ -match '^WARN routing group Web duplicate model' }).Count
if ($rd.Failures -eq 0 -and $dupWarn -ge 1) { Pass 'duplicate model inside routing group is a warning' }
else { Fail ("duplicate model inside routing group not warned-only: failures=" + $rd.Failures + " warnings=" + $rd.Warnings + " msgs=" + ($rd.Messages -join '|')) }

# synthetic: group with fewer than 4 distinct models -> failure
$synthFew = Clone-Object $src
$synthFew.routing.Web = @('web-app', 'seaglass-ops', 'tinsel-alpha-ops')
$rf = Test-RoutingGroups $synthFew
$fewFail = @($rf.Messages | Where-Object { $_ -match 'fewer than 4 distinct models' }).Count
if ($rf.Failures -ge 1 -and $fewFail -ge 1) { Pass 'group with fewer than 4 distinct models is a failure' }
else { Fail ("fewer than 4 distinct models not failed: failures=" + $rf.Failures + " msgs=" + ($rf.Messages -join '|')) }

# ============================================================================
# result
# ============================================================================

if ($script:failures -eq 0) {
    Write-Output "RESULT PASS failures=0"
    exit 0
} else {
    Write-Output ("RESULT FAIL failures=" + $script:failures)
    exit 1
}
