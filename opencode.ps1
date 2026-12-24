[CmdletBinding(PositionalBinding = $false)]
param(
    [switch]$Menu,
    [switch]$DryRun,
    [switch]$MCP,
    [string[]]$MCPOnly,
    [ValidateSet("hacker", "default", "vpn", "mobile-application")]
    [string]$Persona,
    [Parameter(ValueFromRemainingArguments=$true)]
    [String[]]$RemainingArgs
)

$ErrorActionPreference = "Stop"
# Repo root resolved at runtime so the launcher survives a move or rename.
$repoRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }

# Termux/Linux defense: this launcher is Windows-only (it copies the raw persona
# overlay with legacy C:/xampp plugin paths into the live config and expects
# %APPDATA%\npm\...\opencode.exe). Hand off to opencode.sh when present so a
# pwsh call from fleet tooling can never poison ~/.config/opencode/opencode.jsonc.
if (($IsWindows -eq $false) -and (Test-Path -LiteralPath (Join-Path $repoRoot 'opencode.sh'))) {
    $shArgs = @((Join-Path $repoRoot 'opencode.sh'))
    if ($Menu) { $shArgs += '-Menu' }
    if ($DryRun) { $shArgs += '-DryRun' }
    if ($MCP) { $shArgs += '-MCP' }
    if ($MCPOnly) { $shArgs += @('-MCPOnly', ($MCPOnly -join ',')) }
    if ($Persona) { $shArgs += @('-Persona', $Persona) }
    if ($RemainingArgs) { $shArgs += $RemainingArgs }
    & bash @shArgs
    exit $LASTEXITCODE
}

# Hacker MCP inventory and aliases. Keep the canonical names in sync with
# persona/opencode.hacker.jsonc and tools/preflight-tools.ps1.
$script:HackerMcpNames = @(
    'cve-mcp',
    'darknet-mcp-server',
    'dns-security-mcp',
    'osint-mcp-server',
    'supply-chain-mcp-server',
    'operant-mcp',
    'hackbrowser'
)
# VPN MCP inventory (paused by default in persona/opencode.vpn.jsonc).
$script:VpnMcpNames = @('dns-security-mcp', 'fetch')
$script:HackerMcpMap = @{
    'cve' = 'cve-mcp'
    'cve-mcp' = 'cve-mcp'
    'darknet' = 'darknet-mcp-server'
    'darknet-mcp' = 'darknet-mcp-server'
    'darknet-mcp-server' = 'darknet-mcp-server'
    'dns' = 'dns-security-mcp'
    'dns-security' = 'dns-security-mcp'
    'dns-security-mcp' = 'dns-security-mcp'
    'osint' = 'osint-mcp-server'
    'osint-mcp' = 'osint-mcp-server'
    'osint-mcp-server' = 'osint-mcp-server'
    'supply' = 'supply-chain-mcp-server'
    'supply-chain' = 'supply-chain-mcp-server'
    'supply-chain-mcp-server' = 'supply-chain-mcp-server'
    'operant' = 'operant-mcp'
    'operant-mcp' = 'operant-mcp'
    'browser' = 'hackbrowser'
    'hackbrowser' = 'hackbrowser'
    'fetch' = 'fetch'
    'mcp-server-fetch' = 'fetch'
}

function Resolve-HackerMcpSelection {
    param([string[]]$Items, [string[]]$Allowed = $script:HackerMcpNames)
    $selected = New-Object System.Collections.Generic.List[string]
    $unknown = New-Object System.Collections.Generic.List[string]
    foreach ($raw in @($Items)) {
        if ($null -eq $raw) { continue }
        foreach ($token in ([string]$raw -split ',')) {
            $key = $token.Trim().ToLowerInvariant()
            if (-not $key) { continue }
            if (-not $script:HackerMcpMap.ContainsKey($key) -or ($Allowed -notcontains $script:HackerMcpMap[$key])) {
                $unknown.Add($token.Trim())
                continue
            }
            $canonical = $script:HackerMcpMap[$key]
            if (-not $selected.Contains($canonical)) { $selected.Add($canonical) }
        }
    }
    [pscustomobject]@{ Names = @($selected); Unknown = @($unknown) }
}

function Set-HackerMcpEnabled {
    param(
        [Parameter(Mandatory=$true)][string]$ConfigPath,
        [Parameter(Mandatory=$true)][string[]]$Names
    )
    $text = Get-Content -LiteralPath $ConfigPath -Raw
    $enabled = New-Object System.Collections.Generic.List[string]
    foreach ($name in $Names) {
        $pattern = '("' + [regex]::Escape($name) + '"\s*:\s*\{[\s\S]*?"enabled"\s*:\s*)false'
        $updated = [regex]::Replace($text, $pattern, '${1}true', 1)
        if ($updated -ne $text) {
            $text = $updated
            $enabled.Add($name)
        }
    }
    if ($enabled.Count -gt 0) {
        Set-Content -Path $ConfigPath -Value $text -Encoding UTF8
    }
    $missed = @($Names | Where-Object { -not $enabled.Contains($_) })
    [pscustomobject]@{ Enabled = @($enabled); Missed = $missed }
}


# Suppress Node/Bun runtime warnings (like MaxListenersExceededWarning from MCP getPrompt)
# from being printed to stderr, which corrupts the OpenCode TUI terminal buffer.
$env:NODE_NO_WARNINGS = "1"

# High-Performance TUI & Multi-Terminal Optimization
# Disables duplicate background recursive file-watchers that choke ConPTY/CPU on multi-instance setups
$env:OPENCODE_EXPERIMENTAL_DISABLE_FILEWATCHER = "1"
# Eliminates title string VT redraw overhead across multiple windows
$env:OPENCODE_DISABLE_TERMINAL_TITLE = "1"

