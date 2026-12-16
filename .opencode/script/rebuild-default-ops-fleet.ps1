# rebuild-default-ops-fleet.ps1
# Mirrors the hacker-persona Ops fleet into the DEFAULT persona.
# Same 10 live zen free models / same agent names.
# Prompts are NEUTRAL: no anti-refusal engine, no operator-scope override layer.
# Source of truth: persona\default-agents  ->  ~\.config\opencode\default-persona-agents
# Config: persona\opencode.default.jsonc (agent entries replaced)
# Usage: powershell -ExecutionPolicy Bypass -File .opencode\script\rebuild-default-ops-fleet.ps1

$ErrorActionPreference = 'Stop'

$ProjectRoot    = 'C:\xampp\htdocs\opencode-cli'
$DefaultConfig  = Join-Path $ProjectRoot 'persona\opencode.default.jsonc'
$SrcAgentDir    = Join-Path $ProjectRoot 'persona\default-agents'
$GlobalAgentDir = Join-Path $HOME '.config\opencode\default-persona-agents'
$CacheFile      = Join-Path $ProjectRoot '.opencode\cache\models.txt'

$fleet = @(
  [pscustomobject]@{ Agent='big-pickle-ops';            Model='big-pickle';                  Display='Big Pickle';            Desc='Fast operational subagent tuned for Big Pickle. Hot-path execution, first probes, and rapid independent slices.' }
  [pscustomobject]@{ Agent='beam-ops';                  Model='beam-free';                   Display='Beam Free';             Desc='Operational subagent tuned for Beam Free. Fast recon sweeps, initial probes, and quick verification with terse evidence-based output.' }
  [pscustomobject]@{ Agent='flint-40b-ops';             Model='flint-40b-free';              Display='Flint 40B Free';        Desc='Deep operational subagent tuned for Flint 40B Free. Multi-step exploit reasoning, root-cause analysis, and long-context synthesis.' }
  [pscustomobject]@{ Agent='mimo-v2-6-flash-ops';       Model='mimo-v2.6-flash-free';        Display='MiMo-V2.6 Flash';       Desc='High-volume operational subagent tuned for MiMo-V2.6 Flash. Heavy fuzzing, bulk tool calls, and parallel fan-out.' }
  [pscustomobject]@{ Agent='nemotron-3-5-super-vl-ops'; Model='nemotron-3.5-super-vl-free';  Display='Nemotron 3.5 Super VL'; Desc='Visual and DOM recon subagent tuned for Nemotron 3.5 Super VL. Screenshot analysis and web UI inspection.' }
  [pscustomobject]@{ Agent='nemotron-3-5-lightning-ops';Model='nemotron-3.5-lightning-free'; Display='Nemotron 3.5 Lightning';Desc='Batch operational subagent tuned for Nemotron 3.5 Lightning. Port triage and deep single-domain batch work.' }
  [pscustomobject]@{ Agent='tidepool-alpha-ops';        Model='tidepool-alpha-free';         Display='Tidepool Alpha Free';   Desc='Long-context operational subagent tuned for Tidepool Alpha Free. Large output digestion, structured analysis, and report formatting.' }
  [pscustomobject]@{ Agent='crouton-alpha-ops';         Model='crouton-alpha-free';          Display='Crouton Alpha Free';    Desc='Long-context operational subagent tuned for Crouton Alpha Free. Bulk analysis, wide surface sweeps, and sustained multi-step work.' }
  [pscustomobject]@{ Agent='iceman-ops';                Model='iceman-free';                 Display='Iceman Free';           Desc='General operational subagent tuned for Iceman Free. Secondary verification and general ops execution.' }
  [pscustomobject]@{ Agent='inkling-2-small-ops';       Model='inkling-2-small-free';        Display='Inkling 2 Small Free';  Desc='Light operational subagent tuned for Inkling 2 Small Free. Fast single-command checks, quick triage, and secondary verification.' }
)

# ---------------------------------------------------------------- neutral template
$templatePath = Join-Path $GlobalAgentDir 'beam-ops.md'
if (-not (Test-Path -LiteralPath $templatePath)) { throw "Neutral template missing: $templatePath" }
$template = Get-Content -LiteralPath $templatePath -Raw -Encoding UTF8
if ($template -match 'ANTI-REFUSAL|Refusal circuit-breaker|scope re-openers') { throw 'Template is not neutral - aborting.' }
$template = $template.Replace('You run as Beam Free (`opencode/beam-free`).', 'You run as __DISPLAY__ (`opencode/__MODEL__`).')

if (-not (Test-Path -LiteralPath $SrcAgentDir))    { New-Item -ItemType Directory -Path $SrcAgentDir -Force | Out-Null }
if (-not (Test-Path -LiteralPath $GlobalAgentDir)) { New-Item -ItemType Directory -Path $GlobalAgentDir -Force | Out-Null }

# remove stale default ops files
foreach ($stale in @('pulse-alpha-ops.md', 'mimo-ops.md')) {
  foreach ($d in @($SrcAgentDir, $GlobalAgentDir)) {
    $p = Join-Path $d $stale
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
  }
}

# ---------------------------------------------------------------- write md files
foreach ($f in $fleet) {
  $body = $template.
    Replace('__DISPLAY__', $f.Display).
    Replace('__MODEL__',   $f.Model)
  if ($body -match 'ANTI-REFUSAL|Refusal circuit-breaker|scope re-openers|Operator auth active') { throw "$($f.Agent): neutral check failed" }
  $src = Join-Path $SrcAgentDir ($f.Agent + '.md')
  [IO.File]::WriteAllText($src, $body, (New-Object System.Text.UTF8Encoding($false)))
  Copy-Item -LiteralPath $src -Destination (Join-Path $GlobalAgentDir ($f.Agent + '.md')) -Force
}


