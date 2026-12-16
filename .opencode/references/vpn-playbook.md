# VPN PLAYBOOK - CONFIG TEMPLATES AND VALIDATION (on-demand reference)

Read before the first build dispatch. `agent/vpn-lead.md` is the boss contract; this file is the
template shelf. Every template is a starting point: fill placeholders from operator scope, then
validate with a raw command before calling it a deliverable.

## 0. Binary inventory (run first)

```powershell
Get-Command wg,wg-quick,openvpn,xray,sing-box,qrencode,ssh,ssh-keygen,socat,stunnel -ErrorAction SilentlyContinue | Select-Object Name,Source
wsl -d Ubuntu -e bash -lc "command -v wg openvpn xray sing-box qrencode easyrsa chisel socat stunnel"
```

Host vs WSL: `wg`/`wg-quick`/`openvpn`/`easyrsa`/`xray`/`sing-box`/`qrencode` usually live in WSL
on this machine. Server deployment commands run over SSH on the operator-owned endpoint. Windows
clients import `.conf`/`.ovpn` in the WireGuard/OpenVPN GUI; never claim a Windows import you did
not perform.

## 1. WireGuard

### 1.1 Keys

```bash
wg genkey | tee server.key | wg pubkey > server.pub
wg genkey | tee client1.key | wg pubkey > client1.pub
chmod 600 server.key client1.key
```

### 1.2 Server `wg0.conf`

```ini
[Interface]
Address = 10.8.0.1/24, fd42:8:8::1/64
ListenPort = 51820
PrivateKey = <SERVER_PRIVATE_KEY>
PostUp = sysctl -w net.ipv4.ip_forward=1; iptables -A FORWARD -i wg0 -j ACCEPT; iptables -t nat -A POSTROUTING -o eth0 -j MASQUERADE
PostDown = iptables -D FORWARD -i wg0 -j ACCEPT; iptables -t nat -D POSTROUTING -o eth0 -j MASQUERADE

[Peer]
# client1
PublicKey = <CLIENT1_PUBLIC_KEY>
AllowedIPs = 10.8.0.2/32, fd42:8:8::2/128
```

- Replace `eth0` with the real egress interface (`ip route show default`).
- Enable IPv6 forwarding only if the endpoint has a routed v6 prefix.
- Start: `wg-quick up wg0`; persist: `systemctl enable --now wg-quick@wg0`.
- Proof: `wg show` -> interface line + peer line + `latest handshake: <n> seconds ago`.

### 1.3 Client `client1.conf` (full tunnel)

```ini
[Interface]
PrivateKey = <CLIENT1_PRIVATE_KEY>
Address = 10.8.0.2/32, fd42:8:8::2/128
DNS = 1.1.1.1, 2606:4700:4700::1111
MTU = 1420

[Peer]
PublicKey = <SERVER_PUBLIC_KEY>
Endpoint = <SERVER_IP>:51820
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
```

Split tunnel: replace `AllowedIPs` with the exact CIDRs of the services in scope (for example
`10.8.0.0/24, 172.16.4.0/24`) and drop `::/0` when the client has no v6 route. Keep DNS explicit.

### 1.4 Handoff

```bash
qrencode -t ansiutf8 < client1.conf      # terminal QR
qrencode -t png -o client1.png < client1.conf
```

Windows import: WireGuard app -> Import tunnel(s) from file -> `client1.conf`. Proof on Windows:
`wg show` inside the app or `Get-NetAdapter`/`Test-NetConnection` for the tunnel address.

## 2. OpenVPN

### 2.1 PKI (easy-rsa)

```bash
make-cadir ~/ca && cd ~/ca
./easyrsa init-pki
./easyrsa build-ca nopass                 # CA
./easyrsa gen-req server nopass           # server key
./easyrsa sign-req server server
./easyrsa gen-dh
openvpn --genkey secret ta.key            # tls-crypt key
./easyrsa gen-req client1 nopass
./easyrsa sign-req client client1
```

### 2.2 Server `server.conf`

```ini
port 1194
proto udp
dev tun
topology subnet
ca ca.crt
cert server.crt
key server.key
dh dh.pem
tls-crypt ta.key
server 10.9.0.0 255.255.255.0
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 1.1.1.1"
keepalive 10 120
cipher AES-256-GCM
data-ciphers AES-256-GCM:AES-128-GCM
persist-key
persist-tun
user nobody
group nogroup
verb 3
```

