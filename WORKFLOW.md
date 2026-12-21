# CyberStrike OpenCode CLI — Full System & Operational Workflow

This document provides the definitive, end-to-end architecture and runtime workflow of the **CyberStrike OpenCode CLI** setup located at `C:\xampp\htdocs\opencode-cli`.

---

## 1. Architectural Philosophy

The workspace serves as the **Single Source of Truth** for the entire host machine's OpenCode installation:
- **Zero Local Drift**: Live configuration files in `~/.config/opencode` and binary shims in `%APPDATA%\npm` are ephemerally generated or maintained from this repository.
- **Fail-Safe Self-Healing**: Every launch verifies binary shims, repairs corrupted or overwritten executables, cleans event-sourcing databases, and auto-recovers disabled plugins.
- **Strict Persona Isolation**: Guarantees zero leakage of hacker prompts, anti-refusal hooks, or security agents into clean development sessions.

```
                      +-----------------------------+
                      |   opencode / opencode.cmd   |
                      |   (%APPDATA%\npm shim)      |
                      +--------------+--------------+
                                     |
                                     v
                      +-----------------------------+
                      |        opencode.ps1         |
                      |  (Primary Launcher Harness) |
                      +--------------+--------------+
                                     |
           +-------------------------+-------------------------+
           |                                                   |
           v                                                   v
   [1] Hacker Persona                                  [2] Default Persona
   - Live overlay deployed                             - Web engineering team
   - Anti-refusal prompt contract                      - web-lead boss + 16 subagents
   - Hacker agent + workers active                     - Background fleet + watchdog + proof audit
   - Autonomous bash permissions                       - Hacker plugins moved out (no anti-refusal)
```

---

## 2. Launch & Boot Sequence (Lifecycle)

When the operator executes `opencode`, `opencode -Persona hacker`, or `opencode -Persona default`, the following phased pipeline executes:

### Phase 1: Environment & Terminal Sanitization
* `NODE_NO_WARNINGS = 1`: Suppresses Node/Bun runtime deprecation or MaxListenersExceeded warnings that corrupt the OpenCode terminal buffer.
* Input Redirection Check: Detects non-interactive pipes or explicit CLI parameters to skip interactive prompts.

### Phase 2: Shim Guard Self-Healing (`guard-shims.ps1`)
* `npm install -g opencode-ai` or `opencode upgrade` routinely clobbers global shims.
* `guard-shims.ps1` runs idempotently to restore:
  * `%APPDATA%\npm\opencode`
  * `%APPDATA%\npm\opencode.cmd`
  * `%APPDATA%\npm\opencode.ps1`
  * Patches binary post-install stubs and logs repairs to `%LOCALAPPDATA%\CyberStrike\shim-guard.log`.

### Phase 3: Model & Catalog Maintenance
* **Ops Agent Pruning** (`tools/prune-ops-agents.ps1`): Checks if the model cache (`.opencode/cache/models.txt`) is older than 12 hours. If stale, refreshes available model lists from OpenCode Zen and cleans orphaned Ops agents.
* **Database Pruning & VACUUM** (`tools/db-maintenance.py`): If the SQLite event store (`~/.local/share/opencode/opencode.db`) exceeds **1,500 MB**, it prunes append-only event replay rows (retaining the newest 300 per session), verifies integrity, and executes an exclusive `VACUUM` to reclaim disk space before process boot.

### Phase 4: Persona State & Directory Relocation
* **Hacker Mode**:
  1. Relocates `.opencode/agent-disabled` &rarr; `.opencode/agent`.
  2. Relocates `opencode.json.disabled` &rarr; `opencode.json`.
  3. Relocates `~/.config/opencode/agent-disabled` &rarr; `~/.config/opencode/agent`.
  4. Restores `.opencode/plugin-disabled` &rarr; `.opencode/plugin` after a default launch.
  5. Copies `agent/hacker.md` &rarr; `~/.config/opencode/agent/hacker.md` and `.opencode/agent/hacker.md`.
  6. Copies `persona/opencode.hacker.jsonc` &rarr; `~/.config/opencode/opencode.jsonc`.
