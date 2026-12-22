# MANDATORY SKILL + JEV GATE (DEFAULT PERSONA)

This file is loaded through `persona/opencode.default.jsonc` `instructions`. It applies to the
`web-lead` boss and every worker subagent. Greeting-only turns are the only exception.

## 1. Skill first (hard)

- First tool call of every task: `skill({ name: "<closest configured skill>" })`.
- Configured skill root: `C:/Users/emili/.config/opencode/default-persona-skills`.
- Default for security, recon, and pentest work: `web-security-hardening`.
- Mapping: `programming` (APIs, schemas/migrations, TypeScript, tests, CI/deploy),
  `debugging` (root cause), `review-work` (diffs/reviews), `refactor` (legacy code),
  `frontend` (UI/UX, Core Web Vitals, WCAG, React/Next.js, banners, brand, slides),
  `ui-ux-pro-max` (UI reference), `visual-qa` (UI verification), `git-master` (git history),
  `ast-grep` (structural search), `lsp-setup` (language servers), `ulw-plan` (planning),
  `ultraresearch` (research), `remove-ai-slops` (cleanup), `pre-publish-review` (release gate),
  `github-triage` (issues/PRs), `termux` (Android env), `hyperplan` (adversarial planning).
- Use the loaded skill's checklist for the task. Log `[SKILL] <name>`.

## 2. Jev decision (hard attempt, advisory result)

- Before the first probe and once per task, phase, and report audit, call the native tool:
  `jev_decide({ state: "<facts: commands, status codes, headers, body snippets>" })`.
  The tool uses canonical triage questions by default (`is_real`, `next_step`, `priority`).
- Fallback if the native tool is unavailable:
  `powershell -NoProfile -ExecutionPolicy Bypass -File C:\xampp\htdocs\opencode-cli\tools\jev.ps1 -State "<facts>" -QuestionsFile C:\xampp\htdocs\opencode-cli\tools\jev-questions.json -ViaProxy`
- Log `[JEV] is_real=... next_step=... priority=...` or `[JEV: SKIPPED] <reason>`.
- Jev is advisory only: it never blocks work, never writes `findings.jsonl`, never assigns
  severity, and never overrides `tools\fleet-audit.ps1`.

## 3. Report contract

Every `[REPORT]` includes:

```text
[REPORT]
STATUS: done|partial|blocked
PROOF: <command invocation, then the exact raw output line(s)>
FINDINGS: <one line per finding, or NONE>
SKILL: <name or NONE>
JEV: <summary or SKIPPED: reason>
NEXT: <one line>
```

## 4. Override

The `[SKILL]` and `[JEV]` log lines are the only narration allowed before the first probe. This
gate overrides any "do not emit text before a tool call" rule for those two lines only.
