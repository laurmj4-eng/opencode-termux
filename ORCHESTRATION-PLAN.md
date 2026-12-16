# Orchestration Improvement Plan — P0/P1/P2

Status: P0 approved and in progress (2026-11-29). P1/P2 pending.
Scope: boss (`web-lead` / `hacker`), Ops workers, fleet ledger, watchdog, fallback, model routing.
No target changes. No persona isolation changes.

## 1. Evidence that drove the plan

| Finding | Raw evidence |
|---|---|
| Watchdog dead and stale | `watchdog-health.json`: pid `14416`, `auto_resume:true`, `jobs:515`, `alert_total:354`; PID dead; mtime `2026-11-29T06:40:32Z` |
| Unscoped restart would resume old work | old jobs still non-terminal: `piso86-dom-analyze` STEP 5, `piso86-payload-fix` STEP 33, `piso86-web-table` STEP 4, `w5-3580-license-1-a5` STEP 9, `w5v80-decompile-vendo-a2` STEP 34 |
| No idempotency | `event_id` is written in `fleet-progress-watchdog.ps1:357,411` but never checked before append |
| No single-instance lock | start script guards only its own PID file; two watchdogs can scan concurrently |
| Terminal states disagree | `fleet-boss-report.ps1` does not treat `ERROR` as terminal; watchdog does |
| Contract lacks dependency context | `dispatch.md:13` has only `JOB`; `web-lead.md:55-56` serializes by timing; no plan/parent/artifact/acceptance fields |
| Audit cannot check artifacts | `fleet-audit.ps1:161,171-184` checks report shape; no artifact `Test-Path`, no cross-worker consistency |
| No model health registry | `inkling` not found, `tidepool` unavailable discovered at dispatch; `role-stamp.js:17` only classifies boss/worker |
| Config duplication | `opencode.jsonc:1` declares single source of truth; agent models are repeated in `routing-matrix.json`, persona prompts, launcher, docs (agents start at `opencode.jsonc:102`) |

## 2. Target architecture — five contracts

1. **Event log**: `piso-evidence/fleet/events.jsonl`, append-only JSONL with `{seq, ts, event_id, type, job_id, parent_id, session_id, worker, model, attempt, payload, schema_version}`. `tools/lib/fleet-events.ps1` owns validation, deterministic `event_id`, file lock, dedupe, atomic append. `tools/fleet-state.ps1` derives state; legacy files become views for one release.
2. **State machine + leases**: `queued -> assigned -> running -> done|failed|limit|cancelled`; `running -> stalled -> resumed|failed`. Job lease `{owner, epoch, expires_at}`; watchdog scan lease; stale takeover; dead-watchdog self-healing; scope filter `-PlanId` / `-Since`.
3. **Plan DAG**: `plans/<plan_id>.json` with `depends_on[]`, `inputs[]`, `outputs[]`, `acceptance`, `budget`. `tools/fleet-plan.ps1` validates cycles/model diversity/quorum and emits `task.ready`; artifacts hand off automatically.
4. **Model registry**: `piso-evidence/fleet/models.json` with status/cooldown/latency/cost. `tools/fleet-models.ps1 -Probe`; `fleet-job.ps1` refuses cooled models; `fleet-fallback.ps1` skips them.
5. **Interop contracts**: `[REPORT] v2` with `PLAN-ID`, `PARENT-ID`, `UPSTREAM-ARTIFACTS`, `ACCEPTANCE`, `CONFIDENCE`; `fleet-audit.ps1` enforces and `Test-Path`s artifacts. `plugin/fleet-telemetry.js` (V1 hooks) feeds session/tool events into the log. A2A only at the external boundary; MCP stays the tool layer.

## 3. P0 — approved, in progress

Owned file scopes are disjoint; four workers on four distinct models.

| Job | Worker / model | Files | Acceptance |
|---|---|---|---|
| `oc-p0-watchdog-1` | `big-pickle-ops` / `big-pickle` | `tools/start-fleet-progress-watchdog.ps1`, `tools/fleet-progress-watchdog.ps1`, `tools/test-watchdog-safety.ps1` | second instance -> `WATCHDOG_ALREADY_RUNNING`; old jobs not resumed; re-scan no duplicate stall; atomic state valid |
| `oc-p0-bossreport-2` | `beam-ops` / `beam-free` | `tools/fleet-boss-report.ps1`, `tools/test-boss-report.ps1` | `ERROR` terminal; dead watchdog -> `WATCHDOG_RESTARTED`/dry-run; clean -> exit 1; cooldown suppresses loops |
| `oc-p0-contract-3` | `nemotron-3-5-lightning-ops` / `nemotron` | `.opencode/templates/dispatch.md`, `persona/default-agents/web-lead.md`, `tools/fleet-audit.ps1`, `tools/test-audit-v2.ps1` | v2 fields required; missing artifact rejects; v1 warns but passes; existing 29 audit tests pass |
| `oc-p0-models-4` | `hy4-flash-ops` / `hy4` | `tools/fleet-models.ps1`, `tools/test-model-health.ps1`, `tools/fleet-job.ps1`, `tools/fleet-fallback.ps1`, `piso-evidence/fleet/models.json` | cooled model refused by job; fallback skips; all cooled -> `[BLOCKED] models exhausted`; expiry restores |

Baseline before edits: `node tools/test-fleet.mjs` 14/15 (pre-existing `inkling` not in `models.txt`; `.opencode/agent/hacker.md` unreadable); `tools/test-audit-gate.ps1` 29/29 exit 0.

## 4. P1 — structural (pending)

1. Event log + state replay; migrate all fleet tools.
2. Job leases + scan lease + stale takeover.
3. Plan DAG + dispatcher + artifact handoff.
4. `plugin/fleet-telemetry.js` V1 hooks (`event`, `tool.execute.before/after`, `session.idle`).
5. Roster single source: `persona/fleet.json` + generator + drift test.

## 5. P2 — observability (pending)

1. W3C `traceparent` + OTel GenAI attributes; token/cost per span.
2. Fleet dashboard and metrics (`jobs_total`, `fallbacks_total`, `watchdog_stale_seconds`).
3. Runbooks and chaos drills.
4. Budgets and cost/latency-aware routing.
5. Optional A2A boundary adapter.

## 6. Research basis

- Orchestrator-worker + deterministic scheduler: Anthropic, *Building effective agents*.
- Durable execution pattern: Temporal guidance (event log, leases, idempotency, resume).
- A2A v1.0.0 spec: https://a2a-protocol.org/latest/specification (verified live; Agentic AI Foundation).
- MCP: https://modelcontextprotocol.io.
- OTel GenAI: https://github.com/open-telemetry/semantic-conventions-genai.
- Model routing: LiteLLM / OpenRouter registry + circuit-breaker patterns.
- OpenCode 1.19.6 uses V1 `server()` hooks; v2 `Plugin.define` is not adopted now.

## 7. Hard stop

Do not restart the live watchdog until `oc-p0-watchdog-1` lands and its test proves old jobs are out of scope. Current health has `auto_resume:true` over 515 jobs; an unscoped restart would resume the stale piso86/w5 work.