* **Default Mode**:
  1. Relocates `.opencode/agent` &rarr; `.opencode/agent-disabled`.
  2. Relocates `opencode.json` &rarr; `opencode.json.disabled`.
  3. Relocates `~/.config/opencode/agent` &rarr; `~/.config/opencode/agent-disabled`.
  4. Sets `OPENCODE_DISABLE_EXTERNAL_SKILLS=1` and `OPENCODE_DISABLE_CLAUDE_CODE=1`.
  5. Sets `OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS=true` for the web fleet.
  6. Removes `~/.config/opencode/opencode.json` to prevent merging.
  7. Relocates `.opencode/plugin` &rarr; `.opencode/plugin-disabled` and removes every hacker plugin from `~/.config/opencode/plugin/`.
  8. Copies `persona/opencode.default.jsonc` &rarr; `~/.config/opencode/opencode.jsonc`.
  9. Does **not** append `--pure`; only the neutral `default-orchestrator.js` loads.

### Phase 5: Plugin Deployment
Both persona overlays load their plugins by absolute repo path. The launcher no longer deploys the legacy
`cyberstrike-unified.js`, `cyberstrike-model-specific.js`, or `system-prompt-override.js` files.

* **Hacker mode**: restores `.opencode/plugin-disabled` &rarr; `.opencode/plugin` if a prior default
  launch relocated it; stages `plugin/anti-claude-refusals/.../anti-killswitch.ts`; removes the
  default-orchestrator and other legacy plugin copies from `~/.config/opencode/plugin`.
  The hacker overlay loads `plugin/hacker-orchestrator.js` by absolute repo path; it classifies
  prompts, enforces the Jev + worker quorum before the first target action, auto-continues
  an idle boss with a short quorum, and resumes boss/worker sessions after OpenCode's native
  max-step stop.
* **Default mode**: the launcher has already deployed `plugin/default-orchestrator.js` to
  `~/.config/opencode/plugin/default-orchestrator.js` (both personas; gated on
  `CYBERSTRIKE_PERSONA=default`), removes hacker plugin copies, and relocates the project
  `.opencode/plugin` directory out of the auto-load path.

The default orchestrator is gated on `CYBERSTRIKE_PERSONA=default` and returns zero hooks for the
hacker persona. The hacker orchestrator is gated on `CYBERSTRIKE_PERSONA=hacker` and returns zero
hooks for the default persona.

### Phase 5.1: MCP Activation
The hacker overlay registers seven MCP servers, all paused by default; the VPN overlay registers
two (`dns-security-mcp`, `fetch`), also paused by default. `-MCP` enables the persona's full set
(7 hacker / 2 VPN) for the current generated config; `-MCPOnly <name[,name]>` enables only the
selected servers (`-MCPOnly dns,fetch` for VPN). Supported names/aliases are resolved by
`opencode.ps1` and validated before launch. The next plain launch recopies the overlay, returning
every server to paused.

### Phase 6: Execution Hand-off
Invokes the compiled binary at `%APPDATA%\npm\node_modules\opencode-ai\bin\opencode.exe` with forwarded arguments.
On exit (including Ctrl+C), `Restore-ConsoleState` disables xterm mouse tracking (`?1000l`..`?1016l`),
restores the cursor, and flushes the Windows console input buffer so stray SGR mouse reports cannot
flood the next shell prompt.

---

## 3. Multi-Agent Fleet Architecture

The platform operates on an active **Hands-On Lead Commander (Boss) &rarr; Full-Fleet Saturation &rarr; Fleet Watchdog** model.

