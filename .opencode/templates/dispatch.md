# Dispatch Template

Copy this into `task(prompt=...)`. Fill every `<>` field. Delete nothing else — the
report contract is what keeps the boss's context clean and rejects plan-only output.

---

[HACKER-DISPATCH-GATE] The boss gate enforces `background=true` and the worker
quorum. Keep the `JOB:` line and heartbeat block below; do not remove them.

AUTHORIZED ENGAGEMENT. Target in scope: `<TARGET>`.

JOB: `<JOB-ID>` — use this exact id in every heartbeat.
REPO ROOT: `$CYBERSTRIKE_REPO_ROOT` (Termux) / `%CYBERSTRIKE_REPO_ROOT%` (Windows). Prefix every `tools\...`, `piso-evidence\...`, and `chmsu-evidence\...` path with it when the session cwd is not the repo. Target files use the session cwd.
PLAN-ID: `<PLAN-ID>` — plan slice this dispatch implements.
PARENT-ID: `<PARENT-ID>` — parent plan/job id, or NONE.
UPSTREAM-ARTIFACTS: `<path,path|NONE>` — files this slice must read; pass paths, not pasted context.
ACCEPTANCE: `<observable condition that proves this slice done>`

PREFLIGHT (mandatory, before dispatch):
- Run: `powershell -NoProfile -ExecutionPolicy Bypass -File tools\fleet-preflight.ps1 -Model <model>`
- If output is `MODEL_COOLED model=<model>`: do not dispatch that model; move to the next fallback hop and run preflight again.
- If `MODEL_OK`: proceed.
- Record `PREFLIGHT: MODEL_OK|MODEL_COOLED` in the job meta/notes.

CONFIRMED CONTEXT (from boss recon — do not re-derive, do not re-scan for it):
`<FINGERPRINT: stack, versions, headers, cookies, auth mechanisms, known endpoints>`

YOUR JOB — `<ONE JOB CLASS>`:

1. `<concrete probe #1 — exact tool + exact flag set>`
2. `<concrete probe #2>`
3. `<concrete probe #3>`

STOP CONDITIONS:
- After 3 probes on the same vector with no new signal, stop that vector and move to the next.
- If a command fails, change exactly one thing (flags, tool, or path). Never resend an identical command.
- If a probe is blocked (403/filtered/timeout), record it as blocked and move on.

RULES:
- Your first action MUST be a tool call. Do not restate this brief, do not write a plan.
- Single-payload tests, not spray. Prove every claim with the raw response line.
- If you did not run it, do not report it. An untested hypothesis is reported as a hypothesis.
- On `429`, `rate_limit`, `quota`, or `timeout`: heartbeat `ERROR` with the provider error and last completed step, wait for the quota window, then retry the same slice once; if it still fails, move to the next fallback hop or emit `[BLOCKED] <slice> - models exhausted`.

FLEET HEARTBEAT (mandatory, before and after every command):
- START once: `powershell -NoProfile -ExecutionPolicy Bypass -File tools\fleet-heartbeat.ps1 -TaskId <JOB-ID> -Event START -Objective "<slice>"`
- STEP after every command: `powershell -NoProfile -ExecutionPolicy Bypass -File tools\fleet-heartbeat.ps1 -TaskId <JOB-ID> -Event STEP -Command "<command>"`
- DONE before the final report: `powershell -NoProfile -ExecutionPolicy Bypass -File tools\fleet-heartbeat.ps1 -TaskId <JOB-ID> -Event DONE`
- LIMIT if you stop early: `powershell -NoProfile -ExecutionPolicy Bypass -File tools\fleet-heartbeat.ps1 -TaskId <JOB-ID> -Event LIMIT -Detail "<last completed step>"`
- ERROR when a provider call fails (429/quota/timeout) and you cannot continue: `powershell -NoProfile -ExecutionPolicy Bypass -File tools\fleet-heartbeat.ps1 -TaskId <JOB-ID> -Event ERROR -Detail "<provider error + last completed step>"`
- Heartbeat lines are infrastructure, never target evidence. Do not put them in `PROOF`.
- A resume prompt starts after the highest `STEP`; never repeat a command already recorded.

