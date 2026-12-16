[CmdletBinding()]
param(
    [switch]$Validate,
    [switch]$Ready,
    [switch]$State,

    [string]$Plan = '',
    [string]$StateFile = '',
    [string]$Node = '',
    [string]$Status = '',
    [string]$Artifacts = '',

    [switch]$Json,
    [switch]$EmitEvent,
    [string]$Dir = '',
    [int]$StaleMinutes = 30,
    [switch]$RecoverStale
)

$ErrorActionPreference = 'Stop'
$invariant = [System.Globalization.CultureInfo]::InvariantCulture

function Fail([string]$reason, [string]$detail) {
    if ($detail) {
        Write-Output ("PLAN_INVALID reason=" + $reason + " detail=" + $detail)
    } else {
        Write-Output ("PLAN_INVALID reason=" + $reason)
    }
    exit 2
}

function FailState([string]$msg) {
    [Console]::Error.WriteLine('fleet-plan: ' + $msg)
    exit 2
}

# Resolve plan path
if (-not $Plan) { FailState 'missing -Plan' }
$planPath = [IO.Path]::GetFullPath($Plan)
if (-not (Test-Path -LiteralPath $planPath)) { FailState ("plan not found: " + $planPath) }
$defaultStateFile = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet/plan-state.json'

# Parse plan
$planObj = $null
try {
    $raw = [IO.File]::ReadAllText($planPath)
    $planObj = $raw | ConvertFrom-Json
} catch {
    Fail 'schema' 'json-parse-error'
}

# Basic schema validation
if ($null -eq $planObj) { Fail 'schema' 'not-an-object' }
$planProps = @($planObj.PSObject.Properties.Name)
foreach ($f in @('plan_id','version','quorum','nodes')) {
    if ($planProps -notcontains $f) { Fail 'schema' ("missing-" + $f) }
}
if ([string]::IsNullOrWhiteSpace([string]$planObj.plan_id)) { Fail 'schema' 'empty-plan_id' }
if ($planObj.version -isnot [int] -and $planObj.version -isnot [long] -and $planObj.version -isnot [double]) { Fail 'schema' 'version-not-int' }
if ([double]$planObj.version -lt 1) { Fail 'schema' 'version-invalid' }
if ($planObj.quorum -isnot [int] -and $planObj.quorum -isnot [long] -and $planObj.quorum -isnot [double]) { Fail 'schema' 'quorum-not-int' }
$q = [int]$planObj.quorum
if ($q -lt 1) { Fail 'quorum' 'quorum-less-than-1' }

$nodes = @($planObj.nodes)
if ($null -eq $planObj.nodes) { Fail 'schema' 'nodes-null' }
if ($nodes.Count -lt 1) { Fail 'schema' 'nodes-empty' }

# Validate each node schema
foreach ($n in $nodes) {
    if ($null -eq $n) { Fail 'schema' 'node-null' }
    $np = @($n.PSObject.Properties.Name)
    foreach ($f in @('id','worker','model','depends_on','inputs','outputs','acceptance','budget')) {
        if ($np -notcontains $f) { Fail 'schema' ("node-missing-" + $f) }
    }
    if ([string]::IsNullOrWhiteSpace([string]$n.id)) { Fail 'schema' 'empty-node-id' }
    if ([string]::IsNullOrWhiteSpace([string]$n.worker)) { Fail 'schema' 'empty-worker' }
    if ([string]::IsNullOrWhiteSpace([string]$n.model)) { Fail 'schema' 'empty-model' }
    if ([string]::IsNullOrWhiteSpace([string]$n.acceptance)) { Fail 'schema' 'empty-acceptance' }
    if ($n.depends_on -is [string]) { Fail 'schema' 'depends_on-not-array' }
    if ($n.inputs -is [string]) { Fail 'schema' 'inputs-not-array' }
    if ($n.outputs -is [string]) { Fail 'schema' 'outputs-not-array' }
    $deps = @($n.depends_on)
    $ins = @($n.inputs)
    $outs = @($n.outputs)
    foreach ($d in $deps) { if ([string]::IsNullOrWhiteSpace([string]$d)) { Fail 'schema' 'empty-dep' } }
    foreach ($i in $ins) { if ([string]::IsNullOrWhiteSpace([string]$i)) { Fail 'schema' 'empty-input' } }
    foreach ($o in $outs) { if ([string]::IsNullOrWhiteSpace([string]$o)) { Fail 'schema' 'empty-output' } }
    if ($null -eq $n.budget) { Fail 'schema' 'budget-null' }
    $bp = @($n.budget.PSObject.Properties.Name)
    foreach ($f in @('max_attempts','max_fallbacks')) {
        if ($bp -notcontains $f) { Fail 'schema' ("budget-missing-" + $f) }
    }
    if ($n.budget.max_attempts -isnot [int] -and $n.budget.max_attempts -isnot [long] -and $n.budget.max_attempts -isnot [double]) { Fail 'schema' 'max_attempts-not-int' }
    if ($n.budget.max_fallbacks -isnot [int] -and $n.budget.max_fallbacks -isnot [long] -and $n.budget.max_fallbacks -isnot [double]) { Fail 'schema' 'max_fallbacks-not-int' }
    if ([int]$n.budget.max_attempts -lt 1) { Fail 'schema' 'max_attempts-invalid' }
    if ([int]$n.budget.max_fallbacks -lt 0) { Fail 'schema' 'max_fallbacks-invalid' }
}