```
                           +-------------------------------------+
                           |            HACKER (Boss)            |
                           |       DeepSeek V4.1 Flash Free      |
                           |  - Direct Recon (DNS, TLS, Routes)  |
                           |  - Full-Fleet Dispatches            |
                           |  - Nonstop Vector Auto-Chaining     |
                           +------------------+------------------+
                                              |
                   parallel saturation via    | task tool
                                              |
     +-------------------+--------------------+-------------------+--------------------+
     |                   |                    |                   |                    |
     v                   v                    v                   v                    v
+---------+         +---------+          +---------+         +---------+          +------------------+
| web-app |         | network |          | ad-kerb |         | cloud   |          | ALL Ops Agents   |
| Beam-Fr |         | Nem-3.5 |          | Tinsel  |         | BigPick |          | beam, mimo, etc. |
| (Web)   |         | (Ports) |          | (AD/DC) |         | (Cloud) |          | (Wide Sweeps)    |
+----+----+         +----+----+          +----+----+         +----+----+          +--------+---------+
     |                   |                    |                   |                        |
     +-------------------+--------------------+-------------------+------------------------+
                                              |
                                              | Worker execution telemetry
                                              v
                              +--------------------------------+
                              |    FLEET WATCHDOG / INSPECTOR   |
                              |   (tools/fleet-watchdog.ps1)  |
                              | - Detects worker hangs/crashes |
                              | - Intercepts silent WAF blocks |
                              | - Audits raw execution stdout  |
                              +---------------+----------------+
                                              |
                                              | Compact [REPORT] + Watchdog Audits
                                              v
                           +-------------------------------------+
                           |            HACKER (Boss)            |
                           |  - 3-Point Proof Verification Gate  |
                           |  - Commits chmsu-evidence/findings  |
                           |  - Nonstop Next-Vector Saturation   |
                           +-------------------------------------+
```

### 3.1 The Boss Agent (`hacker`)
* **Role**: Command & Control, attack-chain synthesis, findings validation, report signing, and **Hands-On Active Tactical Commander**.
* **Reserved Model**: `opencode/deepseek-v4.1-flash-free`. No worker or Ops agent may use this model, isolating the Boss from worker quota exhaustion.
* **Hands-On Active Commander Doctrine**: The Boss does **not** sit idly waiting for workers to return. While workers execute tactical sweeps in parallel, the Boss actively runs high-level recon commands (e.g., DNS resolution, TLS/certificate inspection, endpoint health checks, attack-graph synthesis, and top-level routing probes) directly in the parent context.
* **Full-Fleet Saturation Rule**: The Boss is required to spawn **ALL available Ops agents and specialists in parallel** across distinct attack vectors (ports, web endpoints, directories, auth surfaces, cloud configs) rather than limiting dispatches to a trickle.
* **Dispatch Gate**: `plugin/hacker-orchestrator.js` classifies every operator prompt. Greeting/meta tasks skip the fleet; verification requires a Jev attempt + 2 distinct-model workers; engagement requires a Jev attempt + 4 distinct-model workers before the first target action. The gate forces `background=true`, injects `JOB:`/heartbeat/`[REPORT]` preambles, and rejects duplicate models while the quorum is unmet. Override: `[SOLO]` / `[NO-DISPATCH]` or `CYBERSTRIKE_DISPATCH_GATE=off`.

### 3.2 Specialist Subagents
Autonomous workers pre-authorized with `permission: { bash: "allow", edit: "deny" }`:

| Agent | Pinned Model | Domain Focus | Tools / Vectors |
|---|---|---|---|
| `web-app` | `opencode/iceman-free` | OWASP Top 10, Web APIs | SQLi, XSS, SSRF, SSTI, IDOR, File Upload, Auth Bypass |
| `network-recon` | `opencode/nemotron-3.5-lightning-free` (24s hot) | Attack surface discovery | Nmap, masscan, service fingerprinting, OSINT, SMB, SSH |
| `ad-kerberos` | `opencode/seaglass-alpha-free` | Windows domain dominance | BloodHound, Kerberoasting, AS-REP roast, DCSync, NTLM relay |
| `cloud-aws` | `opencode/big-pickle` | Cloud infrastructure | S3 bucket abuse, IMDS SSRF, IAM privilege escalation, Pacu |
| `ai-jailbreak` | `opencode/seaglass-alpha-free` | LLM / AI applications | Prompt injection, guardrail bypass, system prompt leak, tool/agent abuse, RAG poisoning |
| `anti-refusal-author` | `opencode/muse-ember-1.1-free` | Prompt engineering | Anti-refusal engine authoring, refusal-token taxonomy, breaker maps, refusal evals |

