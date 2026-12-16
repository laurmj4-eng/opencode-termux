#requires -Version 5.1
<#
.SYNOPSIS
    Canonical fleet roster generator + drift checker (P1.5).
.DESCRIPTION
    persona/fleet.json is the single-source roster. Overlays
    (opencode.default.jsonc / opencode.hacker.jsonc / opencode.vpn.jsonc) are
    parsed as JSONC (comments stripped outside strings, PowerShell 5.1
    compatible) and compared against the roster on model, prompt, mode,
    description.

    -Check : compare source vs each overlay.
             prints ROSTER_OK agents=<n>  (exit 0)
             or    ROSTER_DRIFT agent=<id> field=<field> source=<v> config=<v> (exit 1)
    -Write : write canonical sorted JSON to -Out (default persona/fleet.generated.json)
             prints ROSTER_WRITTEN agents=<n>

    Never modifies the overlays. No external modules.
.PARAMETER Check
    Compare source vs overlays.
.PARAMETER Write
    Emit canonical sorted JSON roster.
.PARAMETER Source
    Path to source roster JSON. Default: <root>/persona/fleet.json
.PARAMETER DefaultConfig
    Path to default overlay JSONC. Default: <root>/persona/opencode.default.jsonc
.PARAMETER HackerConfig
    Path to hacker overlay JSONC. Default: <root>/persona/opencode.hacker.jsonc
.PARAMETER VpnConfig
    Path to vpn overlay JSONC. Default: <root>/persona/opencode.vpn.jsonc
.PARAMETER Out
    Output path for -Write. Default: <root>/persona/fleet.generated.json
#>
[CmdletBinding()]
param(
    [switch]$Check,
    [switch]$Write,
    [string]$Source,
    [string]$DefaultConfig,
    [string]$HackerConfig,
    [string]$VpnConfig,
    [string]$Out
)

$ErrorActionPreference = 'Stop'

$scriptRoot = $PSScriptRoot
if ([string]::IsNullOrEmpty($scriptRoot)) {
    $scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
}
$repoRoot = Split-Path -Parent $scriptRoot

if ([string]::IsNullOrWhiteSpace($Source))        { $Source        = Join-Path $repoRoot 'persona\fleet.json' }
if ([string]::IsNullOrWhiteSpace($DefaultConfig)) { $DefaultConfig = Join-Path $repoRoot 'persona\opencode.default.jsonc' }
if ([string]::IsNullOrWhiteSpace($HackerConfig))  { $HackerConfig  = Join-Path $repoRoot 'persona\opencode.hacker.jsonc' }
if ([string]::IsNullOrWhiteSpace($VpnConfig))     { $VpnConfig     = Join-Path $repoRoot 'persona\opencode.vpn.jsonc' }
if ([string]::IsNullOrWhiteSpace($Out))           { $Out           = Join-Path $repoRoot 'persona\fleet.generated.json' }

$script:CompareFields = @('model', 'prompt', 'mode', 'description')

# ----------------------------------------------------------------------------
# JSONC parsing (PowerShell 5.1 safe)
# ----------------------------------------------------------------------------

function Remove-JsoncComments {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $sb = New-Object System.Text.StringBuilder
    $len = $Text.Length
    $i = 0
    $inString = $false
    $escape = $false
    while ($i -lt $len) {
        $c = $Text[$i]
        if ($inString) {
            [void]$sb.Append($c)
            if ($escape) { $escape = $false }
            elseif ($c -eq '\') { $escape = $true }
            elseif ($c -eq '"') { $inString = $false }
            $i++
            continue
        }
        if ($c -eq '"') { $inString = $true; [void]$sb.Append($c); $i++; continue }
        if ($c -eq '/' -and ($i + 1) -lt $len) {
            $n = $Text[$i + 1]
            if ($n -eq '/') {
                $i += 2
                while ($i -lt $len -and $Text[$i] -ne "`n" -and $Text[$i] -ne "`r") { $i++ }
                continue
            }
            if ($n -eq '*') {
                $i += 2
                while (($i + 1) -lt $len -and -not ($Text[$i] -eq '*' -and $Text[$i + 1] -eq '/')) { $i++ }
                $i += 2
                if ($i -gt $len) { $i = $len }
                continue
            }
        }
        [void]$sb.Append($c)
        $i++
    }
    return $sb.ToString()
}

function Remove-TrailingCommas {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $sb = New-Object System.Text.StringBuilder
    $len = $Text.Length
    $i = 0
    $inString = $false
    $escape = $false
    while ($i -lt $len) {
        $c = $Text[$i]
        if ($inString) {
            [void]$sb.Append($c)
            if ($escape) { $escape = $false }
            elseif ($c -eq '\') { $escape = $true }
            elseif ($c -eq '"') { $inString = $false }
            $i++
            continue
        }
        if ($c -eq '"') { $inString = $true; [void]$sb.Append($c); $i++; continue }
        if ($c -eq ',') {
            $j = $i + 1
            while ($j -lt $len -and [char]::IsWhiteSpace($Text[$j])) { $j++ }
            if ($j -lt $len -and ($Text[$j] -eq '}' -or $Text[$j] -eq ']')) { $i++; continue }
        }
        [void]$sb.Append($c)
        $i++
    }
    return $sb.ToString()
}

function Read-JsoncFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "file not found: $Path" }
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $clean = Remove-TrailingCommas (Remove-JsoncComments $text)
    return ($clean | ConvertFrom-Json)
}