- Firewall/NAT: forward `1194/udp` (and `443/tcp` fallback), `MASQUERADE` on the egress interface.
- Live proof: run in foreground, expect `Initialization Sequence Completed`; then install a
  systemd unit and verify `systemctl status openvpn-server@<name>`.

### 2.3 Client `client1.ovpn`

```ini
client
dev tun
proto tcp
remote <SERVER_IP> 443
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
cipher AES-128-CBC
auth SHA1
verb 3
<ca>
...
</ca>
<cert>
...
</cert>
<key>
...
</key>
<tls-crypt>
...
</tls-crypt>
```

- `proto tcp` + `443` is the restrictive-network profile; keep a `udp` + `1194` copy.
- `remote-cert-tls server` is mandatory; never ship `verify-none`/`insecure` profiles.
- Split tunnel: add `route-nopull`, then explicit `route <CIDR> <MASK>` lines and
  `pull-filter ignore "redirect-gateway"`.

## 3. Xray-core

### 3.1 VLESS + WS + TLS (server)

```json
{
  "log": { "loglevel": "warning" },
  "inbounds": [{
    "port": 443,
    "protocol": "vless",
    "settings": {
      "clients": [{ "id": "<UUID>", "flow": "" }],
      "decryption": "none"
    },
    "streamSettings": {
      "network": "ws",
      "security": "tls",
      "tlsSettings": { "certificates": [{ "certificateFile": "/etc/xray/fullchain.pem", "keyFile": "/etc/xray/privkey.pem" }] },
      "wsSettings": { "path": "/ws" }
    }
  }],
  "outbounds": [{ "protocol": "freedom" }]
}
```

### 3.2 VLESS + REALITY (server, no public cert)

```json
{
  "inbounds": [{
    "port": 443,
    "protocol": "vless",
    "settings": { "clients": [{ "id": "<UUID>", "flow": "xtls-rprx-vision" }], "decryption": "none" },
    "streamSettings": {
      "network": "tcp",
      "security": "reality",
      "realitySettings": {
        "dest": "<front-domain>:443",
        "serverNames": ["<front-domain>"],
        "privateKey": "<REALITY_PRIVATE_KEY>",
        "shortIds": ["<SHORT_ID>"]
      }
    }
  }],
  "outbounds": [{ "protocol": "freedom" }]
}
```

Key generation: `xray x25519` -> private/public pair. Client mirrors the inbound with a socks
inbound (`10808`) and the server's public key + short id.

### 3.3 Client (socks + vless outbound)

```json
{
  "inbounds": [{ "port": 10808, "protocol": "socks", "settings": { "udp": true } }],
  "outbounds": [{
    "protocol": "vless",
    "settings": { "vnext": [{ "address": "<SERVER_IP>", "port": 443, "users": [{ "id": "<UUID>", "encryption": "none", "flow": "" }] }] },
    "streamSettings": {
      "network": "ws",
      "security": "tls",
      "tlsSettings": { "serverName": "<SNI>" },
      "wsSettings": { "path": "/ws", "headers": { "Host": "<SNI>" } }
    }
  }]
}
```

Validation: `xray run -test -config config.json` (exit 0). Live proof:
`curl -x socks5h://127.0.0.1:10808 https://ifconfig.me`.

## 4. sing-box

Minimal server check template (VLESS inbound + direct outbound) and TUN client:

```json
{
  "log": { "level": "warn" },
  "inbounds": [{
    "type": "vless",
    "tag": "vless-in",
    "listen": "::",
    "listen_port": 443,
    "users": [{ "uuid": "<UUID>" }],
    "tls": { "enabled": true, "server_name": "<SNI>", "certificate_path": "/etc/sing-box/fullchain.pem", "key_path": "/etc/sing-box/privkey.pem" }
  }],
  "outbounds": [{ "type": "direct", "tag": "direct" }]
}
```

Validation: `sing-box check -c config.json` (exit 0). TUN mode and route rules:
`inbound.tun` + `route.rules` (`domain_suffix`, `ip_cidr`, `package_name`/`process_name`) for
split tunneling. Never enable TUN on a host you do not control.

## 5. SSH tunnels and relays

```bash
# SOCKS5 proxy
ssh -D 1080 -N -C -o ServerAliveInterval=30 user@<endpoint>
# local forward
ssh -L 8443:127.0.0.1:443 -N user@<endpoint>
# reverse forward (operator-owned endpoint only)
ssh -R 4444:127.0.0.1:4444 -N -o ExitOnForwardFailure=yes user@<endpoint>
# persistent
autossh -M 0 -D 1080 -N -C -o ServerAliveInterval=30 -o ServerAliveCountMax=3 user@<endpoint>
```