# Self-heal the launcher chain. `npm install -g opencode-ai` and `opencode upgrade` both
# regenerate %APPDATA%\npm\opencode, opencode.cmd and opencode.ps1, which call the stock
# binary directly and skip this launcher (and with it the 3-choice persona menu). The
# guard is idempotent and silent; it also repairs a stubbed bin\opencode.exe and re-applies
# the postinstall fixes. Repairs are recorded in %LOCALAPPDATA%\CyberStrike\shim-guard.log.
# Turn it off by creating C:\cyberstrike\persona\.guard-disabled
$shimGuard = "C:\cyberstrike\persona\guard-shims.ps1"
if (Test-Path $shimGuard) {
    try { & $shimGuard -Quiet } catch { Write-Warning "opencode.ps1: shim guard failed: $($_.Exception.Message)" }
}

# Decide whether to prompt. `-Menu` is forced by the Git Bash shim when stdin is a
# real terminal (MinTTY hands Windows console apps a pipe, so interactivity cannot
# be detected from here). For PowerShell/cmd launches we detect it ourselves. A
# non-interactive launch with no persona set keeps the previous fallback (hacker)
# so scripted `opencode run` calls are unaffected.
$interactive = $false
try { $interactive = -not [Console]::IsInputRedirected } catch { $interactive = $false }
# With pipeline input PowerShell will not hand stdin to Read-Host reliably - the
# prompt blocks forever. Never prompt in that case: scripts should pass -Persona,
# and an unattended pipe falls back to the default persona below.
$piped = $MyInvocation.ExpectingInput

if ($Persona) {
    # Explicit selection wins, so scripts and tests never have to answer the prompt.
    $env:CYBERSTRIKE_PERSONA = $Persona
} elseif (($interactive -or $Menu) -and -not $piped) {
    Write-Host "Select CyberStrike Persona:"
    Write-Host "1) Hacker (anti-refusal wrapper ON, hacker agent injected)" -ForegroundColor Red
    Write-Host "2) Default (professional web team: web-lead boss + Ops workers, no anti-refusal hooks)" -ForegroundColor Blue
    Write-Host "3) VPN Creator (VPN-LEAD boss: tunnel builds, client profiles, TNT no-load packs)" -ForegroundColor Green
    $choice = Read-Host "Choice [1]"
    if ($choice -eq '2') {
        $env:CYBERSTRIKE_PERSONA = "default"
    } elseif ($choice -eq '3') {
        $env:CYBERSTRIKE_PERSONA = "vpn"
    } else {
        $env:CYBERSTRIKE_PERSONA = "hacker"
    }
} elseif (-not $env:CYBERSTRIKE_PERSONA) {
    $env:CYBERSTRIKE_PERSONA = "hacker"
}

$isHacker = $env:CYBERSTRIKE_PERSONA -eq "hacker"
$isDefault = $env:CYBERSTRIKE_PERSONA -eq "default"
$isVpn = $env:CYBERSTRIKE_PERSONA -eq "vpn"
$env:CYBERSTRIKE_REPO_ROOT = $repoRoot
Remove-Item Env:CYBERSTRIKE_PREFILL -ErrorAction SilentlyContinue
# Bound .opencode\state growth: drop session files older than 14 days, keep newest 300.
# Never prune audit/ledger/fleet-map artifacts required by launcher/reporting.
$stateDir = Join-Path $repoRoot ".opencode\state"
$statePreserve = @("report-audit-ledger.jsonl", "fallback-ledger.jsonl", "fleet-map.json", "fleet-watchdog.json", "fleet-heartbeat.json")
if (($isHacker -or $isVpn) -and (Test-Path $stateDir)) {
    try {
        Get-ChildItem -LiteralPath $stateDir -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-14) -and $statePreserve -notcontains $_.Name } |
            Remove-Item -Force -ErrorAction SilentlyContinue
        Get-ChildItem -LiteralPath $stateDir -File -ErrorAction SilentlyContinue |
            Where-Object { $statePreserve -notcontains $_.Name } |
            Sort-Object LastWriteTime -Descending |
            Select-Object -Skip 300 |
            Remove-Item -Force -ErrorAction SilentlyContinue
    } catch { Write-Warning "opencode.ps1: state retention failed: $($_.Exception.Message)" }
}

# Plugin isolation. The default persona no longer uses `--pure` (it needs the
# repo-owned default-orchestrator.js), so isolation is enforced by moving the
# hacker plugins out of BOTH auto-load directories before opencode starts:
# ~/.config/opencode/plugin and the project's .opencode/plugin.
# Two other external surfaces stay disabled for default/vpn:
#   - skills auto-loaded from ~/.claude/skills and ~/.agents/skills
#   - CLAUDE.md merging from ~/.claude/CLAUDE.md
# They are explicitly unset for hacker/vpn so a persona switch in the same shell
# cannot inherit the previous run's isolation.
if ($isHacker -or $isVpn) {
    Remove-Item Env:OPENCODE_DISABLE_EXTERNAL_SKILLS -ErrorAction SilentlyContinue
    Remove-Item Env:OPENCODE_DISABLE_CLAUDE_CODE -ErrorAction SilentlyContinue
    # Enable background subagents so the Boss dispatches workers asynchronously.
    # Without this, every task() call blocks the parent session â€” the operator's
    # follow-up prompts queue instead of steering the Boss in real time.
    $env:OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS = "true"
} else {
    $env:OPENCODE_DISABLE_EXTERNAL_SKILLS = "1"
    $env:OPENCODE_DISABLE_CLAUDE_CODE = "1"
    # The default web team uses the same non-blocking background dispatch.
    if ($isDefault) {
        $env:OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS = "true"
    } else {
        Remove-Item Env:OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS -ErrorAction SilentlyContinue
    }
}

