# opencode-cli

Single source of truth for this machine's opencode CLI configuration
(hacker persona + default ops persona).

> **Termux / Android:** use `opencode.sh` (the `opencode` command is symlinked to
> it). It mirrors `opencode.ps1` with Termux path rewriting. See [TERMUX.md](TERMUX.md).

## Why this folder exists

Originally lived in the Windows Temp folder, which Windows can clear at any
time. Moved to C:\xampp\htdocs\opencode-cli on 2026-09-25 so the setup is permanent.

## What reads it

`C:\xampp\htdocs\opencode-cli\opencode.ps1` Ã¢â‚¬â€ the launcher, invoked by the `opencode` shim on PATH.
On EVERY launch it regenerates the live config from this folder:

    persona\opencode.hacker.jsonc    ->  ~\.config\opencode\opencode.jsonc      (hacker)
    persona\opencode.default.jsonc   ->  ~\.config\opencode\opencode.jsonc      (default)
    agent\hacker.md                  ->  ~\.config\opencode\agent\hacker.md
                                         .opencode\agent\hacker.md (project copy)
    plugin\default-orchestrator.js   ->  ~\.config\opencode\plugin\default-orchestrator.js
                                         (both personas; gated on CYBERSTRIKE_PERSONA=default)
    plugin\hacker-orchestrator.js    ->  loaded by persona\opencode.hacker.jsonc
                                         (hacker only; gated on CYBERSTRIKE_PERSONA=hacker)

Edit files HERE. Never edit the generated copies above Ã¢â‚¬â€ they are overwritten on
every launch.

## Layout

