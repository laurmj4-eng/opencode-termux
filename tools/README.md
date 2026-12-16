# tools\ — script index

Categorized index of the top-level scripts in `tools\`. Every path below was
verified with `Test-Path` on 2026-11-15. Purposes come from each script's
`.SYNOPSIS` or header comment; scripts without one are marked
"(no synopsis; see file)". Subdirectories (e.g. `tools\oh-my-open-pentest\`)
are not indexed here.

## Verification gates

Run every green gate with `npm test`. Individual gates:

| command | covers |
|---|---|
| `npm run test:matrix` | routing quorum matrix (5/5) |
| `npm run test:fleet` | fleet contract, fallbacks, boss policy (15/15) |
| `npm run test:roster` | roster, overlay, routing, and fallback-table consistency (43/43) |
| `npm run test:hacker-gate` | dispatch gate: classification, Jev log, quorum, duplicates, idle |
| `npm run test:orchestrator` | default orchestrator gate + native max-step recovery |
| `npm run test:rollout` | launcher/overlay rollout (29/29) |
| `npm run test:audit` | fleet-audit gate + Jev switches (29/29) |
| `npm run test:jev` | Jev response cache, 429 backoff, `-NoCache`/`-Force` |
| `npm run test:web-persona` | skill pack + persona overlays |
| `npm run test:subagent` | child-session part schema |

## Fleet audit & watchdog

| script | purpose | example |
|---|---|---|
| `fleet-audit.ps1` | deterministic [REPORT] auditor (schema, proof, duplicates, blocked negatives) | `powershell -File tools\fleet-audit.ps1 -Report report.md -Json` |
| `fleet-job.ps1` | register a fleet job (TaskId, Target, Slice) in the piso-evidence\fleet ledger | `powershell -File tools\fleet-job.ps1 -TaskId job-1 -Target 10.0.0.5 -Slice "recon"` |
| `fleet-heartbeat.ps1` | append START/STEP/DONE/LIMIT/ERROR heartbeat events for a task id | `powershell -File tools\fleet-heartbeat.ps1 -TaskId job-1 -Event START -Objective "recon"` |
| `fleet-progress-watchdog.ps1` | detect stalls, LIMIT stops, and ERRORs; write boss alerts/inbox/health; trigger fallback | `powershell -File tools\fleet-progress-watchdog.ps1 -Once` |
| `start-fleet-progress-watchdog.ps1` | start/stop the progress watchdog as a background process | `powershell -File tools\start-fleet-progress-watchdog.ps1` |
| `fleet-boss-report.ps1` | per-turn boss readout of unresolved fleet alerts (exit 0 = action needed) | `powershell -File tools\fleet-boss-report.ps1 -Persona hacker` |
| `fleet-fallback.ps1` | record/execute a fallback re-dispatch for a stalled task | `powershell -File tools\fleet-fallback.ps1 -TaskId job-1 -Progress "step 3"` |
| `fleet-watchdog.ps1` | check fleet state file against timeout, emit JSON status | `powershell -File tools\fleet-watchdog.ps1 -StatePath state.json -Json` |
| `fallback-ledger.ps1` | append/read the fallback ledger (param -> env -> default path) | `powershell -File tools\fallback-ledger.ps1 -Read` |
| `fleet-quota.ps1` | provider-wide quota circuit breaker: set/get/clear the hold, exit 0 active / 1 inactive | `powershell -File tools\fleet-quota.ps1 -Get` |
| `fleet-quota-watch.ps1` | tail opencode's own log for free-usage errors; map session/agent to job; set the hold | `powershell -File tools\fleet-quota-watch.ps1 -Json` |

### Provider quota circuit breaker

A worker frozen in opencode's TUI "Retry Error / Free usage exceeded" dialog never writes
`LIMIT` or `ERROR` to its `.progress` file, so the watchdog used to see only a silent stall.
`fleet-quota-watch.ps1` tails `~/.local/share/opencode/log/opencode.log` (override with
`-LogPath` / `$env:OPENCODE_LOG`) and writes `provider-quota.json` next to the fleet ledger.
`fleet-job.ps1` exits 4 (`PROVIDER_QUOTA_ACTIVE`) and `fleet-fallback.ps1` exits 3
(`[BLOCKED] provider quota active`) while the window is open. The watchdog holds fallbacks
without burning attempts and never cools the collateral models. The window is provider-wide:
retry after it expires or rotate the key/IP. `-SkipQuotaCheck` is the explicit override on
both dispatch and fallback. Preflight hits stamp the same file with `source=preflight`.
The log watcher holds for 15 minutes with a 10-minute lookback by default
(`-QuotaTtlMinutes` / `-QuotaLookbackMinutes`): free-tier limits are often transient, and
every new hit re-arms the window. A single stale hit from before a watchdog restart does
not re-block the fleet beyond that window.

## Reporting & evidence

| script | purpose | example |
|---|---|---|
| `mission-report.ps1` | deterministic findings.jsonl -> markdown report generator | `powershell -File tools\mission-report.ps1 -Findings findings.jsonl` |
| `redact-evidence.ps1` | P0 evidence redaction pass 2: value regexes applied to every string recursively | `powershell -File tools\redact-evidence.ps1 -InPath evidence.json -OutPath evidence.redacted.json` |

## Recon & targeting

| script | purpose | example |
|---|---|---|
| `enum.cmd` | web target fingerprint + path probe (curl/nslookup/findstr, Windows built-ins) | `cmd /c tools\enum.cmd https://target/` |
| `recon-refresh.ps1` | periodic recon -> `.opencode/recon/<host>.md` cache, optional scheduled-task registration | `powershell -File tools\recon-refresh.ps1 10.0.0.5 -Register` |
| `ad_path.sh` | Active Directory attack chain: AS-REP roast -> crack -> SPN roast -> secretsdump (impacket + hashcat) | `bash tools/ad_path.sh <user>@<dc>` |
| `jwt_pwn.sh` | JWT attack orchestrator: decode -> fingerprint alg -> crack secret -> forge admin -> replay (jwt_tool) | `bash tools/jwt_pwn.sh <JWT>` |
| `shellgen.py` | webshell + reverse shell generator (php/aspx/jsp variants) | `python tools/shellgen.py webshell php` |
| `mac-changer.ps1` | CyberStrike MAC address changer (set/random/show per interface) | `powershell -File tools\mac-changer.ps1 -Interface "Ethernet" -Random` |
| `mac-change.bat` | admin-elevating wrapper for mac-changer.ps1 | `tools\mac-change.bat` |
| `ip-rotate.ps1` | egress IP rotation for the Cloudflare WARP tunnel | `powershell -File tools\ip-rotate.ps1 -Attempts 3` |