# Unique node ids
$ids = @($nodes | ForEach-Object { [string]$_.id })
$dupIds = @($ids | Group-Object | Where-Object { $_.Count -gt 1 } | Select-Object -ExpandProperty Name)
if ($dupIds.Count -gt 0) { Fail 'duplicate-node' ("duplicate-id=" + ($dupIds -join ',')) }

# Valid dependency references
$idSet = @{}
foreach ($id in $ids) { $idSet[$id] = $true }
foreach ($n in $nodes) {
    foreach ($d in @($n.depends_on)) {
        if (-not $idSet.Contains([string]$d)) { Fail 'unknown-dep' ("node=" + $n.id + " dep=" + $d) }
    }
}

# Cycle detection (DFS)
$adj = @{}
foreach ($n in $nodes) { $adj[[string]$n.id] = @($n.depends_on | ForEach-Object { [string]$_ }) }
$script:cycleFound = $false
$color = @{}
foreach ($id in $ids) { $color[$id] = 0 }
function Dfs-Visit([string]$id) {
    if ($script:cycleFound) { return }
    if ($color[$id] -eq 1) { $script:cycleFound = $true; return }
    if ($color[$id] -eq 2) { return }
    $color[$id] = 1
    foreach ($dep in $adj[$id]) {
        Dfs-Visit $dep
        if ($script:cycleFound) { return }
    }
    $color[$id] = 2
}
foreach ($id in $ids) {
    if ($color[$id] -eq 0) { Dfs-Visit $id }
    if ($script:cycleFound) { break }
}
if ($script:cycleFound) { Fail 'cycle' 'cycle-detected' }

# Ancestors for model-diversity ready-set check
function Collect-Ancestors([string]$id, [hashtable]$visited) {
    foreach ($dep in $adj[$id]) {
        if (-not $visited.Contains($dep)) {
            $visited[$dep] = $true
            Collect-Ancestors $dep $visited
        }
    }
}
$ancestors = @{}
foreach ($id in $ids) {
    $v = @{}
    Collect-Ancestors $id $v
    $ancestors[$id] = $v
}

# Model diversity: no duplicate model inside any dependency-ready set.
# Two nodes are in the same ready set if neither is an ancestor of the other.
$modelByNode = @{}
foreach ($n in $nodes) { $modelByNode[[string]$n.id] = [string]$n.model }
for ($i = 0; $i -lt $ids.Count; $i++) {
    for ($j = $i + 1; $j -lt $ids.Count; $j++) {
        $a = $ids[$i]; $b = $ids[$j]
        $aAncB = $ancestors[$b].Contains($a)
        $bAncA = $ancestors[$a].Contains($b)
        if (-not $aAncB -and -not $bAncA) {
            # same ready set
            if ($modelByNode[$a] -eq $modelByNode[$b]) {
                Fail 'model-diversity' ("ready-set-duplicate-model=" + $modelByNode[$a] + " nodes=" + $a + "," + $b)
            }
        }
    }
}

# Distinct models >= quorum
$distinctModels = @($modelByNode.Values | Select-Object -Unique)
if ($distinctModels.Count -lt $q) { Fail 'quorum' ("distinct-models=" + $distinctModels.Count + " quorum=" + $q) }

# If Validate mode
if ($Validate) {
    Write-Output ("PLAN_VALID plan=" + $planObj.plan_id + " nodes=" + $nodes.Count + " models=" + $distinctModels.Count)
    exit 0
}