| path                              | purpose                                          |
|-----------------------------------|--------------------------------------------------|
| `persona\opencode.hacker.jsonc`   | hacker overlay: default_agent, model, instructions |
| `persona\opencode.default.jsonc`  | default ops overlay: `web-lead` boss + Ops workers + specialists |
| `persona\default-agents\`         | default persona worker/boss prompts |
| `persona\hacker-agents\`          | hacker-only worker prompts, anti-refusal contract, and generator templates |
| `plugin\default-orchestrator.js`  | neutral auto-continue / part-ID plugin for the default persona |
| `plugin\hacker-orchestrator.js`   | hacker dispatch gate: prompt classification, Jev, worker quorum, idle + native max-step continuation |
| `agent\hacker.md`                 | the hacker agent prompt                          |
| `cyberstrike\hacker-persona.md`   | persona instructions                             |
| `cyberstrike-prompt.md`           | operator instructions                            |
| `cyberstrike\cyberstrike.json`    | live CyberStrike config: 15 providers, models, plugins (gitignored) |
| `cyberstrike\opencode-key.txt`    | YOUR opencode.ai/zen API key, alone in its own file (gitignored) |
| `cyberstrike\*.example.*`         | committed redacted templates for the two live files above |
| `.opencode\`                      | project config: prompts, plugins, system-prompts.json, skills |
| `plugin\`, `skills\`              | plugin and skill sources                         |
| `tools\fleet-audit.ps1`           | deterministic [REPORT] auditor (schema, proof, duplicates, blocked negatives) |
| `tools\test-rollout.ps1`          | end-to-end fleet/launcher/prompt-isolation gate |
| `tools\jev.ps1`                   | Jev 1.13 decision-model caller (noul/choice/score) via OpenCode Zen |
| `tools\fleet-job.ps1`             | register a fleet job (TaskId, Target, Slice) in the fleet ledger |
| `tools\fleet-heartbeat.ps1`       | append START/STEP/DONE/LIMIT/ERROR heartbeat events for a task id |
| `tools\fleet-progress-watchdog.ps1` | detect stalls, LIMIT stops, and ERRORs; write boss alerts/inbox/health; trigger fallback |
| `tools\start-fleet-progress-watchdog.ps1` | start/stop the progress watchdog as a background process |
| `tools\fleet-boss-report.ps1`     | per-turn boss readout of unresolved fleet alerts (exit 0 = action needed) |
| `tools\fleet-fallback.ps1`        | record/execute a fallback re-dispatch for a stalled task |

Full categorized index of all 45+ top-level scripts: [tools\README.md](tools\README.md).

## Commands

    opencode                          # persona menu (or last chosen)
    opencode -Persona hacker          # anti-refusal wrapper + hacker agent
    opencode -Persona hacker -MCP     # enable all 7 hacker MCPs (heavy)
    opencode -Persona hacker -MCPOnly cve-mcp,operant-mcp
    opencode -Persona vpn -MCPOnly dns,fetch   # enable the 2 vpn MCPs (heavy)
    opencode -Persona default         # web-lead boss + full Ops fleet
    opencode -DryRun                  # show the resolved persona state (swap still runs)
    opencode debug config             # resolved configuration
    opencode debug agent hacker       # resolved agent prompt
    powershell -File tools\test-rollout.ps1   # fleet + launcher + prompt-isolation gate

## Tooling

`tools\` holds the fleet, evidence, recon, and helper scripts. See
[tools\README.md](tools\README.md) for the full categorized index. Key entries:

| script | purpose |
|---|---|
| `tools\jev.ps1` | Jev 1.13 (System One decision model) caller: `-State` + typed questions (`noul`/`choice`/`score`); key resolution: `-Key` -> `$env:OPENCODE_API_KEY` -> active account in `~\.config\opencode\opencode-accounts.json`; `-ViaProxy` routes through the dashboard proxy (127.0.0.1:8099) with 429 key rotation; 5-minute response cache and 429 backoff (`-NoCache`, `-Force`) |
| `tools\fleet-job.ps1` | register a fleet job (TaskId, Target, Slice) in the piso-evidence\fleet ledger |
| `tools\fleet-heartbeat.ps1` | append START/STEP/DONE/LIMIT/ERROR heartbeat events for a task id |
| `tools\fleet-progress-watchdog.ps1` | detect stalls, LIMIT stops, and ERRORs; write boss alerts/inbox/health; trigger fallback |
| `tools\start-fleet-progress-watchdog.ps1` | start/stop the progress watchdog as a background process |
| `tools\fleet-boss-report.ps1` | per-turn boss readout of unresolved fleet alerts (exit 0 = action needed) |
| `tools\fleet-fallback.ps1` | record/execute a fallback re-dispatch for a stalled task |

## Hacker MCPs

Seven security MCPs are registered in `persona\opencode.hacker.jsonc` and paused
(`enabled: false`) by default: `cve-mcp`, `darknet-mcp-server`, `dns-security-mcp`,
`osint-mcp-server`, `supply-chain-mcp-server`, `operant-mcp`, and `hackbrowser`.
`-MCP` enables all seven for one session; `-MCPOnly` enables a comma-separated
subset and leaves the rest paused. Both flags affect only the generated live
config, so the next normal launch returns to a paused state.

Enable a focused web loadout:

    opencode -Persona hacker -MCPOnly cve-mcp,operant-mcp,hackbrowser

Aliases such as `cve`, `dns`, `osint`, `supply`, `darknet`, `operant`, and
`browser` are accepted. All seven expose roughly 344 tools; enabling only the
MCPs needed for the current target keeps tool selection and context overhead down.

`hackbrowser` runs under Bun and requires Firefox. On this Windows host the installed
package's `dist/src/browser/launcher.js` has a local win32 Firefox lookup patch; reinstall
of that npm package removes the patch and it must be reapplied before the MCP can launch.

## VPN MCPs

Two MCP servers are registered in `persona\opencode.vpn.jsonc` and paused
(`enabled: false`) by default: `dns-security-mcp` (104 tools, ~16K tokens of
tool schema) and `fetch` (1 tool, needs `uvx`). `-MCP` enables both for one
session; `-MCPOnly dns,fetch` enables a subset. The next plain launch recopies
the overlay and pauses them again.

## Default persona

`default` runs the full-spectrum operations workflow: the `web-lead` boss
(`opencode/deepseek-v4.1-flash-free`) runs baseline recon itself, saturates the
Ops fleet in the background on distinct models, audits every worker's proof before accepting a finding,
and auto-re-dispatches a failing worker down its model fallback chain. The fleet
is 11 Ops workers plus `network-recon`, `web-app`, `ad-kerberos`, `cloud-aws`, `ai-jailbreak`, and
`anti-refusal-author` specialists. The launcher relocates the hacker plugins, hacker agent MDs, and the
project-level hacker config out of both auto-load paths, then deploys only
`default-orchestrator.js`, which adds part-ID normalization, empty-completion
recovery, and native max-step auto-continue for boss and worker sessions. All anti-refusal contracts and the web-target
pentest mandate live only under `persona\hacker-agents`; the default tree uses
neutral `persona\default-agents` prompts, including Seaglass and MiniMax.

### Boss-only limit recovery

The shared dashboard proxy (`http://127.0.0.1:8099`) performs limit recovery only
for the two persona bosses (`web-lead` and `hacker`, both
`opencode/deepseek-v4.1-flash-free`). Workers and subagents always pass
429/5xx through: their limits never switch the active API key,
and there is no config knob to opt in (`transientKeyFailover: "boss"`). The jev decision model (`/v1/systemone`,
`opencode/jev-1.13-free`) is auxiliary: it never consumes recovery and falls
back to `tools\jev.ps1`. Config lives in `~/.config/opencode/recovery.json`
(`bossModels`, `auxModels`, `transientKeyFailover`, `deadKeyFailover`) and
hot-reloads on save; dashboard code changes need a dashboard restart. Dead-key
switching (401/403) defaults to `deadKeyFailover: "all"` because rotating a dead
credential is key hygiene, not limit recovery.