## Identity / keys / rotation

| script | purpose | example |
|---|---|---|
| `jev.ps1` | call Jev 1.13 (System One decision model) through OpenCode Zen — see full section below | `powershell -File tools\jev.ps1 -State "..." -Questions '{...}'` |
| `agy-autoswitch.ps1` | automatic agy account rotation across the Antigravity pool | `powershell -File tools\agy-autoswitch.ps1 -IfBelow 0.1` |
| `agy-quota-refresh.ps1` | pull LIVE quota for every pool account and write it to the dashboard | `powershell -File tools\agy-quota-refresh.ps1 -All` |
| `agy-wrap.ps1` | CyberStrike anti-refusal wrapper for the agy CLI | `powershell -File tools\agy-wrap.ps1 -Prompt "task"` |
| `agy-operator.ps1` | agy CLI launcher: operator agent as default | `powershell -File tools\agy-operator.ps1 --print "task"` |
| `agy-claude-ops.ps1` | agy CLI launcher: Claude-Ops agent (unique anti-refusal) | `powershell -File tools\agy-claude-ops.ps1 --print "task"` |
| `agy-gemini-ops.ps1` | agy CLI launcher: Gemini-Ops agent (fast low tier, unique anti-refusal) | `powershell -File tools\agy-gemini-ops.ps1 --print "task"` |
| `agy-chat.ps1` | per-turn agy driver: every turn runs on the healthiest account | `powershell -File tools\agy-chat.ps1` |
| `agy-theme.ps1` | agy shared visual layer: banner, palette, status tags | `powershell -File tools\agy-theme.ps1` |

