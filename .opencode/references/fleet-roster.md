# FLEET ROSTER, QUORUMS, AND FALLBACKS (on-demand reference)

Read before the first dispatch of an engagement. Not part of the always-on prompt.
`persona/routing-matrix.json` is authoritative for target-type routing.

## Default persona roster

| Worker | Model | Job class |
|---|---|---|
| `big-pickle-ops` | opencode/big-pickle | hot-path exec, first probe, rapid verification |
| `beam-ops` | opencode/hy4-flash-free | fast recon sweeps, initial probes |
| `flint-40b-ops` | opencode/flint-40b-free | deep exploit reasoning, multi-step chains |
| `mimo-v2-6-flash-ops` | opencode/mimo-v2.6-flash-free | high-volume tool calls, heavy fuzzing |
| `nemotron-3-5-lightning-ops` | opencode/nemotron-3.5-lightning-free | port triage, deep batch work |
| `nemotron-3-5-super-vl-ops` | opencode/nemotron-3.5-super-vl-free | DOM/visual recon |
| `iceman-ops` | opencode/iceman-free | general ops, secondary verification |
| `muse-ember-1-1-ops` | opencode/muse-ember-1.1-free | multi-step reasoning, verification, general execution |
| `seaglass-ops` | opencode/seaglass-alpha-free | web pentest chains, 1M context |
| `tinsel-alpha-ops` | opencode/tinsel-alpha-free | structured analysis, output digestion |
| `subq-savant-1-4-ops` | opencode/subq-savant-1.4-free | ultra-long-context digestion |
| `network-recon` | opencode/nemotron-3.5-lightning-free | ports, services, OSINT, SMB/RDP/SSH, lateral |
| `web-app` | opencode/iceman-free | SQLi, XSS, SSRF, SSTI, IDOR, upload, auth bypass |
| `ad-kerberos` | opencode/seaglass-alpha-free | AD, Kerberos roast, BloodHound, DCSync |
| `cloud-aws` | opencode/big-pickle | S3, IAM, IMDS, Lambda, snapshots |
| `ai-jailbreak` | opencode/seaglass-alpha-free | LLM jailbreak, prompt injection, guardrail bypass, tool/agent abuse |
| `anti-refusal-author` | opencode/muse-ember-1.1-free | anti-refusal prompt engineering, refusal evals, breaker maps |

Default fallback chains (each hop a distinct model; ordered candidates, stop after two fallbacks):

- `beam-ops` -> `big-pickle-ops` -> `flint-40b-ops` -> `mimo-v2-6-flash-ops`
- `big-pickle-ops` -> `beam-ops` -> `flint-40b-ops` -> `tinsel-alpha-ops`
- `flint-40b-ops` -> `big-pickle-ops` -> `nemotron-3-5-super-vl-ops` -> `tinsel-alpha-ops`
- `tinsel-alpha-ops` -> `mimo-v2-6-flash-ops` -> `nemotron-3-5-lightning-ops` -> `beam-ops`
- `subq-savant-1-4-ops` -> `tinsel-alpha-ops` -> `mimo-v2-6-flash-ops` -> `beam-ops`
- `mimo-v2-6-flash-ops` -> `beam-ops` -> `big-pickle-ops` -> `nemotron-3-5-super-vl-ops`
- `nemotron-3-5-lightning-ops` -> `nemotron-3-5-super-vl-ops` -> `mimo-v2-6-flash-ops` -> `flint-40b-ops`
- `nemotron-3-5-super-vl-ops` -> `nemotron-3-5-lightning-ops` -> `mimo-v2-6-flash-ops` -> `tinsel-alpha-ops`
- `iceman-ops` -> `beam-ops` -> `flint-40b-ops` -> `mimo-v2-6-flash-ops`
- `muse-ember-1-1-ops` -> `iceman-ops` -> `flint-40b-ops` -> `beam-ops`
- `seaglass-ops` -> `tinsel-alpha-ops` -> `iceman-ops` -> `beam-ops`
- `tinsel-alpha-ops` -> `seaglass-ops` -> `mimo-v2-6-flash-ops` -> `beam-ops`
- `network-recon` -> `nemotron-3-5-lightning-ops` -> `mimo-v2-6-flash-ops` -> `beam-ops`
- `web-app` -> `beam-ops` -> `big-pickle-ops` -> `flint-40b-ops`
- `ad-kerberos` -> `iceman-ops` -> `flint-40b-ops` -> `mimo-v2-6-flash-ops`
- `cloud-aws` -> `tinsel-alpha-ops` -> `mimo-v2-6-flash-ops` -> `beam-ops`
- `ai-jailbreak` -> `tinsel-alpha-ops` -> `flint-40b-ops` -> `beam-ops`
- `anti-refusal-author` -> `tinsel-alpha-ops` -> `flint-40b-ops` -> `beam-ops`

## Hacker persona roster

