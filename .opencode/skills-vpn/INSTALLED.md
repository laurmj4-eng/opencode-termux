# VPN skill shelf — installed sources

Installed 2026-12-07. Only the VPN persona loads this shelf through
`persona/opencode.vpn.jsonc` -> `skills.paths` -> `.opencode/skills-vpn`. The hacker/default
personas keep the shared `.opencode/skills` shelf.

## Installed

| Local skill | Source | Commit | License | Notes |
|---|---|---|---|---|
| `vpn-config-builder` | local | n/a | repo | Workflow spine authored from `agent/vpn-lead.md`, `.opencode/references/vpn-playbook.md`, and the reviewed sources below |
| `3x-ui-setup` | [AndyShaman/3x-ui-skill](https://github.com/AndyShaman/3x-ui-skill) | `d37ec72c01bfe076fc3cba34ecdd7cabcd8e47d7` | MIT | Contains `curl \| bash` and acme.sh installer steps; review every remote script before running |
| `vpn-setup` | [sickn33/agentic-awesome-skills](https://github.com/sickn33/agentic-awesome-skills) | `4f100670bac7eaaa43d11912a860df53db0e66a4` | MIT | Docs-only; helper scripts/templates are not bundled |
| `vpn` | [chaterm/terminal-skills](https://github.com/chaterm/terminal-skills) | `464c2954287ad0c0b9addb1ebfbb2150ddc0de24` | Apache-2.0 | Chinese-language; WireGuard, OpenVPN, strongSwan IPsec |
| `homelab-wireguard-vpn` | [ondoz03/hermes-ecc-opencode](https://github.com/ondoz03/hermes-ecc-opencode) | `0fd619e53fff97487a69d616ed907365091b9ae0` | no repo-level LICENSE found | Community-origin; internal use until licensing is clarified |
| `networking` | [iuliandita/skills](https://github.com/iuliandita/skills) | `08994a745152d28e749975c34dd9ea7934ba0ceb` | MIT | Broad networking reference; VPN, DNS, firewall, routing |
| `routeros-vpn` | [wiresage/routeros-skills](https://github.com/wiresage/routeros-skills) | `11afbc8311837c630ba103372c637cd65d6c8b84` | MIT | MikroTik RouterOS 7 VPNs and tunnels |
| `tailscale-vpn-coexist` | [kyzdes/tailscale-vpn-coexist-skill](https://github.com/kyzdes/tailscale-vpn-coexist-skill) | `c77f8e33776822ccdad91dabae2655592bbaa99d` | MIT | Tailscale vs global-tunnel client conflicts |
| `wireguard` | [TerminalSkills/skills](https://github.com/TerminalSkills/skills) | `42289059901710441bfa8081c08c3a9f36b93f9c` | Apache-2.0 | WireGuard deployment, peers, split tunnel, QR |
| `vpn-tunnel-forensics` | [0xlucipher/unified-dfir-skills](https://github.com/0xlucipher/unified-dfir-skills) | `a84a3d83ccf33a1b550b25b5b8b0bca34d9f9d79` | Apache-2.0 | DFIR/verification: VPN session and tunnel analysis |
| `vpnopsnyx` | [nyxon-tech/vpnopsnyx](https://github.com/nyxon-tech/vpnopsnyx) | `1d8cb46f0895b5f4225f8bd539f5d482ecfab5a4` | MIT | Large VPN fleet/panel/tunnel ops skill with scripts and references |
| `x-ui-deploy` | [ystyleb/claude-vpn-skill](https://github.com/ystyleb/claude-vpn-skill) | `1ecbffc6b7bc06f570fbc6c73454f3805144d6f1` | no LICENSE file found | Mirror of the deleted `henrywen98/claude-vpn-skill`; internal use until licensing is clarified |

## Reviewed but unavailable

- `henrywen98/claude-vpn-skill` — repository returned 404 at install time; the `ystyleb` mirror was installed instead.
- `huasanai/vps-vpn-setup` — repository returned 404 at install time; not installed.

## Safety notes

- A prompt-injection/private-key scan over all installed skills found no injected system prompts
  and no private key material.
- Several deployment skills legitimately contain remote installer commands such as
  `curl … | bash` (3x-ui, Tailscale, acme.sh). Treat those as remote code execution: read the
  script, pin it, or run the equivalent manual steps before executing.
- Carrier/TNT behavior still requires device-side proof; none of these skills change that rule.

## VPN MCPs

The VPN overlay registers two MCP servers, not the hacker set:

- `dns-security-mcp` — installed Node package; DNS/domain checks for VPN endpoints and records.
- `fetch` — `uvx mcp-server-fetch`; fetches docs and GitHub raw/API URLs without a token. Proxy
  env is cleared for direct egress on this host.

A dedicated GitHub MCP is not registered because no `GITHUB_TOKEN`/`gh`/`github-mcp-server` is
available. The `fetch` server covers unauthenticated GitHub reads; add a token-backed GitHub MCP
later if authenticated repository access is needed.