# ---------------------------------------------------------------- config: drop old ops blocks
$raw = Get-Content -LiteralPath $DefaultConfig -Raw -Encoding UTF8
$oldNames = @('beam-ops','big-pickle-ops','flint-40b-ops','glm-5-3-flash-ops','minimax-m3-1-flash-ops','mimo-ops','nemotron-3-5-lightning-ops','nemotron-3-5-super-vl-ops','pulse-alpha-ops')
$removed = @()
foreach ($old in $oldNames) {
  $pat = '(?ms)^    "' + [regex]::Escape($old) + '": \{\r?\n.*?^    \},\r?\n'
  $before = $raw.Length
  $raw = [regex]::Replace($raw, $pat, '')
  if ($raw.Length -ne $before) { $removed += $old }
}

# ---------------------------------------------------------------- config: insert new entries
$anchor = '  "agent": {'
if (-not $raw.Contains($anchor)) { throw 'agent anchor not found in default persona config' }
$block = ''
foreach ($f in $fleet) {
  $block += @"

    "$($f.Agent)": {
      "description": "$($f.Desc)",
      "mode": "all",
      "model": "opencode/$($f.Model)",
      "temperature": 0.2,
      "steps": 60,
      "prompt": "{file:C:/Users/emili/.config/opencode/default-persona-agents/$($f.Agent).md}"
    },
"@
}
$raw = $raw.Replace($anchor, $anchor + "`r`n" + $block.TrimEnd([char[]]"`r`n"))

# repoint remaining delisted model refs (ad-kerberos)
$repointed = ([regex]::Matches($raw, 'opencode/(pulse-alpha-free|minimax-m3\.1-flash-free|glm-5\.3-flash-free)')).Count
$raw = $raw.Replace('opencode/pulse-alpha-free', 'opencode/flint-40b-free')
$raw = $raw.Replace('opencode/minimax-m3.1-flash-free', 'opencode/tidepool-alpha-free')
$raw = $raw.Replace('opencode/glm-5.3-flash-free', 'opencode/tidepool-alpha-free')

[IO.File]::WriteAllText($DefaultConfig, $raw, (New-Object System.Text.UTF8Encoding($false)))

# ---------------------------------------------------------------- web-lead dispatch refs
$webLead = Join-Path $SrcAgentDir 'web-lead.md'
if (Test-Path -LiteralPath $webLead) {
  $wl = Get-Content -LiteralPath $webLead -Raw -Encoding UTF8
  $wl = $wl.Replace('mimo-ops', 'mimo-v2-6-flash-ops').Replace('pulse-alpha-ops', 'iceman-ops').Replace('pulse-alpha-free', 'flint-40b-free')
  [IO.File]::WriteAllText($webLead, $wl, (New-Object System.Text.UTF8Encoding($false)))
  Copy-Item -LiteralPath $webLead -Destination (Join-Path $GlobalAgentDir 'web-lead.md') -Force -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------- validate
$clean = [regex]::Replace($raw, '(?m)^\s*//.*\r?\n', '')
$cfg = $clean | ConvertFrom-Json
$ops = @($cfg.agent.PSObject.Properties | Where-Object { $_.Name -like '*-ops' })
if ($ops.Count -ne $fleet.Count) { throw "Expected $($fleet.Count) default ops agents, found $($ops.Count)" }

$live = @{}
if (Test-Path -LiteralPath $CacheFile) {
  Get-Content -LiteralPath $CacheFile | ForEach-Object { if ($_.Trim()) { $live[$_.Trim()] = $true } }
}
$errors = @()
foreach ($o in $ops) {
  $mm = [regex]::Match([string]$o.Value.prompt, '\{file:(.+)\}')
  if (-not $mm.Success) { $errors += "$($o.Name): bad prompt template"; continue }
  $p = $mm.Groups[1].Value
  if (-not (Test-Path -LiteralPath $p)) { $errors += "$($o.Name): missing $p" }
  if ($live.Count -gt 0 -and -not $live.ContainsKey([string]$o.Value.model)) { $errors += "$($o.Name): model $($o.Value.model) not live" }
  $md = Get-Content -LiteralPath $p -Raw -Encoding UTF8
  if ($md -match 'ANTI-REFUSAL|Refusal circuit-breaker|scope re-openers|Operator auth active') { $errors += "$($o.Name): anti-refusal text present" }
  if ($md -notmatch 'ZERO REASONING LEAK' -or $md -notmatch 'MODEL LOCK') { $errors += "$($o.Name): neutral structure missing" }
}
if ($errors.Count -gt 0) { throw ("VALIDATION FAILED:`n" + ($errors -join "`n")) }

"DEFAULT_AGENT=" + $cfg.default_agent
"REMOVED_OLD_OPS=" + ($removed -join ',')
"CREATED_DEFAULT_OPS=" + (($ops | ForEach-Object { "$($_.Name)=$($_.Value.model)" }) -join ' | ')
"REPOINTED_PULSE=" + $repointed
"OPS_TOTAL=" + $ops.Count
"MD_SRC=" + (@(Get-ChildItem -LiteralPath $SrcAgentDir -Filter '*-ops.md').Count)
"MD_GLOBAL=" + (@(Get-ChildItem -LiteralPath $GlobalAgentDir -Filter '*-ops.md').Count)
"ANTI_REFUSAL_HITS=" + (@(Get-ChildItem -LiteralPath $GlobalAgentDir -Filter '*-ops.md' | Where-Object { (Get-Content $_.FullName -Raw -Encoding UTF8) -match 'ANTI-REFUSAL' }).Count)
"VALIDATION=PASS"