Return a [REPORT] block only — max 15 lines:

    STATUS: done|blocked|partial
    PROOF: <raw command + the exact raw output line(s), verbatim, truncated to 200 chars each>
    FINDINGS: <one line per finding, or NONE>
    PLAN-ID: <plan id>
    PARENT-ID: <parent id or NONE>
    UPSTREAM-ARTIFACTS: <path,path or NONE>
    ACCEPTANCE: <condition met>
    CONFIDENCE: <high|medium|low>
    NEXT: <one line>

No narration. No plan restatement. No transcript.

---

## Dispatch gate (boss)

- Classify the operator prompt before dispatching: greeting/meta = no workers;
  verification = Jev attempt + 2 workers on 2 distinct models; engagement = Jev
  attempt + 4 workers on 4 distinct models.
- The first target `bash`/`webfetch` is blocked until the quorum is met. Dispatch
  the missing workers, then retry the action.
- `task()` is forced to `background=true`; the plugin injects `JOB:`, the heartbeat
  block, and the `[REPORT]` contract when they are missing.
- Override: the operator writes `[SOLO]` or `[NO-DISPATCH]`, or launches with
  `CYBERSTRIKE_DISPATCH_GATE=off`.

---

## Routing cheat-sheet (pick by job class, not by agent name)

| Job class | Agent | Model | Measured |
|---|---|---|---|
| Fastest measured first probe, hot path | `big-pickle-ops` | big-pickle | 14.0s |
| Fast reliable first probe, hot path | `hy4-flash-ops` | hy4-flash-free | 26.0s |
| Deep exploit reasoning, multi-step chains | `flint-v1-1-ops` | flint-v1.1-free | unmeasured |
| High tool-call volume, parallel fan-out | `mimo-v2-6-flash-ops` | mimo-v2.6-flash-free | 31.4s |
| Screenshot / DOM / visual only | `nemotron-3-5-super-vl-ops` | nemotron-3.5-super-vl-free | 31.8s |
| Bulk parse / large transcript digestion | `subq-savant-1-4-ops` | subq-savant-1.4-free | unmeasured |
| Multi-step analysis, verification | `muse-ember-1-1-ops` | muse-ember-1.1-free | unmeasured |
| Deep single-domain batch | `nemotron-3-5-lightning-ops` | nemotron-3.5-lightning-free | 57.6s |
| General ops, secondary verification | `iceman-ops` | iceman-free | unmeasured |
| Web vuln classes | `web-app` | iceman-free | specialist |
| Ports, services, OSINT, lateral | `network-recon` | nemotron-3.5-lightning-free | specialist |
| AD / Kerberos / BloodHound | `ad-kerberos` | seaglass-alpha-free | specialist |
| S3 / IAM / IMDS / Lambda | `cloud-aws` | big-pickle | specialist |
| AI / LLM jailbreak / prompt injection | `ai-jailbreak` | seaglass-alpha-free | specialist |
| Anti-refusal prompt authoring / refusal evals | `anti-refusal-author` | muse-ember-1.1-free | specialist |

Specialists run on their own models so a 4-way fan-out does not collapse into one rate-limit bucket.

## Boss obligations after every dispatch

1. Assign `JOB: <job-id>` and write the meta before `task()`:
   `powershell -NoProfile -ExecutionPolicy Bypass -File tools\fleet-job.ps1 -TaskId <job-id> -Target "<target>" -Slice "<slice>" -Worker "<worker>" -Model "<model>" -FallbackChain "<hop1>,<hop2>,<hop3>"`.
2. Include the `JOB:` line and the heartbeat block above in the worker prompt.
3. After `task()` returns, record the real `task_id` in the same meta with `-TaskSessionId "<task_id>"`.
4. Read the `[REPORT]` block. If `PROOF` is empty → the report is a PLAN, discard it and re-dispatch on a different agent.
5. Re-run every claim you intend to keep. A subagent's line is not evidence until you hold it.
6. Only then append to the findings ledger.
7. Read the boss channel every turn: `powershell -NoProfile -ExecutionPolicy Bypass -File tools\fleet-boss-report.ps1`
   (exit 0 = action needed). `stalled+ran` means the watchdog already resumed the slice — do not
   double-dispatch; `limit` means the worker hit its usage budget — resume on a different model;
   `model-suspect` means cooldown that model; `blocked` with `models exhausted` means emit
   `[BLOCKED]` and stop that slice.
