# Mobile UI/UX skill sources (GitHub OSINT, 2026-12-22)

Public GitHub repositories reviewed for the `mobile-ui-ux` skill. Only MIT / Apache-2.0 text
was vendored or condensed; repositories without a clear license were reviewed for ideas only
and are listed at the bottom.

## Used as sources (permissive licenses)

| Source | Stars | License | What was used |
|---|---|---|---|
| [nextlevelbuilder/ui-ux-pro-max-skill](https://github.com/nextlevelbuilder/ui-ux-pro-max-skill) | 166,508 | MIT | Priority rule table, workflow, design-system/token workflow, pre-delivery checklist; `references/stacks/*.csv` are the `jetpack-compose`, `react-native`, and `flutter` stack tables from its `ui-ux-db` data (`tools/oh-my-open-pentest/packages/shared-skills/skills/frontend/references/ui-ux-db/data/stacks/` locally) |
| [Appllama/appllama-skills](https://github.com/Appllama/appllama-skills) | 6,301 | MIT | `appllama-app-design-skill` v1.3.0: native fidelity laws, navigation laws, anti-slop laws, motion laws, state architecture, perceived performance, per-screen definition of done |
| [Code-with-Beto/skills](https://github.com/Code-with-Beto/skills) | 162 | MIT | `cwb-mobile-ui`, `cwb-onboarding`, `cwb-local-first` playbooks |
| [abhixv/google-m3-expressive-design-skill](https://github.com/abhixv/google-m3-expressive-design-skill) | 64 | MIT | M3 Expressive quick reference, seven tactics, common-mistakes table (`skills/m3-expressive/SKILL.md`) |

## Reviewed, not vendored

| Source | Stars | License | Why not used |
|---|---|---|---|
| [ceorkm/mobile-app-ui-design](https://github.com/ceorkm/mobile-app-ui-design) | 755 | none declared | No license |
| [awesome-skills/mobile-app-design](https://github.com/awesome-skills/mobile-app-design) | 121 | none declared | No license |
| [AThevon/genjutsu](https://github.com/AThevon/genjutsu) | 1,043 | NOASSERTION | License not clear; read for Compose motion ideas only |
| [aldefy/compose-skill](https://github.com/aldefy/compose-skill) | 615 | NOASSERTION | License not clear; cited as reference in `mobile-frontend` |

M3 Expressive is an evolution of Material 3 (M3), not "M4"; official values come from
m3.material.io and are reproduced in `references/m3-expressive.md` with the upstream
source-contract note.

## Local source of truth

Prefix repo paths with `$CYBERSTRIKE_REPO_ROOT/` when the session cwd is another folder.

- The operator's repo layout and skill validator: `tests/skills_layout_check.py`.
- Existing default-persona dev skills live under `tools/oh-my-open-pentest/packages/shared-skills/skills/`
  and are **not** loaded by the VPN persona; these new skills make mobile design guidance
  available inside `.opencode/skills-vpn`.
