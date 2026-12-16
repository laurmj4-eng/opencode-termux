---
name: vpn-tunnel-forensics
description: >-
  Analyze VPN tunnel logs and traffic to investigate unauthorized access, credential abuse,
  split-tunneling violations, and covert data exfiltration through encrypted tunnels.
  Trigger phrases: "VPN forensics", "VPN tunnel analysis", "IPSec investigation",
  "WireGuard forensics", "OpenVPN logs", "VPN credential abuse", "split tunnel violation",
  "unauthorized VPN connection", "VPN session analysis".
  Do NOT use for general PCAP analysis (use network-forensics-pcap) or firewall log
  investigation (use firewall-log-investigation).
license: Apache-2.0
metadata:
  version: "0.1.0"
  author: "unified-dfir-skills contributors"
  category: "forensics"
  platforms: "any"
  tools_referenced: "strongSwan, OpenVPN, WireGuard, Cisco AnyConnect, Palo Alto GlobalProtect, Wireshark"
  tags: "vpn, ipsec, wireguard, openvpn, tunnel-forensics, remote-access, exfiltration"
  mitre_attack: "T1572, T1573, T1021, T1133, T1048"
  d3fend: "D3-NTA, D3-CA, D3-NTSA, D3-PMAD"
  nist_csf: "DE.AE-02, RS.AN-03, DE.CM-01"
  source: "unified-dfir-skills"
inputs:
  - name: "vpn_evidence"
    description: "VPN server logs, authentication logs, session metadata, traffic volume statistics, firewall logs showing tunnel traffic."
    required: true
  - name: "investigation_context"
    description: "Suspected abuse type (credential theft, exfiltration, unauthorized access), user accounts of interest, time window, VPN platform details."
    required: false
outputs:
  - name: "vpn_findings"
    description: "Anomalous sessions, credential abuse evidence, impossible travel, data transfer anomalies, policy violations."
  - name: "session_timeline"
    description: "Chronological VPN session activity with source IPs, durations, data volumes, and authentication events."
---

# VPN Tunnel Forensics

## What this skill does

- Reconstructs VPN session timelines including connection, authentication, data transfer, and disconnection events.
- Identifies credential abuse patterns: impossible travel, concurrent sessions, unusual source geolocations.
- Detects split-tunneling policy violations and unauthorized network access through VPN.
- Analyzes data transfer volumes for potential exfiltration through encrypted tunnels.
- Correlates VPN activity with endpoint/AD logs to establish full user session context.
- Identifies tunnel-within-tunnel configurations used to evade monitoring.

## When to use

- Investigating unauthorized remote access via compromised VPN credentials.
- Detecting data exfiltration through legitimate VPN connections.
- Analyzing VPN logs after credential breach or password spray attack.
- Investigating split-tunnel violations or policy bypass attempts.
- Post-incident reconstruction of attacker lateral movement via VPN.

**Do not use** this skill for: general encrypted traffic analysis without VPN context (use `tls-certificate-forensics`), or firewall rule analysis (use `firewall-log-investigation`).

## Safety / privacy notes

- VPN logs contain employee location data — handle with privacy considerations.
- Redact source IP addresses that could identify home locations in external reports.
- Note jurisdictional implications when VPN connections cross international boundaries.
- Preserve original logs with chain of custody documentation.

## Prerequisites

- VPN server/concentrator logs (authentication events, session metadata)
- Network traffic statistics for VPN tunnels (bytes transferred, duration)
- User directory (AD/LDAP) for account correlation
- GeoIP database for source IP location analysis
- Firewall logs showing VPN traffic patterns (optional)

## Skill instructions

> **Role**: You are a network forensics analyst specializing in VPN infrastructure investigation.
>
> **Task**: Analyze VPN tunnel evidence to identify unauthorized access, credential abuse, and data exfiltration. Reconstruct session timelines and produce actionable findings.
>
> **Inputs**:
> - `{{vpn_evidence}}`: VPN server logs, session metadata, traffic statistics
> - `{{investigation_context}}`: Suspected abuse type, accounts of interest, time window
>
> **Constraints**:
> - Do not hallucinate IP addresses, usernames, or session IDs.
> - Account for legitimate reasons for unusual patterns (travel, VPN failover, mobile roaming).
> - Encrypted tunnel contents cannot be inspected without endpoint data — note this limitation.
> - Track confidence per finding: High / Medium / Low.
> - Correlate VPN sessions with other authentication sources when available.
>
> **Deliverables**:
> 1) **Session Analysis** — anomalous VPN sessions with evidence (impossible travel, concurrent auth, unusual hours/volumes)
> 2) **Credential Assessment** — whether credentials were compromised, reused, or legitimately used
> 3) **Data Transfer Analysis** — unusual upload/download volumes, destination correlation
> 4) **Gaps & limitations** — what encrypted content hides, missing correlation data
> 5) **Next actions** — credential rotation, session termination, enhanced monitoring, MFA enforcement

## Workflow

### Step 1: Establish VPN Session Baseline

Map normal VPN usage patterns: typical connection hours, source geolocations, session durations, data transfer volumes per user/group. Identify the VPN platform and available log fields.

### Step 2: Identify Anomalous Sessions

Flag sessions with: impossible travel (geolocation vs. time), concurrent authentications from different IPs, connections outside normal business hours, unusual session durations, abnormal data volumes.

### Step 3: Credential Analysis

Check authentication logs for: failed attempts before success (brute force), password spray patterns, MFA bypass attempts, certificate-based auth anomalies, shared credential indicators.

### Step 4: Data Transfer Investigation

Analyze bytes transferred per session. Compare against user baseline. Identify large upload sessions (potential exfiltration). Correlate with known sensitive data repositories accessed.

### Step 5: Correlate & Recommend

Cross-reference VPN findings with endpoint logs, AD authentication, and application access logs. Produce timeline and recommend: credential reset, session revocation, MFA changes, monitoring rules.

## Compatibility

- Claude Code / Claude.ai: Full SKILL.md as system prompt or skill file; fill `{{placeholders}}` in-chat.
- GitHub Copilot: Use as custom instruction or skill file; "Skill instructions" section is the core prompt.
- Any agentskills.io-compatible agent: Standard SKILL.md discovery and activation applies.
