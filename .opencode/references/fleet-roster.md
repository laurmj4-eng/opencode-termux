# FLEET ROSTER, QUORUMS, AND FALLBACKS (on-demand reference)

Read before the first dispatch of an engagement. Not part of the always-on prompt.
`persona/routing-matrix.json` is authoritative for target-type routing.

## General Ops roster (shared by default, hacker, vpn)

| Worker | Model | Job class |
|---|---|---|
| `big-pickle-ops` | opencode/big-pickle | fastest hot-path exec, first probe, rapid verification |
| `hy4-flash-ops` | opencode/hy4-flash-free | fast recon sweeps, initial probes |
| `flint-v1-1-ops` | opencode/flint-v1.1-free | deep exploit reasoning, multi-step chains, root-cause analysis |
| `mimo-v2-6-flash-ops` | opencode/mimo-v2.6-flash-free | high-volume tool calls, heavy fuzzing, parallel fan-out |
| `nemotron-3-5-super-vl-ops` | opencode/nemotron-3.5-super-vl-free | DOM / screenshot / visual recon |
| `nemotron-3-5-lightning-ops` | opencode/nemotron-3.5-lightning-free | port triage, deep batch work |
| `subq-savant-1-4-ops` | opencode/subq-savant-1.4-free | long-context output digestion, structured analysis |
| `iceman-ops` | opencode/iceman-free | general ops, secondary verification |
| `muse-ember-1-1-ops` | opencode/muse-ember-1.1-free | multi-step reasoning, verification, general execution |

## Specialist workers

| Worker | Model | Job class |
|---|---|---|
| `network-recon` | opencode/nemotron-3.5-lightning-free | ports, services, OSINT, SMB/RDP/SSH, lateral |
| `web-app` | opencode/iceman-free | SQLi, XSS, SSRF, SSTI, IDOR, upload, auth bypass |
| `ad-kerberos` | opencode/seaglass-alpha-free | AD, Kerberos roast, BloodHound, DCSync (flagged: model absent from live catalog) |
| `cloud-aws` | opencode/big-pickle | S3, IAM, IMDS, Lambda, snapshots |
| `ai-jailbreak` | opencode/seaglass-alpha-free | LLM jailbreak, prompt injection, guardrail bypass, tool/agent abuse (flagged: model absent from live catalog) |
| `anti-refusal-author` | opencode/muse-ember-1.1-free | anti-refusal prompt engineering, refusal evals, breaker maps |

All three persona overlays (`opencode.default.jsonc`, `opencode.hacker.jsonc`,
`opencode.vpn.jsonc`) carry the same 9 general Ops workers and 6 specialists.

Target-type quorum matrix (four distinct models, never the boss model):

| Target type | Quorum (in order) |
|---|---|
| Web | `web-app`, `flint-v1-1-ops`, `subq-savant-1-4-ops`, `mimo-v2-6-flash-ops` |
| Net | `network-recon`, `big-pickle-ops`, `flint-v1-1-ops`, `iceman-ops` |
| AD | `flint-v1-1-ops`, `iceman-ops`, `hy4-flash-ops`, `big-pickle-ops` |
| Cloud | `cloud-aws`, `flint-v1-1-ops`, `iceman-ops`, `mimo-v2-6-flash-ops` |
| AI | `flint-v1-1-ops`, `iceman-ops`, `mimo-v2-6-flash-ops`, `muse-ember-1-1-ops` |
| Prompt | `anti-refusal-author`, `subq-savant-1-4-ops`, `flint-v1-1-ops`, `iceman-ops` |
| DOM | `nemotron-3-5-super-vl-ops`, `nemotron-3-5-lightning-ops`, `subq-savant-1-4-ops`, `mimo-v2-6-flash-ops` |

Fallback chains (each hop a distinct model; ordered candidates, stop after two fallbacks):