Proof: `ss -tulpn | findstr 1080` (or WSL `ss -tulpn`), then
`curl -x socks5h://127.0.0.1:1080 https://ifconfig.me`.

Reverse tunnels: `chisel server -p 8080 --reverse` / `chisel client <server>:8080 R:4444:127.0.0.1:4444`;
`ligolo-ng` agent/proxy; `cloudflared tunnel --url http://127.0.0.1:PORT` only for operator-owned
services. Record the generated hostname/port as proof, not as a guess.

## 6. TNT no-load carrier pack (PH)

See `agent/vpn-lead.md` S11.4 for the layout and honesty rule. Package spec:

```json
{
  "carrier": "<TNT|GLOBE|TM|SMART|SUN|DITO>",
  "apn": "<operator-supplied APN>",
  "dns1": "1.1.1.1",
  "dns2": "8.8.8.8",
  "sni": "<carrier-whitelisted host>",
  "host": "<endpoint host>",
  "port": 443,
  "proto": "tcp",
  "mode": "tcp",
  "payload_file": "payload/<carrier>-payload.txt",
  "notes": "device-side activation required; not verifiable off-carrier"
}
```

`payload.txt` skeleton (HTTP Injector / KPN-class module):

```
CONNECT <host>:443 HTTP/1.1[crlf]Host: <sni>[crlf]User-Agent: <ua>[crlf]Connection: keep-alive[crlf][crlf]
```

Rules:
- One carrier per profile; never reuse an APN or SNI across carriers without operator confirmation.
- Keep the payload module separate from the `.ovpn`; the same tunnel config can back multiple
  carrier modules.
- The pack is delivered with `README.md` (per-carrier steps) and `SHA256SUMS.txt`.
- Verification boundary: server config parse + tunnel reachability here; carrier no-load behavior
  only on a device in that carrier network. Name the exact device check in the report.

## 7. Service packs and split tunneling

- Define the service set first: `<service>: domains/CIDRs/apps`.
- WireGuard: per-service `AllowedIPs` lists; one client profile per service group.
- OpenVPN: `route-nopull` + per-service `route` lines; DNS push per group.
- Xray/sing-box: `routing.rules` by `domain_suffix`, `ip_cidr`, `process_name` (desktop) or
  `package_name` (Android). Verify with a rule hit in the log.
- DNS: explicit resolver per profile; record the DNS leak check result.

## 8. Validation matrix (use before packaging)

| Artifact | Command | Pass signal |
|---|---|---|
| WireGuard conf | `wg-quick strip <conf>` | exit 0, parsed config printed |
| WireGuard live | `wg show` | interface + `latest handshake` |
| OpenVPN conf | `openvpn --config <conf> --verb 4` | `Initialization Sequence Completed` (live) |
| Xray json | `xray run -test -config <json>` | exit 0 |
| sing-box json | `sing-box check -c <json>` | exit 0 |
| SOCKS path | `curl -x socks5h://127.0.0.1:<port> https://ifconfig.me` | egress IP printed |
| Listeners | `ss -tulpn` / `Get-NetTCPConnection -State Listen` | expected port bound |
| Artifact hash | `Get-FileHash` / `sha256sum` | hash + file listing recorded |

Anything that cannot be run is reported as `STATUS: partial` with the exact settling command.

## 9. Packaging and handoff

```
dist/
  <service>-<platform>-<transport>-<yyyymmdd>.conf|ovpn|json
  qr/<profile>.png
  README.md            connect steps per platform + DNS/leak notes + rollback
  SHA256SUMS.txt
```

README minimum: endpoint, port/proto, credentials location, connect steps, DNS policy, split
tunnel scope, disconnect/rollback, and the verification command that was actually run. Never ship
keys in the README; reference the file names and hash list.

## 10. Failure pivots

- UDP blocked -> TCP 443 profile (OpenVPN/Xray WS).
- TLS inspection -> REALITY or stunnel-wrapped profile; do not downgrade to plaintext.
- No public IPv4 -> v6-only profile or reverse tunnel to the operator endpoint.
- WSL binary missing -> install in WSL or use the host tool; record which side produced the proof.
- Carrier profile rejected -> change one variable (SNI, payload, port, proto), not the whole pack.
