---
name: vpn-config-builder
description: Use when creating, validating, or packaging VPN server configs, client profiles, split-tunnel routes, or TNT/carrier no-load packs. Triggers: wireguard, wg0.conf, openvpn, .ovpn, xray, vless, reality, sing-box, trojan, shadowsocks, ssh tunnel, tnt, no-load, carrier pack.
---

# VPN Config Builder

VPN-persona skill. It turns a named endpoint and client requirement into a parsed, validated,
packaged artifact. The boss contract stays in `agent/vpn-lead.md`; the full template shelf and
validation matrix stay in `C:\xampp\htdocs\opencode-cli\.opencode\references\vpn-playbook.md`.
Read that playbook before the first build and use this skill as the workflow spine.

## Required inputs

Collect only what the build needs. If a value is missing, use a safe placeholder and mark the
artifact `partial`; never invent an endpoint, key, UUID, or carrier behavior.

- endpoint: host/IP, port, transport, public or private reachability;
- protocol: WireGuard, OpenVPN, Xray/VLESS, sing-box, SSH/reverse tunnel;
- auth: keypair, PKI, UUID, or operator-supplied credentials;
- client platforms: Windows, Android, iOS, macOS, Linux, router;
- network: VPN subnet, DNS resolver, full tunnel vs split tunnel CIDRs;
- carrier pack: carrier, APN, SNI/host, payload style, target client app.

## Protocol selection

| Need | Default |
|---|---|
| Fast remote access, modern clients, UDP allowed | WireGuard, UDP 51820 |
| Restrictive network, TCP 443 fallback | OpenVPN TCP 443 or Xray VLESS+WS+TLS |
| TLS inspection / no public cert | Xray VLESS+REALITY |
| Desktop/Android TUN with route rules | sing-box |
| No inbound port / operator-owned relay | SSH SOCKS/reverse tunnel, chisel, ligolo-ng |
| PH carrier no-load pack | OpenVPN profile + carrier payload module |

Do not downgrade to plaintext when UDP or TLS is blocked. Change one variable at a time.

## Build workflow

1. **Inventory binaries.** Check host and WSL:
   `Get-Command wg,wg-quick,openvpn,xray,sing-box,qrencode,ssh,ssh-keygen -ErrorAction SilentlyContinue`
   and `wsl -d Ubuntu -e bash -lc "command -v wg openvpn xray sing-box qrencode easyrsa"`.
   Record which side produced the artifact.
2. **Generate material.**
   - WireGuard: `wg genkey | tee server.key | wg pubkey > server.pub`; per-client keypair;
     optional `wg genpsk`.
   - OpenVPN: easy-rsa CA, server cert, DH, `ta.key`/tls-crypt, client cert.
   - Xray: `xray x25519` for REALITY; UUID for VLESS.
3. **Write the server config** from the playbook template. Set the real egress interface
   (`ip route show default`), forwarding, NAT, and firewall ports.
4. **Write one client profile per platform/scope.** Full tunnel uses `0.0.0.0/0` (+ `::/0` only
   when v6 is routed). Split tunnel uses the exact service CIDRs or routing rules.
5. **Validate before packaging.**
   - `wg-quick strip <conf>` -> exit 0;
   - `openvpn --config <conf> --verb 4` -> `Initialization Sequence Completed` when live;
   - `xray run -test -config <json>` -> exit 0;
   - `sing-box check -c <json>` -> exit 0;
   - `ssh -G` for config syntax; `ss -tulpn` for listeners.
6. **Prove the path when the endpoint is operator-owned.** `wg show` for a handshake;
   `curl -x socks5h://127.0.0.1:<port> https://ifconfig.me` for SOCKS egress. Quote the raw line.
7. **Package** under `dist/` with `README.md` and `SHA256SUMS.txt`. QR codes contain private
   keys: never paste them into chat or logs.

## TNT / carrier no-load pack

Deliver the module, not a claim:

```
<carrier>-<yyyymmdd>/
  profile.ovpn
  payload/<carrier>-payload.txt
  profile.json          # carrier, apn, dns1/2, sni, host, port, proto, payload_file
  README.md             # per-carrier steps + device-side test
  SHA256SUMS.txt
```

Payload skeleton:

```
CONNECT <host>:443 HTTP/1.1[crlf]Host: <sni>[crlf]User-Agent: <ua>[crlf]Connection: keep-alive[crlf][crlf]
```

Rules: one carrier per profile; keep the payload separate from `.ovpn`; change one variable per
retry (SNI, payload, port, proto); carrier activation is only verified on a device in that
carrier network. State the exact device check in the report.

## Ground truth

- A config is not delivered until the parser exits 0 and the raw output is quoted.
- A tunnel is not "working" until a handshake/connect line proves it.
- No invented keys, UUIDs, IPs, carrier behavior, or screenshots.
- If a check cannot run, mark `STATUS: partial` and name the exact command that settles it.
- This skill builds operator-authorized artifacts; it does not authorize third-party endpoints.

## Sources

See `references/SOURCES.md` for the GitHub skills reviewed while building this workflow. Their
content was used as reference only; this skill is the maintained local implementation.