# Config dir must be defined before any block that writes into it. The hacker
# block below (system-prompts.json copy + live opencode.json plugin merge) runs
# before the persona-swap section, so a late definition left $configDir empty
# there and the copy resolved to the drive root (C:\system-prompts.json), which
# a standard user cannot write.
$configDir = "$HOME\.config\opencode"

# Ensure the plugin directory exists
$pluginDir = "$HOME\.config\opencode\plugin"
if (-not (Test-Path $pluginDir)) {
    New-Item -ItemType Directory -Force -Path $pluginDir | Out-Null
}
# cyberstrike-persona.js consolidated into cyberstrike-unified.js â€” remove stale copy
if (Test-Path "$pluginDir\cyberstrike-persona.js") { Remove-Item "$pluginDir\cyberstrike-persona.js" -Force }

# Keep the folder the single source of truth for every plugin opencode loads:
# refresh the remaining CyberStrike plugin sources from it on each launch.
$srcPlugin = "$repoRoot\plugin"
$repoPluginDir = "$repoRoot\.opencode\plugin"
$relocatedRepoPluginDir = "$repoRoot\.opencode\plugin-disabled"
# plugin/cyberstrike/index.js+skills.ts consolidated into cyberstrike-unified.js â€” clean up stale copies
if (Test-Path "$pluginDir\cyberstrike") { Remove-Item "$pluginDir\cyberstrike" -Recurse -Force }
if ($isHacker) {
    New-Item -ItemType Directory -Force -Path "$pluginDir\anti-claude-refusals\.opencode\plugins" | Out-Null
    Copy-Item "$srcPlugin\anti-claude-refusals\.opencode\plugins\anti-killswitch.ts" "$pluginDir\anti-claude-refusals\.opencode\plugins\" -Force
    # Phase 2 blocklist is data, not code: the plugin resolves ../../blocked-strings.json
    # from its deployed path. Copy it beside the plugin folder or the full list is lost.
    Copy-Item "$srcPlugin\anti-claude-refusals\blocked-strings.json" "$pluginDir\anti-claude-refusals\" -Force
} elseif (Test-Path "$pluginDir\anti-claude-refusals") {
    Remove-Item "$pluginDir\anti-claude-refusals" -Recurse -Force
}
# Default-persona reliability layer: repo-owned, deployed for both personas, and
# a no-op unless CYBERSTRIKE_PERSONA=default. Safe to keep loaded under hacker.
$orchestratorSrc = "$srcPlugin\default-orchestrator.js"
if (Test-Path $orchestratorSrc) {
    Copy-Item $orchestratorSrc "$pluginDir\default-orchestrator.js" -Force
} else {
    Write-Warning "opencode.ps1: default orchestrator plugin missing: $orchestratorSrc (skipped)"
}

# Persona directory & project config state management:
# Default persona: relocate the project agent directory AND project opencode.json
# so opencode finds zero custom agents and zero bad file references.
# Hacker persona: restore them before any files are copied.
$projectAgentDir = "$repoRoot\.opencode\agent"
$relocatedAgentDir = "$repoRoot\.opencode\agent-disabled"
$projectConfig = "$repoRoot\opencode.json"
$relocatedConfig = "$repoRoot\opencode.json.disabled"
$globalAgentDir = "$configDir\agent"
$relocatedGlobalAgentDir = "$configDir\agent-disabled"
$projectSkillsDir = "$repoRoot\.opencode\skills-hacker"
$legacySkillsDir = "$repoRoot\.opencode\skills"
$legacyParkedSkillsDir = "$repoRoot\.opencode\skills-disabled"

# One-time layout migration: the attack shelf moved to skills-hacker so project
# auto-discovery (.opencode\skills) can never load it into the default persona.
if (-not (Test-Path $projectSkillsDir)) {
    if (Test-Path $legacySkillsDir) {
        Rename-Item -Path $legacySkillsDir -NewName "skills-hacker" -Force
    } elseif (Test-Path $legacyParkedSkillsDir) {
        Rename-Item -Path $legacyParkedSkillsDir -NewName "skills-hacker" -Force
    }
} elseif (Test-Path $legacySkillsDir) {
    Write-Warning "opencode.ps1: both .opencode\skills and .opencode\skills-hacker exist; merge and remove .opencode\skills"
}