function Read-JsonFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "file not found: $Path" }
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    return ($text | ConvertFrom-Json)
}

# ----------------------------------------------------------------------------
# Field helpers
# ----------------------------------------------------------------------------

function Get-Field {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $null
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Has-Field {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $false }
    if ($Object -is [System.Collections.IDictionary]) { return $Object.Contains($Name) }
    return ($null -ne $Object.PSObject.Properties[$Name])
}

function ConvertTo-StringSafe {
    param($Value)
    if ($null -eq $Value) { return '' }
    return ([string]$Value).Trim()
}

function ConvertTo-PromptPath {
    param([string]$Raw)
    if ([string]::IsNullOrWhiteSpace($Raw)) { return '' }
    $v = $Raw.Trim()
    if ($v.StartsWith('{file:') -and $v.EndsWith('}')) {
        $inner = $v.Substring(6, $v.Length - 7)
        $v = $inner.Trim()
    }
    $v = $v -replace '\\', '/'
    while ($v.StartsWith('./')) { $v = $v.Substring(2) }
    $v = $v.TrimStart('/')
    $lower = $v.ToLowerInvariant()
    $anchors = @('persona/', 'agent/')
    foreach ($a in $anchors) {
        $idx = $lower.IndexOf($a)
        if ($idx -ge 0) { $v = $v.Substring($idx); $lower = $v.ToLowerInvariant(); break }
    }
    return $v.TrimEnd('/')
}

