# Mobile backend skill sources (GitHub OSINT, 2026-12-22)

## Used as sources (permissive licenses)

| Source | Stars | License | What was used |
|---|---|---|---|
| [firebase/agent-skills](https://github.com/firebase/agent-skills) | 553 | Apache-2.0 | Official Firebase skills: `firebase-auth-basics`, `firebase-firestore`, `firebase-security-rules-auditor`, `firebase-data-connect-basics`, `firebase-crashlytics`, `firebase-remote-config-basics` → condensed into `firebase.md` |
| [supabase/agent-skills](https://github.com/supabase/agent-skills) | 3,268 | MIT | Official Supabase skills: `supabase` v0.1.2 security checklist/CLI/docs workflow, `supabase-postgres-best-practices` v1.1.1 → condensed into `supabase.md` |
| [new-silvermoon/awesome-android-agent-skills](https://github.com/new-silvermoon/awesome-android-agent-skills) | 1,030 | Apache-2.0 | `android-data-layer`, `android-retrofit` → condensed into `android-networking-data.md` |
| [Code-with-Beto/skills](https://github.com/Code-with-Beto/skills) | 162 | MIT | `cwb-local-first` → local-first checklist in `android-networking-data.md` |
| [evanca/flutter-ai-rules](https://github.com/evanca/flutter-ai-rules) | 683 | MIT | Reviewed for FCM/Firebase client flows (push permission, token lifecycle) |

## Reviewed, not vendored (no usable license declared)

| Source | Stars | License | Notes |
|---|---|---|---|
| [akrishnash/mobile-claude-skills](https://github.com/akrishnash/mobile-claude-skills) | 0 | none | Flutter backend/database/auth/architecture skills |
| [Freespirits/claudeguard-il](https://github.com/Freespirits/claudeguard-il) | 2 | none | Mobile/backend security audit skill |
| [yoanbernabeu/supabase-pentest-skills](https://github.com/yoanbernabeu/supabase-pentest-skills) | 78 | not checked | Supabase security audit skills (hacker-side testing, not needed here) |

`mobile-api-contract.md` is original guidance written for this repo (no upstream license
obligations).

## Related local references

- Hacker shelf: `.opencode/skills-hacker/api-pentest`, `testing-api-for-broken-object-level-authorization`,
  `exploiting-mass-assignment-in-rest-apis` (authorized testing procedures for the same
  surfaces).
- Ops core: `networking` (TLS, reverse proxies, DNS), `security-reporting`.

If an upstream source conflicts with current official docs, the current docs win — note the
difference in the deliverable.