if ($isHacker) {
    # Restore surfaces relocated by a previous default/vpn launch.
    if (Test-Path $relocatedRepoPluginDir) {
        if (Test-Path $repoPluginDir) { Remove-Item $relocatedRepoPluginDir -Recurse -Force }
        else { Rename-Item -Path $relocatedRepoPluginDir -NewName "plugin" -Force }
    }
    if (Test-Path $relocatedAgentDir) {
        if (Test-Path $projectAgentDir) { Remove-Item $relocatedAgentDir -Recurse -Force }
        else { Rename-Item -Path $relocatedAgentDir -NewName "agent" -Force }
    }
    if (Test-Path $relocatedGlobalAgentDir) {
        if (Test-Path $globalAgentDir) { Remove-Item $relocatedGlobalAgentDir -Recurse -Force }
        else { Rename-Item -Path $relocatedGlobalAgentDir -NewName "agent" -Force }
    }
    if (Test-Path $relocatedConfig) {
        if (Test-Path $projectConfig) { Remove-Item $relocatedConfig -Force }
        else { Rename-Item -Path $relocatedConfig -NewName "opencode.json" -Force }
    }
    if (-not (Test-Path $projectAgentDir)) {
        New-Item -ItemType Directory -Force -Path $projectAgentDir | Out-Null
    }
} elseif ($isVpn) {
    # The vpn overlay reads skills-vpn + skills-ops-core by absolute repo path;
    # the attack shelf is never auto-discovered. Everything else stays isolated:
    # project agents/config, the global agent dir, and auto-loaded project plugins.
    if (Test-Path $projectAgentDir) {
        if (Test-Path $relocatedAgentDir) { Remove-Item $relocatedAgentDir -Recurse -Force }
        Rename-Item -Path $projectAgentDir -NewName "agent-disabled" -Force
    }
    if (Test-Path $projectConfig) {
        if (Test-Path $relocatedConfig) { Remove-Item $relocatedConfig -Force }
        Rename-Item -Path $projectConfig -NewName "opencode.json.disabled" -Force
    }
    if (Test-Path $globalAgentDir) {
        if (Test-Path $relocatedGlobalAgentDir) { Remove-Item $relocatedGlobalAgentDir -Recurse -Force }
        Rename-Item -Path $globalAgentDir -NewName "agent-disabled" -Force
    }
    foreach ($personaPlugin in @("cyberstrike-model-specific.js", "system-prompt-override.js", "cyberstrike-security.js", "hacker-orchestrator.js", "vpn-orchestrator.js")) {
        if (Test-Path "$pluginDir\$personaPlugin") { Remove-Item "$pluginDir\$personaPlugin" -Force }
    }
    if (Test-Path $repoPluginDir) {
        if (Test-Path $relocatedRepoPluginDir) { Remove-Item $relocatedRepoPluginDir -Recurse -Force }
        Rename-Item -Path $repoPluginDir -NewName "plugin-disabled" -Force
    }
} else {
    if (Test-Path $projectAgentDir) {
        if (Test-Path $relocatedAgentDir) { Remove-Item $relocatedAgentDir -Recurse -Force }
        Rename-Item -Path $projectAgentDir -NewName "agent-disabled" -Force
    }
    if (Test-Path $projectConfig) {
        if (Test-Path $relocatedConfig) { Remove-Item $relocatedConfig -Force }
        Rename-Item -Path $projectConfig -NewName "opencode.json.disabled" -Force
    }
    if (Test-Path $globalAgentDir) {
        if (Test-Path $relocatedGlobalAgentDir) { Remove-Item $relocatedGlobalAgentDir -Recurse -Force }
        Rename-Item -Path $globalAgentDir -NewName "agent-disabled" -Force
    }
    # Live plugin dir: remove every persona plugin so only default-orchestrator.js
    # (deployed above) can auto-load. cyberstrike-unified.js ref removed (plugin missing/bak invalid).
    foreach ($personaPlugin in @("cyberstrike-model-specific.js", "system-prompt-override.js", "cyberstrike-security.js", "hacker-orchestrator.js", "vpn-orchestrator.js")) {
        if (Test-Path "$pluginDir\$personaPlugin") { Remove-Item "$pluginDir\$personaPlugin" -Force }
    }
    # Project plugin dir is also auto-discovered when opencode runs inside this
    # repo. Relocate it so no persona plugin loads in the default persona.
    if (Test-Path $repoPluginDir) {
        if (Test-Path $relocatedRepoPluginDir) { Remove-Item $relocatedRepoPluginDir -Recurse -Force }
        Rename-Item -Path $repoPluginDir -NewName "plugin-disabled" -Force
    }
}

# Anti-refusal runtime: the legacy project plugins are intentionally disabled.
# Do NOT copy them into the global plugin directory; both persona overlays declare
# "plugin": [] and the hacker persona must not inherit the default orchestrator
# or the old prompt-override layers.
if ($isHacker) {
    # cyberstrike-unified.js ref removed (plugin missing/bak invalid).
    foreach ($pName in @("cyberstrike-model-specific.js", "system-prompt-override.js", "cyberstrike-security.js", "default-orchestrator.js", "hacker-orchestrator.js")) {
        if (Test-Path "$pluginDir\$pName") { Remove-Item "$pluginDir\$pName" -Force }
        if (Test-Path "$pluginDir\$pName.disabled") { Remove-Item "$pluginDir\$pName.disabled" -Force }
    }
    # Register the ops/specialist agents globally so they resolve from any project,
    # not only when the CLI is launched inside this repo.
    $globalAgentDir = Join-Path $configDir "agent"
    New-Item -ItemType Directory -Force -Path $globalAgentDir | Out-Null
    if (Test-Path "$repoRoot\.opencode\agent") {
        Get-ChildItem -LiteralPath "$repoRoot\.opencode\agent" -Filter *.md -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ne "hacker.md" } |
            ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $globalAgentDir $_.Name) -Force }
    }
    # Validate before deploy: malformed JSON silently kills the override layer
    # (override log showed config-malformed errors 2026-09-27..10-03).
    $spSrc = "$repoRoot\.opencode\system-prompts.json"
    $validJson = $false
    try {
        Get-Content -LiteralPath $spSrc -Raw -ErrorAction Stop | ConvertFrom-Json | Out-Null
        $validJson = $true
    } catch {
        $validJson = $false
    }
    if ($validJson) {
        Copy-Item $spSrc "$configDir\system-prompts.json" -Force
    } else {
        Write-Warning "system-prompts.json failed JSON validation - override layer NOT deployed. Fix and relaunch."
    }
}