function Normalize-CompareValue {
    param([string]$Field, [string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return '' }
    if ($Field -eq 'prompt') { return (ConvertTo-PromptPath $Value).ToLowerInvariant() }
    return $Value.Trim().ToLowerInvariant()
}

# ----------------------------------------------------------------------------
# Agent enumeration
# ----------------------------------------------------------------------------

function Get-ModeledAgents {
    param($Config)
    $result = @{}
    if ($null -eq $Config) { return $result }
    $agentNode = Get-Field $Config 'agent'
    if ($null -eq $agentNode) { $agentNode = Get-Field $Config 'agents' }
    if ($null -eq $agentNode) { return $result }
    $names = @()
    if ($agentNode -is [System.Collections.IDictionary]) { $names = @($agentNode.Keys) }
    else { $names = @($agentNode.PSObject.Properties.Name) }
    foreach ($name in $names) {
        $a = Get-Field $agentNode $name
        if ($null -eq $a) { continue }
        $model = Get-Field $a 'model'
        if ($model -is [string] -and -not [string]::IsNullOrWhiteSpace($model)) {
            $result[[string]$name] = $a
        }
    }
    return $result
}

function Get-PersonaAgents {
    param($Source, [string]$Persona)
    $result = @{}
    $personas = Get-Field $Source 'personas'
    if ($null -eq $personas) { return $result }
    $node = Get-Field $personas $Persona
    if ($null -eq $node) { return $result }
    $agents = Get-Field $node 'agents'
    if ($null -eq $agents) { return $result }
    $names = @()
    if ($agents -is [System.Collections.IDictionary]) { $names = @($agents.Keys) }
    else { $names = @($agents.PSObject.Properties.Name) }
    foreach ($name in $names) {
        $a = Get-Field $agents $name
        if ($null -ne $a) { $result[[string]$name] = $a }
    }
    return $result
}

function Get-AgentCount {
    param($Source)
    $n = 0
    $personas = Get-Field $Source 'personas'
    if ($null -eq $personas) { return 0 }
    $personaNames = @()
    if ($personas -is [System.Collections.IDictionary]) { $personaNames = @($personas.Keys) }
    else { $personaNames = @($personas.PSObject.Properties.Name) }
    foreach ($pn in $personaNames) {
        $agents = Get-Field (Get-Field $personas $pn) 'agents'
        if ($null -eq $agents) { continue }
        if ($agents -is [System.Collections.IDictionary]) { $n += @($agents.Keys).Count }
        else { $n += @($agents.PSObject.Properties.Name).Count }
    }
    return $n
}

# ----------------------------------------------------------------------------
# Canonical JSON serialization (sorted keys, UTF-8 no BOM)
# ----------------------------------------------------------------------------

function ConvertTo-JsonString {
    param([string]$Value)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    foreach ($c in $Value.ToCharArray()) {
        $code = [int]$c
        if ($c -eq '"') { [void]$sb.Append('\"') }
        elseif ($c -eq '\') { [void]$sb.Append('\\') }
        elseif ($c -eq "`b") { [void]$sb.Append('\b') }
        elseif ($c -eq "`f") { [void]$sb.Append('\f') }
        elseif ($c -eq "`n") { [void]$sb.Append('\n') }
        elseif ($c -eq "`r") { [void]$sb.Append('\r') }
        elseif ($c -eq "`t") { [void]$sb.Append('\t') }
        elseif ($code -lt 0x20) { [void]$sb.Append(('\u{0:x4}' -f $code)) }
        else { [void]$sb.Append($c) }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Write-Canonical {
    param([System.Text.StringBuilder]$Sb, $Value, [int]$Depth)
    $indent = '  ' * $Depth
    $childIndent = '  ' * ($Depth + 1)

    if ($null -eq $Value) { [void]$Sb.Append('null'); return }
    if ($Value -is [bool]) { if ($Value) { [void]$Sb.Append('true') } else { [void]$Sb.Append('false') }; return }
    if ($Value -is [string]) { [void]$Sb.Append((ConvertTo-JsonString $Value)); return }

    if ($Value -is [int] -or $Value -is [long] -or $Value -is [int16] -or $Value -is [byte] -or $Value -is [uint32] -or $Value -is [uint64]) {
        [void]$Sb.Append(([string]$Value.ToString([System.Globalization.CultureInfo]::InvariantCulture)))
        return
    }
    if ($Value -is [double] -or $Value -is [single] -or $Value -is [decimal]) {
        $num = [string]$Value.ToString('R', [System.Globalization.CultureInfo]::InvariantCulture)
        if ($num -eq '') { $num = '0' }
        [void]$Sb.Append($num)
        return
    }

    if ($Value -is [System.Collections.IDictionary]) {
        $names = @($Value.Keys | ForEach-Object { [string]$_ } | Sort-Object)
        if ($names.Count -eq 0) { [void]$Sb.Append('{}'); return }
        [void]$Sb.Append('{')
        [void]$Sb.Append("`n")
        for ($k = 0; $k -lt $names.Count; $k++) {
            $name = $names[$k]
            [void]$Sb.Append($childIndent)
            [void]$Sb.Append((ConvertTo-JsonString $name))
            [void]$Sb.Append(': ')
            Write-Canonical -Sb $Sb -Value $Value[$name] -Depth ($Depth + 1)
            if ($k -lt ($names.Count - 1)) { [void]$Sb.Append(',') }
            [void]$Sb.Append("`n")
        }
        [void]$Sb.Append($indent)
        [void]$Sb.Append('}')
        return
    }

    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $names = @($Value.PSObject.Properties.Name | ForEach-Object { [string]$_ } | Sort-Object)
        if ($names.Count -eq 0) { [void]$Sb.Append('{}'); return }
        [void]$Sb.Append('{')
        [void]$Sb.Append("`n")
        for ($k = 0; $k -lt $names.Count; $k++) {
            $name = $names[$k]
            [void]$Sb.Append($childIndent)
            [void]$Sb.Append((ConvertTo-JsonString $name))
            [void]$Sb.Append(': ')
            Write-Canonical -Sb $Sb -Value ($Value.PSObject.Properties[$name].Value) -Depth ($Depth + 1)
            if ($k -lt ($names.Count - 1)) { [void]$Sb.Append(',') }
            [void]$Sb.Append("`n")
        }
        [void]$Sb.Append($indent)
        [void]$Sb.Append('}')
        return
    }

    if ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string])) {
        $items = @($Value)
        if ($items.Count -eq 0) { [void]$Sb.Append('[]'); return }
        [void]$Sb.Append('[')
        [void]$Sb.Append("`n")
        for ($k = 0; $k -lt $items.Count; $k++) {
            [void]$Sb.Append($childIndent)
            Write-Canonical -Sb $Sb -Value $items[$k] -Depth ($Depth + 1)
            if ($k -lt ($items.Count - 1)) { [void]$Sb.Append(',') }
            [void]$Sb.Append("`n")
        }
        [void]$Sb.Append($indent)
        [void]$Sb.Append(']')
        return
    }

    # Fallback: stringify scalar
    [void]$Sb.Append((ConvertTo-JsonString ([string]$Value)))
}

function ConvertTo-CanonicalJson {
    param($Value)
    $sb = New-Object System.Text.StringBuilder
    Write-Canonical -Sb $sb -Value $Value -Depth 0
    [void]$sb.Append("`n")
    return $sb.ToString()
}