## Dashboard / proxy helpers

| script | purpose | example |
|---|---|---|
| `agy-dash.ps1` | agy pool dashboard: account rotation + Gemini/Claude remaining quota | `powershell -File tools\agy-dash.ps1 -Port 8099` |
| `agy-dash-open.ps1` | ensure the agy pool dashboard is running, then open it | `powershell -File tools\agy-dash-open.ps1` |
| `opencode-web-supervisor.ps1` | keep the opencode web backend alive on http://127.0.0.1:4096, auto-restart on death | `powershell -File tools\opencode-web-supervisor.ps1` |

## Validation & tests

| script | purpose | example |
|---|---|---|
| `test-rollout.ps1` | end-to-end fleet/launcher/prompt-isolation gate | `powershell -File tools\test-rollout.ps1` |
| `test-audit-gate.ps1` | functional test for fleet-audit.ps1 (temp-dir based) | `powershell -File tools\test-audit-gate.ps1` |
| `test-fleet.mjs` | validates the fleet overlay against the models cache (`node tools\test-fleet.mjs`) | `node tools\test-fleet.mjs` |
| `test-fleet-progress-watchdog.ps1` | functional test for heartbeat/job/watchdog/fallback/launcher chain | `powershell -File tools\test-fleet-progress-watchdog.ps1` |
| `test-fleet-quota.ps1` | quota lifecycle, log watcher, dispatch/fallback holds, model-cooling suppression, boss surface | `powershell -File tools\test-fleet-quota.ps1` |
| `test-watchdog.ps1` | functional test for fleet-watchdog.ps1 | `powershell -File tools\test-watchdog.ps1` |
| `test-empty-guard.mjs` | functional test for the empty-completion guard plugin | `node tools\test-empty-guard.mjs` |
| `test-loop-guard.mjs` | functional test for the anti-loop guard plugin | `node tools\test-loop-guard.mjs` |
| `test-subagent-schema.mjs` | schema test for unified + model-specific plugins | `node tools\test-subagent-schema.mjs` |
| `test-web-dev-standards.mjs` | functional test for plugin/web-dev-standards.js | `node tools\test-web-dev-standards.mjs` |
| `validate-matrix.mjs` | validates persona/routing-matrix.json against the overlay | `node tools\validate-matrix.mjs` |
| `validate-web-persona.mjs` | validates the default-persona senior web engineering pack | `node tools\validate-web-persona.mjs` |
| `loop-validation.py` | report whether the anti-loop detector fired, and which version (reads opencode.db read-only) | `python tools\loop-validation.py` |

## Misc