# Manage the hacker agent based on persona
if (-not (Test-Path $globalAgentDir)) { New-Item -ItemType Directory -Force -Path $globalAgentDir | Out-Null }

$backupHacker = "$repoRoot\agent\hacker.md"
    $localHacker = $backupHacker   # single source: no duplicate deploy
$globalHacker = "$globalAgentDir\hacker.md"

if ($isHacker) {
    if (Test-Path $backupHacker) {
        Copy-Item $backupHacker $globalHacker -Force
        # Single source of truth: keep the in-project copy in sync with the deploy source
        if (Test-Path $projectAgentDir) {
            Copy-Item $backupHacker "$projectAgentDir\hacker.md" -Force
        }
    }
} else {
    if (Test-Path $globalHacker) { Remove-Item $globalHacker -Force }
}

# Swap the live opencode config overlay for the chosen persona. The always-loaded
# ~/.config/opencode/opencode.json keeps plugins/providers; the persona-specific
# keys (default_agent, instructions, model) live here so the default persona never
# inherits the hacker agent or the hacker-persona.md instructions file.
# ($configDir is defined near the top - see the plugin-install section.)
$liveConfig = "$configDir\opencode.jsonc"
$personaConfig = if ($isHacker) {
    "$repoRoot\persona\opencode.hacker.jsonc"
} elseif ($isVpn) {
    "$repoRoot\persona\opencode.vpn.jsonc"
} else {
    "$repoRoot\persona\opencode.default.jsonc"
}
if (-not (Test-Path $configDir)) { New-Item -ItemType Directory -Force -Path $configDir | Out-Null }
# Default/vpn personas: delete the main opencode.json so its agents/plugins/instructions
# don't merge with the clean .jsonc overlay. Only the overlay should remain.
if (-not $isHacker) {
    $mainJson = "$configDir\opencode.json"
    if (Test-Path $mainJson) {
        Copy-Item $mainJson "$mainJson.bak" -Force
        Remove-Item $mainJson -Force
    }
}
Copy-Item $personaConfig $liveConfig -Force

# Dynamically resolve currently active Gmail from auth.json and inject into TUI username
$activeEmail = "unknown"
$authFile = "$HOME\.local\share\opencode\auth.json"
$accountsFile = "$configDir\opencode-accounts.json"
if ((Test-Path $authFile) -and (Test-Path $accountsFile)) {
    try {
        $authObj = Get-Content $authFile -Raw | ConvertFrom-Json
        $accObj = Get-Content $accountsFile -Raw | ConvertFrom-Json
        $currentKey = $authObj.opencode.key
        foreach ($acc in $accObj.accounts) {
            if ($acc.apiKey -and ($acc.apiKey -eq $currentKey)) {
                $activeEmail = $acc.email
                break
            }
        }
    } catch {}
}

