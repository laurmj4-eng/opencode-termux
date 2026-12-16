# VPN skill sources reviewed

These public skills were reviewed while shaping `vpn-config-builder`. They are reference sources,
not vendored code. Check each repository's license before copying anything into this tree.

| Source | What it covers | Why it matters |
|---|---|---|
| [sickn33/agentic-awesome-skills — vpn-setup](https://github.com/sickn33/agentic-awesome-skills/blob/main/plugins/agentic-awesome-skills-claude/skills/vpn-setup/SKILL.md) | WireGuard + OpenVPN server/client setup, routing, DNS, CA handling | Closest general VPN-builder workflow |
| [TerminalSkills/skills — wireguard](https://github.com/TerminalSkills/skills/blob/main/skills/wireguard/SKILL.md) | WireGuard deploy, peers, split tunnel, site-to-site, QR provisioning | WireGuard depth |
| [chaterm/terminal-skills — vpn](https://github.com/chaterm/terminal-skills) | WireGuard, OpenVPN, strongSwan IPsec config and management | Multi-protocol coverage |
| [ondoz03/hermes-ecc-opencode — homelab-wireguard-vpn](https://github.com/ondoz03/hermes-ecc-opencode/blob/main/skills/ecc-full/homelab-wireguard-vpn/SKILL.md) | WireGuard homelab server, peers, split/full tunnel, mobile clients | OpenCode-compatible skill format |
| [henrywen98/claude-vpn-skill](https://github.com/henrywen98/claude-vpn-skill) | VLESS + XHTTP + TLS + Cloudflare CDN VPS deployment, 3x-ui, client links | Xray/VLESS deployment path |
| [AndyShaman/3x-ui-skill](https://github.com/AndyShaman/3x-ui-skill) | VPS hardening, 3x-ui, VLESS+REALITY, subscription link, client setup | REALITY and server hardening |
| [nyxon-tech/vpnopsnyx](https://github.com/nyxon-tech/vpnopsnyx) | VPN panels, nodes, tunnels, relays, DNS, real-byte health checks | Ops/validation discipline |
| [wiresage/routeros-skills — routeros-vpn](https://github.com/wiresage/routeros-skills/blob/master/skills/routeros-vpn/SKILL.md) | MikroTik RouterOS WireGuard/L2TP/SSTP/OpenVPN, routing, MTU, firewall | Router-based VPN variant |
| [iuliandita/skills — networking](https://github.com/iuliandita/skills/blob/main/skills/networking/SKILL.md) | Protocol selection, DNS, firewalls, routing, VPN overlays | Selection and troubleshooting matrix |
| [huasanai/vps-vpn-setup](https://github.com/huasanai/vps-vpn-setup) | VPS + VPN + Clash deployment, subscription flow | VPS-to-client handoff |
| [kyzdes/tailscale-vpn-coexist-skill](https://github.com/kyzdes/tailscale-vpn-coexist-skill) | Tailscale vs global-tunnel coexistence, routing and proxy fixes | Multi-tunnel client conflicts |
| [0xlucipher/unified-dfir-skills — vpn-tunnel-forensics](https://github.com/0xlucipher/unified-dfir-skills/blob/main/forensics/vpn-tunnel-forensics/SKILL.md) | VPN session/authentication/transfer analysis | Post-build verification and logs |

## Local source of truth

The maintained build templates and validation matrix remain:

- `agent/vpn-lead.md` — boss contract and TNT layout;
- `.opencode/references/vpn-playbook.md` — protocol templates, validation matrix, packaging.

If an external source conflicts with the local playbook, follow the local playbook and note the
difference.