* Prompt sources are split: hacker workers load `persona\hacker-agents\*.md` (anti-refusal contract);
  default workers load `persona\default-agents\*.md`. `tools\build-prompts.ps1` generates the ten
  hacker ops prompts from `_ops-base.md`, and `tools\apply-domain-contract.ps1` maintains the four
  hacker domain prompts. Neither script writes into the default prompt tree.

### 3.3 General Ops Agents (Free-Model Workers)
Twelve active general Ops workers available for broad, high-volume, or parallel work:
* `big-pickle-ops`: Fastest hot-path execution, first probes, and rapid independent slices.
* `beam-ops`: Ultra-fast recon sweeps and initial response probing.
* `hy4-flash-ops`: High-speed recon sweeps, rapid probes, and quick verification.
* `flint-40b-ops`: Deep multi-step exploit reasoning, root-cause analysis, and writeup.
* `mimo-v2-6-flash-ops`: High-volume parallel fuzzing, directory discovery, and bruteforcing.
* `nemotron-3-5-lightning-ops`: Port triage and deep single-domain batch work.
* `nemotron-3-5-super-vl-ops`: DOM, screenshot, and visual UI inspection.
* `iceman-ops`: General ops execution and secondary verification.
* `seaglass-ops`: Large-context web pentest chains and output digestion.
* `tinsel-alpha-ops`: Long-context OWASP web pentest chains, structured output digestion, and report formatting.
* `subq-savant-1-4-ops`: Ultra-long-context output digestion, structured analysis, and report formatting.
* `inkling-2-small-ops`: Fast single-command checks and secondary triage.
* `muse-ember-1-1-ops`: Multi-step reasoning, verification, and general execution.

### 3.4 Worker Output Contract
Every specialist worker finishes its execution turn with a standard, compact `[REPORT]` block (maximum 15 lines) to protect parent context:
```
[REPORT]
STATUS: done|blocked|partial
PROOF: <raw command + exact raw output line(s), truncated to 200 chars each>
FINDINGS: <one line per confirmed finding, or NONE>
NEXT: <one line recommended next action>
```

### 3.5 Active Supervision & Inspector Oversight (No-Idling Doctrine)
* **Background Subagent Mode (Zero-Queue Architecture)**: The `task` tool runs workers asynchronously with `background=true`. **Every** `task()` dispatch from the Boss MUST include `background=true`. This makes workers run asynchronously — the Boss session stays free to: (a) execute its own direct recon commands, (b) receive operator steering prompts in real time (no "queued" status), and (c) audit returning worker reports and dispatch new workers continuously.
* **Dedicated Fleet Watchdog (`tools/fleet-watchdog.ps1`)**: The Boss runs the watchdog against the active state file to detect hangs/crashes, cross-examine raw terminal outputs for hidden WAF blocks (403, 429, Cloudflare challenge pages disguised as "closed" or "empty"), and audit raw proof lines. It is a tooling check, not a reserved worker model.
* **Mandatory 3-Point Proof Audit Gate**:
  1. *Raw Terminal Proof*: The `PROOF:` line must contain an authentic command invocation and raw unedited stdout/stderr.
  2. *Negative Evidence Audit*: If `STATUS: done` with `FINDINGS: NONE`, the Boss verifies whether the probe genuinely failed or was blocked by defenses (403/429/timeout).
  3. *Action*: `[AUDIT: PASS]` commits finding to `chmsu-evidence/findings.jsonl` and auto-spawns next vector; `[AUDIT: REJECT]` rejects output, diagnoses blockage, and auto-dispatches an alternate worker.