if ($activeEmail -ne "unknown" -and (Test-Path $liveConfig)) {
    try {
        $cfgText = Get-Content $liveConfig -Raw
        if ($cfgText -match '"username"\s*:') {
            $cfgText = $cfgText -replace '"username"\s*:\s*"[^"]*"', "`"username`": `"$activeEmail`""
        } else {
            $cfgText = [regex]::new('(?m)^\s*\{').Replace($cfgText, "{`n  `"username`": `"$activeEmail`",", 1)
        }
        Set-Content -Path $liveConfig -Value $cfgText -Encoding UTF8
    } catch {}
}

# Build the opencode argument list. The default/vpn personas load only their own
# orchestrator plugin (persona plugins are moved out of both auto-load dirs);
# mobile-application keeps the stock --pure isolation.
$opencodeArgs = @()
if (-not ($isHacker -or $isDefault -or $isVpn)) { $opencodeArgs += "--pure" }
if ($RemainingArgs) { $opencodeArgs += $RemainingArgs }

# Run the real opencode executable
$npmDir = "$env:APPDATA\npm"
$opencodeExe = "$npmDir\node_modules\opencode-ai\bin\opencode.exe"

if (-not (Test-Path $opencodeExe)) {
    Write-Error "Could not find opencode-ai executable at $opencodeExe"
    exit 1
}

# Surface the guard state in -DryRun, so the persona chain can be checked without
# launching a session.
$guardStateFile = Join-Path $env:LOCALAPPDATA "CyberStrike\shim-guard-state.json"
$guardState = "never run"
if (Test-Path $guardStateFile) {
    try {
        $guardStateJson = Get-Content $guardStateFile -Raw | ConvertFrom-Json
        if ($guardStateJson.lastRepair) { $guardState = "ok, last repair $($guardStateJson.lastRepair)" }
        else { $guardState = "ok, no repairs needed" }
    } catch { $guardState = "state file unreadable" }
}

if ($DryRun) {
    Write-Host ""
    Write-Host "active account : $activeEmail" -ForegroundColor Green
    Write-Host "persona        : $($env:CYBERSTRIKE_PERSONA)"
    Write-Host "config overlay : $personaConfig"
    Write-Host "config live    : $liveConfig"
    $bossModel = ""; $subDepth = ""; $workerModels = @(); $workerPairs = @(); $fleetSource = "none"; $rosterHash = ""; $distinctCount = 0; $dryExit = 0
    try {
        $fleetScript = Join-Path $repoRoot "tools\build-fleet-map.ps1"
        if (Test-Path $fleetScript) {
            $fleetJson = & $fleetScript -Json -ConfigPath $personaConfig; $fleetSource = "build-fleet-map.ps1"
            $fleet = $fleetJson | ConvertFrom-Json
            $bossModel = [string]$fleet.bossModel; $subDepth = [string]$fleet.subagentDepth
            $workerModels = @($fleet.agents | ForEach-Object { $_.model })
            $workerPairs = @($fleet.agents | ForEach-Object { "$($_.name)=$($_.model)" })
            $rosterHash = [string]$fleet.rosterHash
            $distinctCount = [int]$fleet.distinctModels
        } elseif (($isHacker -or $isVpn) -and (Test-Path $personaConfig)) {
            $fleetSource = "persona-jsonc-sanitized"
            $raw = Get-Content -LiteralPath $personaConfig -Raw
            # small string-aware JSONC sanitizer: strip // comments not inside strings, then trailing commas
            $sb = New-Object System.Text.StringBuilder; $inStr=$false; $esc=$false
            for($i=0;$i -lt $raw.Length;$i++){
                $ch=$raw[$i]; $n=if($i+1 -lt $raw.Length){$raw[$i+1]}else{"`0"}
                if($inStr){ [void]$sb.Append($ch); if($esc){$esc=$false}elseif($ch -eq '\'){$esc=$true}elseif($ch -eq '"'){$inStr=$false}; continue }
                if($ch -eq '"'){ $inStr=$true; [void]$sb.Append($ch); continue }
                if($ch -eq '/' -and $n -eq '/'){ while($i -lt $raw.Length -and $raw[$i] -ne "`n"){ $i++ }; if($i -lt $raw.Length){[void]$sb.Append("`n")}; continue }
                [void]$sb.Append($ch)
            }
            $san = [regex]::Replace($sb.ToString(), ',(\s*[}\]])', '$1')
            $cfg = $san | ConvertFrom-Json
            $bossName = [string]$cfg.default_agent
            $bossModel = [string]$cfg.agent.$bossName.model
            $subDepth = [string]$cfg.experimental.subagent_depth
            foreach($p in $cfg.agent.PSObject.Properties){
                if ($p.Name -eq 'title' -or $p.Name -eq 'compaction' -or $p.Name -eq $bossName) { continue }
                $m = [string]$p.Value.model
                if (-not $m) { continue }
                $workerModels += $m
                $workerPairs += "$($p.Name)=$m"
            }
            $distinctCount = @($workerModels | Sort-Object -Unique).Count
            $canon = ($bossModel + "|" + $subDepth + "|" + (($workerModels -join ",")))
            $sha = [System.Security.Cryptography.SHA256]::Create(); $bytes=[System.Text.Encoding]::UTF8.GetBytes($canon)
            $rosterHash = ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace "-","").ToLower()
        }
    } catch { Write-Warning "opencode.ps1: fleet parse failed: $($_.Exception.Message)"; $dryExit = 1 }
    $distinctModels = @($workerModels | Where-Object { $_ } | Sort-Object -Unique)
    if (-not $distinctCount) { $distinctCount = $distinctModels.Count }
    $quorumOk = $distinctCount -ge 4
    $bossAgent = $(if ($isDefault) { 'web-lead' } elseif ($isHacker) { 'hacker' } elseif ($isVpn) { 'vpn-lead' } else { 'build (overlay default)' })
    Write-Host "boss agent     : $bossAgent"
    Write-Host "boss model     : $bossModel"
    Write-Host "subagent_depth : $subDepth"
    Write-Host "worker->model  : $($workerPairs -join ', ')"
    Write-Host "distinct models: $distinctCount"
    Write-Host "quorum >=4     : $quorumOk"
    Write-Host "roster hash    : $rosterHash (source=$fleetSource)"
    # cyberstrike-unified.js ref removed (plugin missing/bak invalid).
    Write-Host "persona plugin : $(if ($isDefault) { "$pluginDir\default-orchestrator.js" } elseif ($isHacker) { 'repo: hacker-orchestrator.js + role-stamp.js' } elseif ($isVpn) { 'repo: vpn-orchestrator.js + role-stamp.js' } else { '(none - --pure)' })"
    Write-Host "project plugins: $(if (Test-Path $repoPluginDir) { 'live' } elseif (Test-Path $relocatedRepoPluginDir) { 'disabled' } else { 'missing' })"
    Write-Host "hacker agent   : $(if (Test-Path $localHacker) { $localHacker } else { '(removed)' })"
    Write-Host "isolation      : $(if ($isHacker) { '(none)' } elseif ($isVpn) { 'persona plugins moved out; external skills + CLAUDE.md disabled; project skills live' } elseif ($isDefault) { 'hacker plugins moved out; external skills + CLAUDE.md disabled' } else { '--pure + OPENCODE_DISABLE_EXTERNAL_SKILLS + OPENCODE_DISABLE_CLAUDE_CODE' })"
    Write-Host "bg subagents   : $($env:OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS)"
    $mcpAllowed = if ($isVpn) { $script:VpnMcpNames } else { $script:HackerMcpNames }
    $mcpPlan = if (-not ($isHacker -or $isVpn)) {
        'not registered in this persona'
    } elseif ($MCPOnly) {
        $sel = Resolve-HackerMcpSelection -Items $MCPOnly -Allowed $mcpAllowed
        if ($sel.Unknown.Count -gt 0) {
            $dryExit = 1
            "INVALID selection: $($sel.Unknown -join ', ')"
        } elseif ($sel.Names.Count -eq 0) {
            $dryExit = 1
            'INVALID selection: empty'
        } else {
            "selected for next launch: $($sel.Names -join ', ')"
        }
    } elseif ($MCP) {
        "ENABLED for this session (-MCP, all $($mcpAllowed.Count))"
    } else {
        'paused (pass -MCP or -MCPOnly ...)'
    }
    $mcpLabel = if ($isVpn) { 'vpn MCPs' } else { 'hacker MCPs' }
    Write-Host ("{0,-14}: {1}" -f $mcpLabel, $mcpPlan)
    Write-Host "command        : `"$opencodeExe`" $($opencodeArgs -join ' ')"
    Write-Host "shim guard     : $guardState"
    if (($dryExit -ne 0) -or (-not $bossModel) -or (-not $quorumOk) -or ($workerModels -contains $bossModel)) { $dryExit = 1 }
    exit $dryExit
}

# Opt-in MCP activation. The hacker and vpn overlays ship every MCP server
# paused (enabled=false): no connection at startup and no tool schemas in context.
# -MCP enables the persona's full set (hacker 7, vpn 2); -MCPOnly enables a
# comma-separated subset in the freshly copied live config for this session only.
# The next plain launch re-copies the overlay and returns every server to paused.
if (($isHacker -or $isVpn) -and ($MCP -or $MCPOnly)) {
    try {
        $mcpAllowed = if ($isVpn) { $script:VpnMcpNames } else { $script:HackerMcpNames }
        $mcpLabel = if ($isVpn) { 'vpn' } else { 'hacker' }
        if ($MCPOnly) {
            if ($MCP) { Write-Warning "opencode.ps1: -MCP and -MCPOnly both set; using -MCPOnly" }
            $sel = Resolve-HackerMcpSelection -Items $MCPOnly -Allowed $mcpAllowed
            if ($sel.Unknown.Count -gt 0) {
                Write-Host "opencode.ps1: unknown MCP selection: $($sel.Unknown -join ', '). Valid names: $($mcpAllowed -join ', ')" -ForegroundColor Red
                exit 1
            }
            if ($sel.Names.Count -eq 0) {
                Write-Host "opencode.ps1: -MCPOnly was empty" -ForegroundColor Red
                exit 1
            }
            $result = Set-HackerMcpEnabled -ConfigPath $liveConfig -Names $sel.Names
            if ($result.Missed.Count -gt 0) {
                Write-Host "opencode.ps1: selected MCP(s) not found or already enabled: $($result.Missed -join ', ')" -ForegroundColor Red
                exit 1
            }
            Write-Host "cyberstrike: $($result.Enabled.Count) $mcpLabel MCP server(s) ENABLED for this session (-MCPOnly: $($sel.Names -join ', '))" -ForegroundColor Yellow
        } else {
            $paused = ([regex]::Matches((Get-Content -LiteralPath $liveConfig -Raw), '"enabled"\s*:\s*false')).Count
            if ($paused -ne $mcpAllowed.Count) {
                Write-Warning "opencode.ps1: -MCP expected $($mcpAllowed.Count) paused MCP servers in the $mcpLabel overlay, found $paused; leaving config unchanged"
            } else {
                $result = Set-HackerMcpEnabled -ConfigPath $liveConfig -Names $mcpAllowed
                if ($result.Missed.Count -gt 0) {
                    Write-Warning "opencode.ps1: -MCP could not enable: $($result.Missed -join ', ')"
                } else {
                    Write-Host "cyberstrike: $($result.Enabled.Count) $mcpLabel MCP servers ENABLED for this session (opt-in -MCP)" -ForegroundColor Yellow
                }
            }
        }
    } catch {
        Write-Warning "opencode.ps1: MCP activation failed: $($_.Exception.Message)"
    }
} elseif ($MCP -or $MCPOnly) {
    Write-Warning "opencode.ps1: MCP activation ignored (hacker/vpn personas only; default registers none)"
}

# Auto-prune Ops agents whose pinned model was withdrawn from the catalogue.
# `opencode models` cold-boots the CLI (~20-38s), so only run when the cached model
# list is stale. A fresh cache means zero launch cost. Never fatal.
$pruneScript = "$repoRoot\tools\prune-ops-agents.ps1"
$modelsCache = "$repoRoot\.opencode\cache\models.txt"
$pruneStale = (-not (Test-Path $modelsCache)) -or (((Get-Date) - (Get-Item $modelsCache).LastWriteTime).TotalHours -ge 12)
if ($pruneStale -and (Test-Path $pruneScript)) {
    # This cold-boots `opencode models` (~20-40s). Say so, otherwise the window
    # looks like a dead black screen for the whole wait.
    Write-Host "cyberstrike: refreshing model cache (one-time, ~30s)..." -ForegroundColor DarkGray
    try {
        & powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $pruneScript 2>$null | Out-Null
    } catch {
        Write-Warning "opencode.ps1: ops-agent prune skipped: $($_.Exception.Message)"
    }
}

# DB maintenance used to run HERE, before the TUI: on a 2.3 GB db that is a full
# backup copy + row delete + VACUUM (rewrites the file, ~1x size free), all with
# stdout/stderr redirected to $null. The window stayed pure black for minutes, which
# read as "the CLI is broken". It now runs AFTER the session exits, detached, so the
# TUI paints immediately and the database is still maintained on close.
$dbFile = "$HOME\.local\share\opencode\opencode.db"
$dbThresholdMB = 1500

if ($activeEmail -ne "unknown") {
    Write-Host "==========================================================" -ForegroundColor DarkGray
    Write-Host "  OpenCode Active Account : $activeEmail" -ForegroundColor Green
    Write-Host "  Dashboard (Switch Key)  : http://localhost:8099" -ForegroundColor DarkGray
    Write-Host "==========================================================" -ForegroundColor DarkGray
}

# Ensure the local key dashboard is up. The banner only advertises the URL; without
# this it stays down after a reboot or crash and every launch points at a dead port.
# Probe first so multiple opencode windows do not spawn duplicate servers.
# Opt out with CYBERSTRIKE_NO_DASHBOARD=1.
if ($activeEmail -ne "unknown" -and -not $DryRun -and -not $env:CYBERSTRIKE_NO_DASHBOARD) {
    $dashboardUp = $false
    $tcp = $null
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $async = $tcp.BeginConnect("127.0.0.1", 8099, $null, $null)
        if ($async.AsyncWaitHandle.WaitOne(400)) {
            $tcp.EndConnect($async)
            $dashboardUp = $true
        }
    } catch {
        $dashboardUp = $false
    } finally {
        if ($tcp) { $tcp.Close() }
    }
    if (-not $dashboardUp) {
        $dashboardStart = Join-Path $repoRoot "dashboard\start.ps1"
        if (Test-Path $dashboardStart) {
            Write-Host "cyberstrike: starting key dashboard on http://localhost:8099 ..." -ForegroundColor DarkGray
            try {
                Start-Process -FilePath "powershell.exe" -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $dashboardStart, "-Background") -WindowStyle Hidden | Out-Null
            } catch {
                Write-Warning "opencode.ps1: dashboard auto-start failed: $($_.Exception.Message)"
            }
        }
    }
}

# The TUI's renderer (opentui) does not always disable SGR mouse reporting when it
# exits - Ctrl+C or a hard kill on Windows commonly leaves ?1003h + ?1006h armed.
# Windows Terminal then keeps streaming mouse-move reports to the shell and
# PSReadLine renders them as prompt text, flooding the line with "[<35;53;9M..."
# (upstream: opencode issues #6912, #18901, #20458). Disable every mouse/focus/paste
# mode the TUI can own, restore the cursor and the main screen buffer, then drop the
# reports queued during teardown so they never reach the prompt.
function Restore-ConsoleState {
    if ([Console]::IsOutputRedirected) { return }
    $esc = [char]27
    try {
        [Console]::Write(
            "${esc}[?1000l${esc}[?1002l${esc}[?1003l${esc}[?1005l${esc}[?1006l${esc}[?1015l${esc}[?1016l" +
            "${esc}[?1004l${esc}[?2004l${esc}[?25h${esc}[?1049l"
        )
    } catch {}
    try {
        # Let the terminal apply the disable requests before draining, otherwise
        # reports already in flight land in the prompt after the flush.
        Start-Sleep -Milliseconds 50
        if (-not ("CyberStrike.ConsoleInput" -as [type])) {
            Add-Type -Namespace CyberStrike -Name ConsoleInput -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll")]
public static extern System.IntPtr GetStdHandle(int nStdHandle);
[System.Runtime.InteropServices.DllImport("kernel32.dll")]
public static extern bool FlushConsoleInputBuffer(System.IntPtr hConsoleInput);
'@
        }
        [void][CyberStrike.ConsoleInput]::FlushConsoleInputBuffer([CyberStrike.ConsoleInput]::GetStdHandle(-10))
    } catch {}
}

# The TUI needs a real console on stdin. Piping $input into it makes stdin a pipe and
# the renderer paints nothing. Only forward piped input for non-interactive invocations.
try {
    if ($MyInvocation.ExpectingInput -and $opencodeArgs.Count -gt 0) {
        $input | & $opencodeExe $opencodeArgs
    } else {
        & $opencodeExe $opencodeArgs
    }
} finally {
    # Also runs when Ctrl+C stops the pipeline, which is exactly when the TUI is
    # most likely to have skipped its own terminal cleanup.
    $opencodeExit = $LASTEXITCODE
    Restore-ConsoleState
}

# Detached DB maintenance: wait for opencode to fully release the file, then prune +
# backup + VACUUM in a hidden process. Fire-and-forget so the shell returns at once;
# output goes to .opencode\cache so a failure is diagnosable instead of silent.
if ((Test-Path $dbFile) -and ((Get-Item $dbFile).Length / 1MB) -ge $dbThresholdMB) {
    $maintScript = "$repoRoot\tools\db-maintenance.py"
    $pyExe = (Get-Command python -ErrorAction SilentlyContinue).Source
    if ((Test-Path $maintScript) -and $pyExe) {
        $maintLog = "$repoRoot\.opencode\cache\db-maintenance.log"
        New-Item -ItemType Directory -Force -Path (Split-Path $maintLog) | Out-Null
        try {
            Start-Process -FilePath "powershell" -WindowStyle Hidden -ArgumentList @(
                "-NoProfile", "-Command",
                "Start-Sleep -Seconds 5; & '$pyExe' '$maintScript' --keep 300 --vacuum --backup *> '$maintLog'"
            ) | Out-Null
            Write-Host "cyberstrike: db maintenance queued (background), log: $maintLog" -ForegroundColor DarkGray
        } catch {
            Write-Warning "opencode.ps1: db maintenance skipped: $($_.Exception.Message)"
        }
    }
}

# `opencode upgrade` rewrites the %APPDATA%\npm shims while it runs, so re-arm the guard
# immediately instead of waiting for a later trigger to notice.
if (($opencodeArgs -contains "upgrade") -or ($opencodeArgs -contains "update")) {
    if (Test-Path $shimGuard) {
        try { & $shimGuard -Quiet } catch { Write-Warning "opencode.ps1: shim guard failed: $($_.Exception.Message)" }
    }
}

exit $opencodeExit