| script | purpose | example |
|---|---|---|
| `preflight-tools.ps1` | read-only preflight check for host + WSL Ubuntu toolchain | `powershell -File tools\preflight-tools.ps1` |
| `opencode-doctor.ps1` | static health check for this config tree | `powershell -File tools\opencode-doctor.ps1` |
| `repair-session.ps1` | repairs OpenCode sessions stuck in compaction loops or token limit traps | `powershell -File tools\repair-session.ps1` |
| `repair-session.py` | prune session parts in opencode.db (sqlite) | `python tools\repair-session.py --help` |
| `db-maintenance.py` | prune the opencode event-sourcing log (`event` table) | `python tools\db-maintenance.py --dry-run` |
| `build-fleet-map.ps1` | build the fleet map from persona/opencode.hacker.jsonc | `powershell -File tools\build-fleet-map.ps1 -Json` |
| `build-prompts.ps1` | generate/verify persona agent prompts from the ops-base template | `powershell -File tools\build-prompts.ps1 -Check` |
| `apply-domain-contract.ps1` | apply/check the hacker-agents domain contract against default-agents | `powershell -File tools\apply-domain-contract.ps1 -Check` |
| `prune-ops-agents.ps1` | deletes Ops agents whose pinned model no longer exists | `powershell -File tools\prune-ops-agents.ps1` |
| `scope-check.ps1` | checks a target against the engagement scope file (scope.json) | `powershell -File tools\scope-check.ps1 10.0.0.5` |
| `vendor-cyberskills.ps1` | vendor curated skills from a source tree into .opencode\skills (SHA-pinned) | `powershell -File tools\vendor-cyberskills.ps1` |
| `vendor-pentest-skills.ps1` | curated gap-fill skill set from shallow clones pinned by SHA | `powershell -File tools\vendor-pentest-skills.ps1` |
| `autopilot.ps1` | unattended headless engagement driver driven by a mission checklist file | `pwsh -File tools\autopilot.ps1 -DryRun` |
| `pull.ps1` | parallel open-source MP3 harvester (archive.org), resumable | `powershell -File tools\pull.ps1` |
| `archive-radio-pull.ps1` | MP3 harvester for archive.org radio buckets (Tagalog/OPM/78rpm), resumable | `powershell -File tools\archive-radio-pull.ps1` |

## Jev decision helper

`jev.ps1` calls **Jev 1.13** (System One decision model) through OpenCode Zen.
Jev returns calibrated, typed answers — it does not generate text:

- `noul` — probability the answer is yes (0–1)
- `choice` — label + full probability map + confidence
- `score` — position on your rubric + probability map + confidence

Parameters: `-State` (required), `-Questions` (raw JSON), `-QuestionsFile`,
`-Model` (default `jev-1.13-free`; paid tier `jev-1.13`), `-Key`, `-ViaProxy`
(send through the local OpenCode dashboard proxy at `127.0.0.1:8099`, which
rotates account keys on 429), `-Raw` (append the full JSON answers).
Successful answers are cached for 5 minutes under `piso-evidence\jev-cache`;
a 429 writes a 60-second backoff marker. Use `-NoCache` to skip the cache, or
`-Force` to bypass both cache and backoff. `-CacheDir`, `-CacheSeconds`, and
`-BackoffSeconds` override the defaults. `fleet-audit.ps1` calls Jev with
`-NoCache` so audit triage always reflects the current evidence.

**Key resolution order:** `-Key` -> `$env:OPENCODE_API_KEY` -> active account in
`$env:USERPROFILE\.config\opencode\opencode-accounts.json`.

**No separate Jev key.** Jev is served by OpenCode Zen, so the OpenCode key is the Jev
key. `-ViaProxy` uses the local dashboard proxy (`Authorization: Bearer proxy`) and needs
no key at all. Inline `-Questions` JSON is fragile when the script is launched through
`powershell -File` (the double quotes are stripped); write the questions to a file and
use `-QuestionsFile`.

Example — yes/no probability (noul):

```powershell
@'
{"exposed":{"type":"noul","instructions":"Is this an exposed sensitive actuator endpoint?"}}
'@ | Set-Content -LiteralPath $env:TEMP\jev-q.json -Encoding utf8
powershell -NoProfile -ExecutionPolicy Bypass -File tools\jev.ps1 `
  -State "Port 8080 answered with a Spring Boot actuator index listing /env and /heapdump." `
  -QuestionsFile $env:TEMP\jev-q.json -ViaProxy
```

Example — pick from options (choice):

```powershell
@'
{"cat":{"type":"choice","instructions":"Which category fits this finding?","criteria":{"lfi":"local file inclusion","upload":"file upload","auth":"auth bypass"}}}
'@ | Set-Content -LiteralPath $env:TEMP\jev-q.json -Encoding utf8
powershell -NoProfile -ExecutionPolicy Bypass -File tools\jev.ps1 `
  -State "Found a writable web root and a local file inclusion in include.php." `
  -QuestionsFile $env:TEMP\jev-q.json -ViaProxy -Raw
```