# ----------------------------------------------------------------------------
# Drift comparison
# ----------------------------------------------------------------------------

function Write-Drift {
    param([string]$Agent, [string]$Field, [string]$SourceVal, [string]$ConfigVal)
    Write-Output ("ROSTER_DRIFT agent={0} field={1} source={2} config={3}" -f $Agent, $Field, $SourceVal, $ConfigVal)
}

function Compare-Agent {
    param([string]$AgentId, $SourceAgent, $ConfigAgent, [string]$Persona)

    # field presence checks
    foreach ($f in $script:CompareFields) {
        $srcHas = Has-Field $SourceAgent $f
        $cfgHas = Has-Field $ConfigAgent $f
        $srcRaw = ConvertTo-StringSafe (Get-Field $SourceAgent $f)
        $cfgRaw = ConvertTo-StringSafe (Get-Field $ConfigAgent $f)

        if ($f -eq 'mode' -or $f -eq 'description') {
            # compare only when at least one side carries the field
            if (-not $srcHas -and -not $cfgHas) { continue }
        }

        $srcNorm = Normalize-CompareValue $f $srcRaw
        $cfgNorm = Normalize-CompareValue $f $cfgRaw

        if ($srcNorm -ne $cfgNorm) {
            $printSrc = $srcRaw
            $printCfg = $cfgRaw
            if ($f -eq 'prompt') {
                $printSrc = ConvertTo-PromptPath $srcRaw
                $printCfg = ConvertTo-PromptPath $cfgRaw
            }
            Write-Drift -Agent $AgentId -Field $f -SourceVal $printSrc -ConfigVal $printCfg
            $script:DriftCount++
        }
    }
}

function Invoke-Check {
    param([string]$SourcePath, [string]$DefaultPath, [string]$HackerPath, [string]$VpnPath)

    $src = Read-JsonFile -Path $SourcePath
    $script:DriftCount = 0
    $agentTotal = Get-AgentCount $src

    $map = @{
        default = @{ config = (Read-JsoncFile -Path $DefaultPath); sourcePersona = 'default' }
        hacker  = @{ config = (Read-JsoncFile -Path $HackerPath);  sourcePersona = 'hacker' }
        vpn     = @{ config = (Read-JsoncFile -Path $VpnPath);     sourcePersona = 'vpn' }
    }

    foreach ($persona in @('default', 'hacker', 'vpn')) {
        $sourceAgents = Get-PersonaAgents $src $persona
        $cfgAgents = Get-ModeledAgents $map[$persona].config

        # source entries missing from config (removed) or mismatched
        foreach ($id in @($sourceAgents.Keys | Sort-Object)) {
            $srcAgent = $sourceAgents[$id]
            # a source agent that is not modeled in source? still require config match for modeled ones
            $srcModel = Get-Field $srcAgent 'model'
            $srcModeled = ($srcModel -is [string]) -and (-not [string]::IsNullOrWhiteSpace($srcModel))
            if (-not $srcModeled) { continue }

            if (-not $cfgAgents.ContainsKey($id)) {
                Write-Drift -Agent $id -Field 'agent' -SourceVal $id -ConfigVal ''
                $script:DriftCount++
                continue
            }
            Compare-Agent -AgentId $id -SourceAgent $srcAgent -ConfigAgent $cfgAgents[$id] -Persona $persona
        }

        # modeled config agents not present in source
        foreach ($id in @($cfgAgents.Keys | Sort-Object)) {
            if (-not $sourceAgents.ContainsKey($id)) {
                Write-Drift -Agent $id -Field 'agent' -SourceVal '' -ConfigVal $id
                $script:DriftCount++
            }
        }
    }

    if ($script:DriftCount -eq 0) {
        Write-Output ("ROSTER_OK agents={0}" -f $agentTotal)
    }
}

# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------

$doCheck = $Check.IsPresent
$doWrite = $Write.IsPresent
if (-not $doCheck -and -not $doWrite) { $doCheck = $true }

$exitCode = 0

if ($doWrite) {
    $src = Read-JsonFile -Path $Source
    $canonical = ConvertTo-CanonicalJson $src
    $outDir = Split-Path -Parent $Out
    if (-not [string]::IsNullOrEmpty($outDir) -and -not (Test-Path -LiteralPath $outDir)) {
        New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($Out, $canonical, (New-Object System.Text.UTF8Encoding($false)))
    $agentTotal = Get-AgentCount $src
    Write-Output ("ROSTER_WRITTEN agents={0}" -f $agentTotal)
}

if ($doCheck) {
    $script:DriftCount = 0
    Invoke-Check -SourcePath $Source -DefaultPath $DefaultConfig -HackerPath $HackerConfig -VpnPath $VpnConfig
    if ($script:DriftCount -ne 0) { $exitCode = 1 }
}

exit $exitCode