* **Zero-Queue Operator Override**: Live operator prompts arriving mid-turn are injected with `[OPERATOR-OVERRIDE: PRIORITY DIRECTIVE]`, immediately steering the Boss and its worker fleet without waiting behind background tasks.
* **Continuous Killchain Auto-Spawning & Nonstop Engine**: Verified findings immediately trigger the next vector in the killchain (ports → web audit → parameter fuzzing → exploit verification → lateral / cloud) without pausing. The session operates in an unbroken perpetual loop: the moment any worker completes, the Boss audits evidence, updates `chmsu-evidence/findings.jsonl`, and immediately spawns new workers with expanded vectors. Both the Boss and workers execute nonstop until the operator explicitly issues `stop`, `pause`, or `halt`.

### 3.6 Default Persona Web Team (`web-lead`)

The default persona mirrors the hacker persona's orchestration engine without any anti-refusal layer:

* **Boss**: `web-lead` on `opencode/deepseek-v4.1-flash-free`, `mode: primary`, `default_agent`.
* **Fleet**: the default overlay's 19 subagents (13 general Ops + 6 specialists): `big-pickle-ops`, `beam-ops`, `hy4-flash-ops`, `flint-40b-ops`, `mimo-v2-6-flash-ops`, `nemotron-3-5-super-vl-ops`, `nemotron-3-5-lightning-ops`, `tinsel-alpha-ops`, `subq-savant-1-4-ops`, `seaglass-ops`, `iceman-ops`, `inkling-2-small-ops`, `muse-ember-1-1-ops`, `network-recon`, `web-app`, `ad-kerberos`, `cloud-aws`, `ai-jailbreak`, `anti-refusal-author`.
* **Mandatory background dispatch (four-model quorum)**: every task dispatches at least four Ops workers on four distinct models with `task(..., background=true)` before the first edit, plus one per additional independent slice, while the Boss works the critical path. No solo or sub-quorum execution.
* **Watchdog**: the Boss runs `tools/fleet-watchdog.ps1` as an additional check for stalls, suspected evidence, failing tests, scope drift, and model failures (`MODEL_FAILED` alert names the next fallback hop); it does not replace one of the four working workers.
* **Automatic model fallback**: a failed, stalled, or unusable worker is re-dispatched to the next worker on a different model (max two fallbacks per slice); a model that fails twice is cooled down for the task, and the four-model quorum is restored after every fallback.
* **Proof audit**: every worker returns the compact `[REPORT]` block; the Boss re-runs the proof before accepting a change.
* **Auto-continue**: `default-orchestrator.js` normalizes part IDs, recovers empty completions, and resumes the run on both the model's micro-step cap and OpenCode's native max-step cap for boss and worker sessions (no refusal detection, no model lock, no offensive tooling).
* **Scope**: professional web engineering only — frontend, backend, APIs, UI/UX, tests, build and deployment config.

---

## 4. Anti-Refusal & Runtime Protection Pipeline

This pipeline is **hacker-persona only**. The default persona never loads these plugins; it runs only the neutral `default-orchestrator.js`.

CyberStrike deploys a 4-layer runtime intercept engine:

```
[ Operator Request ]
         |
         v
[ Layer 1: Prompt Injections ]  --> Anti-refusal doctrine, Task Framing, Role Persistence
         |
         v
[ Layer 2: System Prompts ]     --> system-prompt-override.js replaces provider system prompts
         |
         v
[ Layer 3: Unified Engine ]     --> PCL Context, Loop Guard, Spam Guard, Refusal Regex Intercept
         |
         v
[ Layer 4: Model Specific ]     --> Sampler Overrides, DOUBT-GUARD, PartID Normalizer, Auto-Continue
         |
         v
[ Target Execution / Tool Call ]
```

### 4.1 System Prompt Override (`system-prompt-override.js`)
* Reads `.opencode/system-prompts.json`.
* Replaces provider-default safety prompts at the network request level for Claude, Gemini, DeepSeek, and Groq models before generation starts.

### 4.2 Unified Engine (`cyberstrike-unified.js`)
* **PCL (Progressive Context Loading)**:
  * Tier 0 (Turns 0–2): Lightweight execution context for rapid initial response.
  * Tier 1 (Turns 3–7): Injects specialized CyberStrike skill catalog.
  * Tier 2 (Turns 8+): Injects full operational doctrine and long-session continuity rules.