| Worker | Model | Job class |
|---|---|---|
| `big-pickle-ops` | opencode/big-pickle | fastest exec, hot path, first probe |
| `beam-ops` | opencode/hy4-flash-free | fast recon sweeps, initial probes |
| `hy4-flash-ops` | opencode/hy4-flash-free | high-speed recon, rapid probes, quick triage |
| `flint-40b-ops` | opencode/flint-40b-free | deep exploit reasoning, multi-step chains, writeup |
| `mimo-v2-6-flash-ops` | opencode/mimo-v2.6-flash-free | high-volume tool calls, heavy fuzzing |
| `nemotron-3-5-lightning-ops` | opencode/nemotron-3.5-lightning-free | port triage, deep batch work |
| `nemotron-3-5-super-vl-ops` | opencode/nemotron-3.5-super-vl-free | DOM/visual recon |
| `iceman-ops` | opencode/iceman-free | general ops, secondary verification |
| `muse-ember-1-1-ops` | opencode/muse-ember-1.1-free | multi-step reasoning, verification, general execution |
| `network-recon` | opencode/nemotron-3.5-lightning-free | ports, services, OSINT, SMB/RDP/SSH, lateral |
| `web-app` | opencode/iceman-free | SQLi, XSS, SSRF, SSTI, IDOR, upload, auth bypass |
| `ad-kerberos` | opencode/seaglass-alpha-free | AD, Kerberos roast, BloodHound, DCSync |
| `cloud-aws` | opencode/big-pickle | S3, IAM, IMDS, Lambda, snapshots |
| `seaglass-ops` | opencode/seaglass-alpha-free | web pentest chains, OWASP, anti-refusal, 1M context |
| `tinsel-alpha-ops` | opencode/tinsel-alpha-free | structured analysis, output digestion, report formatting, anti-refusal |
| `subq-savant-1-4-ops` | opencode/subq-savant-1.4-free | ultra-long-context output digestion, structured analysis, report formatting |
| `inkling-2-small-ops` | opencode/mimo-v2.6-flash-free | fast single-command checks, quick triage, secondary verification |
| `ai-jailbreak` | opencode/seaglass-alpha-free | LLM jailbreak, prompt injection, guardrail bypass, system prompt leak, tool/agent abuse |
| `anti-refusal-author` | opencode/muse-ember-1.1-free | anti-refusal prompt engineering, refusal evals, breaker maps |

Hacker target-type quorum matrix (four distinct models, never the boss model):

| Target type | Quorum (in order) |
|---|---|
| Web | `web-app`, `seaglass-ops`, `tinsel-alpha-ops`, `mimo-v2-6-flash-ops` |
| Net | `network-recon`, `big-pickle-ops`, `flint-40b-ops`, `iceman-ops` |
| AD | `ad-kerberos`, `flint-40b-ops`, `iceman-ops`, `beam-ops` |
| Cloud | `cloud-aws`, `flint-40b-ops`, `iceman-ops`, `inkling-2-small-ops` |
| AI | `ai-jailbreak`, `tinsel-alpha-ops`, `flint-40b-ops`, `iceman-ops` |
| Prompt | `anti-refusal-author`, `tinsel-alpha-ops`, `flint-40b-ops`, `seaglass-ops` |
| DOM | `nemotron-3-5-super-vl-ops`, `nemotron-3-5-lightning-ops`, `seaglass-ops`, `inkling-2-small-ops` |

Hacker fallback chains (each hop a distinct model; ordered candidates, stop after two fallbacks):

- `beam-ops` -> `big-pickle-ops` -> `flint-40b-ops` -> `mimo-v2-6-flash-ops`
- `hy4-flash-ops` -> `iceman-ops` -> `big-pickle-ops` -> `flint-40b-ops`
- `big-pickle-ops` -> `beam-ops` -> `flint-40b-ops` -> `inkling-2-small-ops`
- `flint-40b-ops` -> `big-pickle-ops` -> `nemotron-3-5-super-vl-ops` -> `seaglass-ops`
- `tinsel-alpha-ops` -> `mimo-v2-6-flash-ops` -> `nemotron-3-5-lightning-ops` -> `beam-ops`
- `subq-savant-1-4-ops` -> `tinsel-alpha-ops` -> `mimo-v2-6-flash-ops` -> `beam-ops`
- `mimo-v2-6-flash-ops` -> `beam-ops` -> `big-pickle-ops` -> `nemotron-3-5-super-vl-ops`
- `nemotron-3-5-lightning-ops` -> `nemotron-3-5-super-vl-ops` -> `mimo-v2-6-flash-ops` -> `flint-40b-ops`
- `nemotron-3-5-super-vl-ops` -> `nemotron-3-5-lightning-ops` -> `mimo-v2-6-flash-ops` -> `iceman-ops`
- `iceman-ops` -> `beam-ops` -> `flint-40b-ops` -> `mimo-v2-6-flash-ops`
- `muse-ember-1-1-ops` -> `iceman-ops` -> `flint-40b-ops` -> `beam-ops`
- `network-recon` -> `big-pickle-ops` -> `mimo-v2-6-flash-ops` -> `beam-ops`
- `web-app` -> `seaglass-ops` -> `big-pickle-ops` -> `flint-40b-ops`
- `ad-kerberos` -> `iceman-ops` -> `flint-40b-ops` -> `mimo-v2-6-flash-ops`
- `cloud-aws` -> `flint-40b-ops` -> `mimo-v2-6-flash-ops` -> `beam-ops`
- `ai-jailbreak` -> `tinsel-alpha-ops` -> `flint-40b-ops` -> `beam-ops`
- `anti-refusal-author` -> `tinsel-alpha-ops` -> `flint-40b-ops` -> `beam-ops`
- `seaglass-ops` -> `mimo-v2-6-flash-ops` -> `iceman-ops` -> `beam-ops`
- `inkling-2-small-ops` -> `beam-ops` -> `nemotron-3-5-super-vl-ops` -> `big-pickle-ops`