# State file helpers
function Read-State([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $raw = [IO.File]::ReadAllText($path)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return ($raw | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Write-StateFile([string]$path, $stateObj) {
    $parent = Split-Path -Parent $path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $tmpPath = $path + '.tmp'
    $jsonText = $stateObj | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($tmpPath, $jsonText, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmpPath -Destination $path -Force
}

# -State mode
if ($State) {
    if ([string]::IsNullOrWhiteSpace($Node)) { FailState 'missing -Node' }
    if ([string]::IsNullOrWhiteSpace($Status)) { FailState 'missing -Status' }
    $allowedStatus = @('queued','running','done','failed','blocked')
    if ($allowedStatus -notcontains $Status) { FailState ("invalid status: " + $Status) }
    # validate node exists in plan
    if ($ids -notcontains $Node) { FailState ("unknown node: " + $Node) }
    # validate artifacts if done
    $artList = @()
    if ($Artifacts) {
        foreach ($p in ($Artifacts -split ',')) {
            $t = $p.Trim()
            if ($t) { $artList += $t }
        }
    }
    if ($Status -eq 'done') {
        foreach ($a in $artList) {
            $full = $a
            if (-not [IO.Path]::IsPathRooted($full)) { $full = Join-Path (Get-Location) $full }
            if (-not (Test-Path -LiteralPath $full)) { FailState ("artifact not found: " + $a) }
        }
    }
    if (-not $StateFile) { $StateFile = $defaultStateFile }
    $statePath = [IO.Path]::GetFullPath($StateFile)
    $parent = Split-Path -Parent $statePath
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $stateObj = Read-State $statePath
    if ($null -eq $stateObj) {
        $stateObj = [ordered]@{}
        $stateObj['plan_id'] = [string]$planObj.plan_id
        $stateObj['nodes'] = [ordered]@{}
    } elseif ($stateObj -is [System.Management.Automation.PSCustomObject]) {
        $conv = [ordered]@{}
        foreach ($p in $stateObj.PSObject.Properties) { $conv[$p.Name] = $p.Value }
        if (-not $conv.Contains('nodes')) { $conv['nodes'] = [ordered]@{} }
        if ($null -eq $conv['nodes']) { $conv['nodes'] = [ordered]@{} }
        elseif ($conv['nodes'] -is [System.Management.Automation.PSCustomObject]) {
            $nconv = [ordered]@{}
            foreach ($p in $conv['nodes'].PSObject.Properties) { $nconv[$p.Name] = $p.Value }
            $conv['nodes'] = $nconv
        }
        if (-not $conv.Contains('plan_id')) { $conv['plan_id'] = [string]$planObj.plan_id }
        $stateObj = $conv
    }
    if (-not ($stateObj -is [System.Collections.IDictionary])) {
        # fallback: wrap
        $w = [ordered]@{}
        $w['plan_id'] = [string]$planObj.plan_id
        $w['nodes'] = [ordered]@{}
        $stateObj = $w
    }
    if (-not $stateObj.Contains('nodes')) {
        $stateObj['nodes'] = [ordered]@{}
    }
    if ($null -eq $stateObj['nodes']) { $stateObj['nodes'] = [ordered]@{} }
    # ensure nodes is hashtable-like; convert if needed
    $nodesObj = $stateObj.nodes
    if ($nodesObj -is [System.Management.Automation.PSCustomObject]) {
        $ordered = [ordered]@{}
        foreach ($p in $nodesObj.PSObject.Properties) { $ordered[$p.Name] = $p.Value }
        $nodesObj = $ordered
    }
    $existingEntry = $null
    if ($nodesObj -is [System.Collections.IDictionary]) {
        if ($nodesObj.Contains($Node)) { $existingEntry = $nodesObj[$Node] }
    } elseif ($nodesObj.PSObject -and $nodesObj.PSObject.Properties.Name -contains $Node) {
        $existingEntry = $nodesObj.$Node
    }
    $oldStatus = if ($existingEntry) { [string]$existingEntry.status } else { '' }
    $allowedTransitions = @{
        ''        = @('queued', 'running', 'done', 'failed', 'blocked')
        'queued'  = @('queued', 'running', 'failed', 'blocked')
        'running' = @('running', 'done', 'failed', 'blocked')
        'done'    = @('done')
        'failed'  = @('failed', 'queued')
        'blocked' = @('blocked', 'queued')
    }
    if ($oldStatus -and -not ($allowedTransitions[$oldStatus] -contains $Status)) {
        FailState ("invalid transition " + $oldStatus + " -> " + $Status)
    }
    $now = [DateTime]::UtcNow.ToString('o', $invariant)
    $nodeEntry = [ordered]@{ status = $Status; updated_at = $now }
    if ($artList.Count -gt 0) { $nodeEntry['artifacts'] = @($artList) }
    elseif ($existingEntry -and $existingEntry.PSObject.Properties.Name -contains 'artifacts') {
        $nodeEntry['artifacts'] = @($existingEntry.artifacts)
    }
    $nodesObj[$Node] = $nodeEntry
    $stateObj['nodes'] = $nodesObj
    if (-not $stateObj.Contains('plan_id') -or [string]::IsNullOrWhiteSpace([string]$stateObj['plan_id'])) {
        $stateObj['plan_id'] = [string]$planObj.plan_id
    }
    Write-StateFile $statePath $stateObj
    Write-Output ("STATE_UPDATED node=" + $Node + " status=" + $Status)
    exit 0
}

# -Ready mode (default if neither Validate nor State)
if (-not $Validate -and -not $State) {
    # treat as Ready
    $Ready = $true
}

if ($Ready) {
    $stateObj = $null
    $sp = ''
    if ($StateFile) {
        $sp = [IO.Path]::GetFullPath($StateFile)
        $stateObj = Read-State $sp
    } elseif (Test-Path -LiteralPath $defaultStateFile) {
        $candidate = Read-State $defaultStateFile
        if ($candidate -and [string]$candidate.plan_id -eq [string]$planObj.plan_id) {
            $sp = $defaultStateFile
            $stateObj = $candidate
        }
    }
    # helper to get node status
    function Get-NodeStatus($id) {
        if ($null -eq $stateObj) { return $null }
        $nodesObj = $stateObj.nodes
        if ($null -eq $nodesObj) { return $null }
        if ($nodesObj -is [System.Collections.IDictionary]) {
            if ($nodesObj.Contains($id)) { return [string]$nodesObj[$id].status }
            return $null
        }
        $props = @($nodesObj.PSObject.Properties.Name)
        if ($props -contains $id) { return [string]$nodesObj.$id.status }
        return $null
    }
    function Get-NodeArtifacts($id) {
        if ($null -eq $stateObj) { return @() }
        $nodesObj = $stateObj.nodes
        if ($null -eq $nodesObj) { return @() }
        $entry = $null
        if ($nodesObj -is [System.Collections.IDictionary]) {
            if ($nodesObj.Contains($id)) { $entry = $nodesObj[$id] }
        } else {
            $props = @($nodesObj.PSObject.Properties.Name)
            if ($props -contains $id) { $entry = $nodesObj.$id }
        }
        if ($null -eq $entry) { return @() }
        if ($entry.PSObject.Properties.Name -contains 'artifacts') { return @($entry.artifacts) }
        return @()
    }
    function Get-NodeEntry($id) {
        if ($null -eq $stateObj) { return $null }
        $nodesObj = $stateObj.nodes
        if ($null -eq $nodesObj) { return $null }
        if ($nodesObj -is [System.Collections.IDictionary]) {
            if ($nodesObj.Contains($id)) { return $nodesObj[$id] }
            return $null
        }
        $props = @($nodesObj.PSObject.Properties.Name)
        if ($props -contains $id) { return $nodesObj.$id }
        return $null
    }

    if ($RecoverStale -and $stateObj -and $sp) {
        $changed = $false
        $nowText = [DateTime]::UtcNow.ToString('o', $invariant)
        $cutoff = [DateTime]::UtcNow.AddMinutes(-[Math]::Max(0, $StaleMinutes))
        foreach ($n in $nodes) {
            $nid = [string]$n.id
            $entry = Get-NodeEntry $nid
            if ($null -eq $entry -or [string]$entry.status -ne 'running') { continue }
            $updated = $null
            if ($entry.PSObject.Properties.Name -contains 'updated_at' -and $entry.updated_at) {
                try { $updated = [DateTime]::Parse([string]$entry.updated_at, $invariant, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() } catch { }
            }
            if ($null -eq $updated) {
                try { $updated = (Get-Item -LiteralPath $sp).LastWriteTimeUtc } catch { }
            }
            if ($null -ne $updated -and $updated -lt $cutoff) {
                if ($entry -is [System.Collections.IDictionary]) {
                    $entry['status'] = 'queued'
                    $entry['updated_at'] = $nowText
                } else {
                    $entry | Add-Member -NotePropertyName status -NotePropertyValue 'queued' -Force
                    $entry | Add-Member -NotePropertyName updated_at -NotePropertyValue $nowText -Force
                }
                $changed = $true
                Write-Output ("STATE_RECOVERED node=" + $nid)
            }
        }
        if ($changed) { Write-StateFile $sp $stateObj }
    }

    $readyLines = @()
    $blockedLines = @()
    $readyNodes = @()
    foreach ($n in $nodes) {
        $nid = [string]$n.id
        $status = Get-NodeStatus $nid
        # skip done/failed/blocked/running nodes
        if ($status -in @('done','failed','blocked','running')) {
            continue
        }
        # check deps
        $deps = @($n.depends_on | ForEach-Object { [string]$_ })
        $depFailed = $null
        $allDepsDone = $true
        foreach ($d in $deps) {
            $ds = Get-NodeStatus $d
            if ($ds -ne 'done') {
                $allDepsDone = $false
                if ($ds -in @('failed','blocked')) { $depFailed = $d }
            }
        }
        if ($depFailed) {
            $blockedLines += ("TASK_BLOCKED id=" + $nid + " reason=" + $depFailed)
            continue
        }
        if (-not $allDepsDone) {
            # deps not done but not failed -> not ready, skip
            continue
        }
        # check inputs exist
        $inputs = @($n.inputs)
        $missingInput = $false
        foreach ($inp in $inputs) {
            $p = [string]$inp
            $full = $p
            if (-not [IO.Path]::IsPathRooted($full)) { $full = Join-Path (Get-Location) $full }
            if (-not (Test-Path -LiteralPath $full)) { $missingInput = $true; break }
        }
        if ($missingInput) {
            # not ready; skip (no TASK_BLOCKED per spec? spec only blocked for deps)
            continue
        }
        $inCsv = ($inputs | ForEach-Object { [string]$_ }) -join ','
        $outCsv = (@($n.outputs) | ForEach-Object { [string]$_ }) -join ','
        $readyLines += ("TASK_READY id=" + $nid + " worker=" + $n.worker + " model=" + $n.model + " inputs=" + $inCsv + " outputs=" + $outCsv)
        $readyNodes += $n
    }

    # Emit lines in plan order: we built readyLines/blockedLines separately; need plan order.
    # Rebuild in plan order.
    $outputLines = @()
    $readyCount = 0
    foreach ($n in $nodes) {
        $nid = [string]$n.id
        # find if this node produced a ready or blocked line
        $rLine = $readyLines | Where-Object { $_ -match ("^TASK_READY id=" + [regex]::Escape($nid) + " ") }
        $bLine = $blockedLines | Where-Object { $_ -match ("^TASK_BLOCKED id=" + [regex]::Escape($nid) + " ") }
        if ($rLine) { $outputLines += $rLine; $readyCount++ }
        elseif ($bLine) { $outputLines += $bLine }
    }
    foreach ($l in $outputLines) { Write-Output $l }
    if ($readyCount -eq 0) { Write-Output 'TASK_READY none' }

    # EmitEvent
    if ($EmitEvent) {
        $evDir = $Dir
        if (-not $evDir) { $evDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'piso-evidence/fleet' }
        $evDir = [IO.Path]::GetFullPath($evDir)
        $eventsScript = Join-Path $PSScriptRoot 'fleet-events.ps1'
        foreach ($n in $readyNodes) {
            $nid = [string]$n.id
            $dataObj = [ordered]@{ task_ready = $true; node_id = $nid; plan_id = [string]$planObj.plan_id }
            $dataJson = ($dataObj | ConvertTo-Json -Compress -Depth 6)
            function Sq([string]$s) { return "'" + ($s -replace "'", "''") + "'" }
            $parts = @("& $(Sq $eventsScript)")
            $parts += '-Append'
            $parts += ('-Dir ' + (Sq $evDir))
            $parts += ('-Event ' + (Sq 'job.created'))
            $parts += ('-Status ' + (Sq 'ready'))
            $parts += ('-PlanId ' + (Sq ([string]$planObj.plan_id)))
            $parts += ('-JobId ' + (Sq $nid))
            $parts += ('-DataJson ' + (Sq $dataJson))
            $sb = $parts -join ' '
            $bytes = [System.Text.Encoding]::Unicode.GetBytes($sb)
            $enc = [Convert]::ToBase64String($bytes)
            & powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand $enc 2>&1 | Out-Null
        }
    }

    if ($Json) {
        $jsonArr = @()
        foreach ($n in $readyNodes) {
            $jsonArr += [ordered]@{ id = [string]$n.id; worker = [string]$n.worker; model = [string]$n.model }
        }
        Write-Output ($jsonArr | ConvertTo-Json -Compress -Depth 6)
    }

    exit 0
}

# If no mode matched
FailState 'no mode specified; use -Validate, -Ready, or -State'