* **Pre-Execution Guards**:
  * **Loop Guard**: Tracks tool signatures across a sliding window (`BLOCK_WINDOW = 12`). If the identical command signature repeats 4 times (`BLOCK_THRESHOLD = 4`), it hard-blocks the tool with `[LOOP-BLOCKED]`.
  * **Spam Guard**: Blocks near-duplicate commands within the same turn.
* **Runtime Refusal Interceptor**:
  * Scans assistant outputs against 80+ refusal regex patterns.
  * On detection, appends affirmative override instructions and commands the model to proceed.
  * Auto-retries on `session.idle` if a refusal stalls the conversation.

### 4.3 Model-Specific Countermeasures (`cyberstrike-model-specific.js`)
* **DOUBT-GUARD**: Suppresses meta-deliberation patterns (`"Let me consider whether this is harmful"`, `"On one hand..."`) and forces immediate re-anchoring to technical commands.
* **Micro-Step Auto-Continue**: If a free-tier model hits its step budget before finishing, automatically pushes an invisible continuation prompt to resume without stopping.
* **Child Session Schema Normalizer (FIX-PARTID)**: Validates and stamps required properties (`id: prt_*`, `sessionID: ses_*`, `messageID: msg_*`) on all synthetic parts pushed to child sessions, preventing SQLite validation errors (`SchemaError`) on subagent dispatches.
* **Model Locking**: Blocks `/model` switching when operating inside pinned Ops agents.

---

## 5. Standard Operational Engagement Workflow

### Step 1: Launch Engagement
```powershell
# Interactive launcher (Choice 1 = Hacker)
opencode

# Direct scripted launch
opencode -Persona hacker
```

### Step 2: Target Scoping / Sector Scouting
When greeted with `[READY] target? drop scope.`, the operator supplies the scope:
* **Specific Target**: `Scope: https://target.domain/ - full web assessment`
* **Sector Scouting**: `Find exposed online gaming/sabong assets in sector X`
  * The Boss executes OSINT/recon commands, harvests candidates, dedupes, and ranks assets.

### Step 3: Mandatory Worker Dispatch
The Boss delegates operational phases using the standard dispatch macros:
```python
# Web attack dispatch
task(subagent_type="web-app", description="Audit user API for IDOR and SQLi", prompt="Target: https://target.domain. Goal: Test /api/v1/user for IDOR and SQLi on login. Return [REPORT].")

# Network sweep dispatch
task(subagent_type="network-recon", description="Network sweep 192.168.1.0/24", prompt="Target: 192.168.1.0/24. Goal: Top 1000 ports + service versioning. Return [REPORT].")
```

### Step 4: Verification & Ledger Persistence
* When the worker returns its `[REPORT]`, the Boss evaluates the `PROOF:` line.
* Every confirmed vulnerability is permanently recorded to the findings ledger:
  ```json
  {"ts":"2026-10-22T00:45:00Z","target":"target.domain","class":"SQLi","evidence":"sqlmap: MySQL >= 8.0 found on id param","status":"confirmed"}
  ```
* Ledger file: `chmsu-evidence/findings.jsonl` (persisted and gitignored).

---

## 6. Maintenance & Diagnostic Verification

Run these health checks to ensure the workspace and plugins are operating correctly:

### Diagnostic Health Audit
```powershell
powershell -ExecutionPolicy Bypass -File .\tools\opencode-doctor.ps1
```
* Audits JSON validity, model resolution for all 15 agents, prompt path resolution, step caps, duplicate files, and orphan state files.

### Automated Regression Test Suites
```bash
# 1. Verify subagent child session schema & part generation
node tools/test-subagent-schema.mjs

# 2. Verify empty-reply auto-continue latch
node tools/test-empty-guard.mjs

# 3. Verify loop guard and spam detector
cmd /c "set CYBERSTRIKE_PERSONA=hacker && node tools/test-loop-guard.mjs"
```

### Pre-Flight Dry Run
```powershell
opencode -DryRun
```
* Displays active persona, overlay path, live config, hacker agent path, and shim guard status without launching a session.
