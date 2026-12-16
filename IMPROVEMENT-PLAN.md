# Improvement Plan - opencode-cli (2026-11-15)

Source of decisions: `jev_decide` (jev-1.13-free), 7 typed questions, 1 call.
Execution: 5 background workers, 5 distinct models, disjoint file scopes, fleet heartbeat + watchdog.
No files deleted. No git add/commit performed.

## 1. Jev verdicts that drove the plan

| Question | Verdict | Confidence |
|---|---|---|
| Top improvement area | `repo_hygiene` 0.57 (jev_integration 0.39, docs 0.01, tests 0.00, evidence 0.03) | 0.46 |
| Commit urgency | 0.72 on 0-3 scale (level 0 "do first" 0.42, level 1 "high" 0.46) | 0.44 |
| Untracked files contain secrets | YES 0.890 | - |
| Jev entry point | `audit_hook` 0.75 | 0.67 |
| Root pollution severity | level 2.08 / 3 ("moderate") | 0.88 |
| Cleanup mode | `hybrid` 0.88 | 0.84 |
| Bunny tests are legacy | YES 0.750 | - |

## 2. Five workstreams (planned vs delivered)

Acceptance for every slice: report contract, raw proof, no deletion, no git add/commit,
heartbeat START/STEP/DONE, audited by boss against raw filesystem output.

| # | Job | Worker / model | Scope (owned files only) | Status | Verified evidence |
|---|---|---|---|---|---|
| W1 | `repo-hygiene-1` | big-pickle-ops / big-pickle | root scratch artifacts -> `scratchpad/root-artifacts-20261115/` + INVENTORY.md | PASS (1 correction) | 143 files archived, root 208->78, 0 tracked deletions; correction: secret-like files were already gitignored (`.gitignore:44,45,46,99`) |
| W2 | `tools-docs-2` | glm-5-3-flash-ops / glm-5.3-flash | `tools/README.md`, `README.md` | PASS | tools/README.md 10,484 bytes, 8 sections; 54/54 paths exist; README diff additions-only |
| W3 | `jev-audit-hook-3` | flint-40b-ops -> big-pickle-ops (stalled, hop 2) | `tools/fleet-audit.ps1`, `tools/test-audit-gate.ps1` | PASS | `-JevTriage`/`-JevDryRun` at :15-16, advisory block :257-308; 29/29 tests; manual dry-run payload + exit parity |
| W4 | `gitignore-secret-scan-4` | mimo-v2-6-flash-ops / mimo | `.gitignore`, `.gitleaks.toml` | PASS | 15 hits all doc/test fixtures; TOML parses; 27+ paths check-ignore verified |
| W5 | `test-consolidation-5` | nemotron-3-5-lightning-ops / lightning | `tests/`, `package.json` | PASS with caveat | 12 bunny files -> `tests/legacy/`, 0 external refs; 6 npm scripts added; 4/6 gates green |

Fallback log: `jev-audit-hook-3` flint stalled at START (10m, zero file writes); watchdog fallback
exited 1; re-dispatched big-pickle (ses_e2118c817ffeKKmvYFt7pdpWc8). Late flint return added no
changes (diff unchanged 143/80 insertions).

## 3. Final gate results

| Gate | Command | Result |
|---|---|---|
| Rollout | `tools/test-rollout.ps1` | PASS 29/29 |
| Fleet | `node tools/test-fleet.mjs` | PASS 15/15 |
| Matrix | `node tools/validate-matrix.mjs` | PASS 5/5 quorums |
| Audit | `tools/test-audit-gate.ps1` | PASS 29/29 |
| Subagent schema | `node tools/test-subagent-schema.mjs` | PASS (source fallback + id-keyed refusal injection) |
| Web persona | `node tools/validate-web-persona.mjs` | PASS (`web-dev-standards` registered) |

## 4. Remaining roadmap (P1 landed; P2/P3 pending)

### P1 - land the work
1. [done - 7 commits] Commit in atomic batches (review first; 40 modified, 12 deletions = moves, 52 untracked files):
   - hygiene: `scratchpad/` not committed; only `.gitignore` + `.gitleaks.toml` + `tools/README.md` + README
   - jev hook: `tools/fleet-audit.ps1` + `tools/test-audit-gate.ps1`
   - tests: `package.json` + `tests/legacy/` moves
   - docs: README additions
2. [done] Triage W1's 37 REVIEW items: `opencode.json`, `opencode.ps1.bak`, `server.js`, `cyberstrike_report.md`,
   `dashboard/proxy/` sources, wifi5soft docs, `tools/*.ps1` (real scripts: commit).
   Junk moved to `scratchpad/root-artifacts-20261115/`; reserved-name `NUL` left in place (cannot be
   moved with normal path APIs).
3. [done] Fix the two pre-existing red gates:
   - `test-subagent-schema.mjs` now resolves the maintained `plugin/cyberstrike/index.js`, skips the
     removed model-specific plugin, and the plugin's refusal injection now emits id/sessionID/messageID.
     `test-loop-guard.mjs` remains orphaned (guardLoop moved out of the maintained plugin).
   - `plugin/web-dev-standards.js` registered in `persona/opencode.default.jsonc`; opencode resolves it
     to `file:///.../plugin/web-dev-standards.js`.

### P2 - security + Jev hardening
4. Install gitleaks and run `gitleaks dir . --no-git --redact -c .gitleaks.toml`; wire it into pre-commit/CI.
5. [done] Verified live `-JevTriage`: proxy `is_real=0.94`, direct `is_real=0.85`, gate
   `decision=genuine_block confidence=0.51`. No separate Jev key exists; the OpenCode Zen
   account key is used. HTTP 422 was not reproduced; the real failure mode is inline
   `-Questions` quoting, so docs now use `-QuestionsFile`.
6. Consider the losing Jev option `fallback_hook` (0.05): use Jev to pick the next model hop and
   classify failure reason inside `tools/fleet-fallback.ps1`.

### P3 - follow-up consolidation
7. Decide fate of remaining legacy tests: `append_v60.js`, `upgrade_bunny.js`,
   `test_refusal_*`, `test_space_bunny_refusal.js`, `test_combined_verification.js`.
8. [done] Add an aggregate `npm test` that runs all six green gates (matrix, fleet, rollout, audit,
   web-persona, subagent) and document them in `tools/README.md`.
9. Re-run Jev after P1 to re-rank remaining work; keep `tools/README.md` updated with new scripts.

## 5. Verification commands

```powershell
git status --short
node tools/validate-matrix.mjs
node tools/test-fleet.mjs
powershell -NoProfile -ExecutionPolicy Bypass -File tools/test-audit-gate.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tools/test-rollout.ps1
Get-ChildItem scratchpad\root-artifacts-20261115 -Recurse -File | Measure-Object
```