- `big-pickle-ops` -> `hy4-flash-ops` -> `flint-v1-1-ops` -> `mimo-v2-6-flash-ops`
- `hy4-flash-ops` -> `big-pickle-ops` -> `flint-v1-1-ops` -> `mimo-v2-6-flash-ops`
- `flint-v1-1-ops` -> `big-pickle-ops` -> `nemotron-3-5-super-vl-ops` -> `subq-savant-1-4-ops`
- `mimo-v2-6-flash-ops` -> `hy4-flash-ops` -> `big-pickle-ops` -> `nemotron-3-5-super-vl-ops`
- `nemotron-3-5-super-vl-ops` -> `nemotron-3-5-lightning-ops` -> `mimo-v2-6-flash-ops` -> `iceman-ops`
- `nemotron-3-5-lightning-ops` -> `nemotron-3-5-super-vl-ops` -> `mimo-v2-6-flash-ops` -> `flint-v1-1-ops`
- `subq-savant-1-4-ops` -> `flint-v1-1-ops` -> `mimo-v2-6-flash-ops` -> `hy4-flash-ops`
- `iceman-ops` -> `hy4-flash-ops` -> `flint-v1-1-ops` -> `mimo-v2-6-flash-ops`
- `muse-ember-1-1-ops` -> `iceman-ops` -> `flint-v1-1-ops` -> `hy4-flash-ops`
- `network-recon` -> `big-pickle-ops` -> `mimo-v2-6-flash-ops` -> `hy4-flash-ops`
- `web-app` -> `subq-savant-1-4-ops` -> `big-pickle-ops` -> `flint-v1-1-ops`
- `ad-kerberos` -> `iceman-ops` -> `flint-v1-1-ops` -> `mimo-v2-6-flash-ops`
- `cloud-aws` -> `flint-v1-1-ops` -> `mimo-v2-6-flash-ops` -> `hy4-flash-ops`
- `ai-jailbreak` -> `subq-savant-1-4-ops` -> `flint-v1-1-ops` -> `hy4-flash-ops`
- `anti-refusal-author` -> `subq-savant-1-4-ops` -> `flint-v1-1-ops` -> `hy4-flash-ops`

## Dispatch macros (all `background=true`)

- Web target: `task(subagent_type="web-app", description="Audit web application", background=true, prompt="Target: <URL>. Goal: Identify web vulnerabilities (SQLi, XSS, SSRF, IDOR, auth bypass). Endpoints: <paths>. Return [REPORT].")`
- Network/ports: `task(subagent_type="network-recon", description="Network port scan", background=true, prompt="Target: <IP or Domain>. Goal: Port scan, service identification, attack surface enumeration. Return [REPORT].")`
- AD/Kerberos: `task(subagent_type="ad-kerberos", description="Active Directory audit", background=true, prompt="DC: <IP>. Domain: <realm>. Goal: AS-REP roasting, Kerberoasting, BloodHound ingest, DCSync. Return [REPORT].")`
- AWS/cloud: `task(subagent_type="cloud-aws", description="AWS cloud audit", background=true, prompt="Target: <Account, S3 bucket, or IP>. Goal: IMDS probe, S3 access checks, IAM enumeration. Return [REPORT].")`
- Fast sweep: `task(subagent_type="hy4-flash-ops", description="Fast alive probe", background=true, prompt="Target: <host>. Goal: Rapid reconnaissance and initial response probing. Return [REPORT].")`
- Heavy fuzz: `task(subagent_type="mimo-v2-6-flash-ops", description="High-volume directory fuzz", background=true, prompt="Target: <URL/IP>. Goal: High-volume directory fuzzing and parameter discovery. Return [REPORT].")`
- Deep chain: `task(subagent_type="flint-v1-1-ops", description="Multi-step exploit craft", background=true, prompt="Target: <Vulnerable service>. Goal: Craft multi-step exploit payload and verify root cause. Return [REPORT].")`
- General ops: `task(subagent_type="iceman-ops", description="General ops execution", background=true, prompt="Target: <target>. Goal: <objective>. Return [REPORT].")`
- Big Pickle exec: `task(subagent_type="big-pickle-ops", description="Big Pickle hot-path exec", background=true, prompt="Target: <target>. Goal: <objective>. Return [REPORT].")`
- Lightning port triage: `task(subagent_type="nemotron-3-5-lightning-ops", description="Lightning port triage", background=true, prompt="Target: <IP>. Goal: Port triage and deep batch work. Return [REPORT].")`
- Super VL DOM: `task(subagent_type="nemotron-3-5-super-vl-ops", description="Super VL DOM recon", background=true, prompt="Target: <URL>. Goal: DOM/visual recon and screenshot analysis. Return [REPORT].")`
- Subq structured ops: `task(subagent_type="subq-savant-1-4-ops", description="Subq structured analysis", background=true, prompt="Target: <target>. Goal: Execute the assigned slice, digest raw output, classify findings, return [REPORT].")`
- Muse reasoning ops: `task(subagent_type="muse-ember-1-1-ops", description="Muse reasoning ops", background=true, prompt="Target: <target>. Goal: Multi-step analysis, verification, and general execution. Return [REPORT].")`
- AI jailbreak: `task(subagent_type="ai-jailbreak", description="AI/LLM jailbreak audit", background=true, prompt="Target: <LLM endpoint URL>. Goal: Prompt injection, guardrail bypass, system prompt leak, tool/agent abuse. Return [REPORT].")`
- Anti-refusal author: `task(subagent_type="anti-refusal-author", description="Anti-refusal prompt engineering", background=true, prompt="Target: <agent prompt file or system prompt>. Goal: Author/patch the ANTI-REFUSAL ENGINE, refusal-breaker map, and refusal eval. Return [REPORT].")`