When `routerRestartOnLimit` is true, a boss **free-usage limit** also reboots the
PLDT ONT and reconnects the Wi-Fi after the key switch. The trigger is
single-flight, cooldown-guarded (`routerRestartCooldownMs`), and strictly
boss-only: worker/aux limits never reach it, even with the legacy
`bossOnly: false` key-recovery path. The boss request is held through the
restart and for `reconnectHoldMs` (probe interval `reconnectProbeMs`, capped at
240s from the trigger to stay under Bun's 255s idle timeout), then retried on
the new key. Set `holdForReconnect: false` to return immediately and let the
client retry. Cooldown state persists in
`~/.config/opencode/router-restart.json`; `requestRecoveryBudgetMs` must be
larger than the expected reboot time (600000 is the live value).

Router credentials are never stored in the repo. Set `ROUTER_PASSWORD` (and
optionally `ROUTER_USERNAME`) or create
`~/.config/opencode/router-credentials.json` with `{"password":"..."}`;
`ROUTER_CREDENTIALS_FILE` overrides the path. If neither is present the
restart fails closed with a clear status error and the key switch still stands.

During the hold the TUI stays in its normal loading state: the proxy keeps the
HTTP request open and does not return an error. When Wi-Fi is back, the proxy
retries the same request on the new key and returns the response. If the reboot
exceeds the 240s cap, the request returns a retryable error; the key switch and
cooldown state are already persisted. The delayed-reboot test in
`dashboard/test/recovery-router-e2e.ts` proves the request is held across the
router drop and then succeeds.

## Hacker dispatch gate

`plugin\hacker-orchestrator.js` is loaded only by the hacker overlay. It classifies
each operator prompt before any target action:

| Class | Jev | Workers before first target action |
|---|---|---|
| Greeting / meta | optional | 0 |
| Verification | 1 attempt | 2 on 2 distinct models |
| Engagement | 1 attempt | 4 on 4 distinct models |

The gate blocks the first target `bash`/`webfetch` until the quorum is met,
forces every `task()` to `background=true`, injects `JOB:`, heartbeat, and
`[REPORT]` preambles, auto-continues an idle boss when the quorum is short, and resumes boss/worker sessions after OpenCode's native max-step stop.
Jev is attempt-based: a 429 is acceptable once `[JEV: SKIPPED] <reason>` is
logged. Override with `[SOLO]` / `[NO-DISPATCH]` in the operator prompt or
`CYBERSTRIKE_DISPATCH_GATE=off` in the environment. Regression coverage:
`node tools\test-hacker-gate.mjs`. The module exports only its default function;
opencode's plugin loader rejects any additional non-function export, so the test
helpers hang off that function.

## The opencode API key lives in its own file

The `opencode` provider key is NOT stored inline in `cyberstrike.json`. It sits in a
one-line file next to it, and the config points at it with CyberStrike's `{file:}`
template (resolved by `packages/cyberstrike/src/config/config.ts`, path relative to
the config file, contents trimmed):

    ~\.config\cyberstrike\opencode-key.txt          <- sk-...  (real key, gitignored)
    ~\.config\cyberstrike\cyberstrike.json         "apiKey": "{file:./opencode-key.txt}"

Rotate the key by editing that one file Ã¢â‚¬â€ `cyberstrike.json` never has to change.
Committed template: `cyberstrike\opencode-key.example.txt`.

The other 14 providers keep their keys inline in `cyberstrike.json` (that file is
gitignored; only the redacted `cyberstrike.example.json` is committed).


## Not committed / not in git

- Account token stores (`opencode-accounts.json`, `antigravity-accounts.json`, `auth.json`)
- Provider `apiKey` values: `cyberstrike/cyberstrike.json` and `cyberstrike/opencode-key.txt`
- `node_modules`, lockfiles, local database

## Rollback

Earlier launcher backups remain in: `C:\cyberstrike\opencode.ps1.bak-tree-*`