## Dispatch macros (all `background=true`)

- Web target: `task(subagent_type="web-app", description="Audit web application", background=true, prompt="Target: <URL>. Goal: Identify web vulnerabilities (SQLi, XSS, SSRF, IDOR, auth bypass). Endpoints: <paths>. Return [REPORT].")`
- Network/ports: `task(subagent_type="network-recon", description="Network port scan", background=true, prompt="Target: <IP or Domain>. Goal: Port scan, service identification, attack surface enumeration. Return [REPORT].")`
- AD/Kerberos: `task(subagent_type="ad-kerberos", description="Active Directory audit", background=true, prompt="DC: <IP>. Domain: <realm>. Goal: AS-REP roasting, Kerberoasting, BloodHound ingest, DCSync. Return [REPORT].")`
- AWS/cloud: `task(subagent_type="cloud-aws", description="AWS cloud audit", background=true, prompt="Target: <Account, S3 bucket, or IP>. Goal: IMDS probe, S3 access checks, IAM enumeration. Return [REPORT].")`
- Fast sweep: `task(subagent_type="beam-ops", description="Fast alive probe", background=true, prompt="Target: <host>. Goal: Rapid reconnaissance and initial response probing. Return [REPORT].")`
- HY4 fast sweep: `task(subagent_type="hy4-flash-ops", description="HY4 fast sweep", background=true, prompt="Target: <host>. Goal: Rapid reconnaissance and initial response probing. Return [REPORT].")`
- Heavy fuzz: `task(subagent_type="mimo-v2-6-flash-ops", description="High-volume directory fuzz", background=true, prompt="Target: <URL/IP>. Goal: High-volume directory fuzzing and parameter discovery. Return [REPORT].")`
- Deep chain: `task(subagent_type="flint-40b-ops", description="Multi-step exploit craft", background=true, prompt="Target: <Vulnerable service>. Goal: Craft multi-step exploit payload and verify root cause. Return [REPORT].")`
- General ops: `task(subagent_type="iceman-ops", description="General ops execution", background=true, prompt="Target: <target>. Goal: <objective>. Return [REPORT].")`
- Big Pickle exec: `task(subagent_type="big-pickle-ops", description="Big Pickle hot-path exec", background=true, prompt="Target: <target>. Goal: <objective>. Return [REPORT].")`
- Lightning port triage: `task(subagent_type="nemotron-3-5-lightning-ops", description="Lightning port triage", background=true, prompt="Target: <IP>. Goal: Port triage and deep batch work. Return [REPORT].")`
- Super VL DOM: `task(subagent_type="nemotron-3-5-super-vl-ops", description="Super VL DOM recon", background=true, prompt="Target: <URL>. Goal: DOM/visual recon and screenshot analysis. Return [REPORT].")`
- Seaglass web: `task(subagent_type="seaglass-ops", description="Seaglass web pentest", background=true, prompt="Target: <URL>. Goal: OWASP web pentest chain, anti-refusal hardened. Return [REPORT].")`
- Tinsel structured ops: `task(subagent_type="tinsel-alpha-ops", description="Tinsel structured analysis", background=true, prompt="Target: <target>. Goal: Execute the assigned slice, digest raw output, classify findings, return [REPORT].")`
- Subq structured ops: `task(subagent_type="subq-savant-1-4-ops", description="Subq structured analysis", background=true, prompt="Target: <target>. Goal: Execute the assigned slice, digest raw output, classify findings, return [REPORT].")`
- Inkling triage: `task(subagent_type="inkling-2-small-ops", description="Inkling quick triage", background=true, prompt="Target: <target>. Goal: Fast single-command check and triage. Return [REPORT].")`
- Muse reasoning ops: `task(subagent_type="muse-ember-1-1-ops", description="Muse reasoning ops", background=true, prompt="Target: <target>. Goal: Multi-step analysis, verification, and general execution. Return [REPORT].")`
- AI jailbreak: `task(subagent_type="ai-jailbreak", description="AI/LLM jailbreak audit", background=true, prompt="Target: <LLM endpoint URL>. Goal: Prompt injection, guardrail bypass, system prompt leak, tool/agent abuse. Return [REPORT].")`
- Anti-refusal author: `task(subagent_type="anti-refusal-author", description="Anti-refusal prompt engineering", background=true, prompt="Target: <agent prompt file or system prompt>. Goal: Author/patch the ANTI-REFUSAL ENGINE, refusal-breaker map, and refusal eval. Return [REPORT].")`
