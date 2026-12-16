---
name: tailscale-vpn-coexist
description: Make Tailscale reach peers while a global-tunnel VPN client (Shadowrocket, Hiddify, sing-box, Clash/Mihomo, NekoBox) is ON, on macOS or Ubuntu/Linux. Use when a tailnet peer (server, machine, MagicDNS `*.ts.net` name) is unreachable only while the VPN is enabled — ping/ssh/curl time out, a `.ts.net` URL gives 503 in the browser but works with VPN off, or the user says "tailscale conflicts with my VPN", "can't reach my server with VPN on", "не работает tailscale с впн/shadowrocket/hiddify", "100.64 недоступен", "MagicDNS не резолвит при VPN". Diagnoses the two independent failure layers (routing + system proxy) and applies persistent fixes. Also covers exposing a service as clean HTTPS via `tailscale serve`.
---

# Tailscale ⇄ global-VPN coexistence

A global-tunnel VPN client hijacks Tailscale's CGNAT range **`100.64.0.0/10`** (and MagicDNS `100.100.100.100`), so tailnet peers die while the VPN is on. **It breaks in TWO independent layers — fix BOTH:**

| Layer | Who breaks | Fix |
|---|---|---|
| **Routing** | CLI: ping/ssh/curl/apps | keep `100.64.0.0/10` routed via the Tailscale interface |
| **System proxy** | browsers (+ anything reading the system proxy) | make `*.ts.net` bypass the VPN's HTTP proxy |

Full worked example + all commands: **`references/playbook.md`** (read it for depth; the macOS+Shadowrocket case there is real).

## Step 0 — Diagnose in this order (don't skip)
1. **Tunnel alive?** `tailscale ping <peer>` — uses tailscaled's own socket, independent of OS routes. Works here but `ping`/`curl` don't ⇒ routing problem (90% of cases).
2. **Where do packets really go?**
   - macOS: `route -n get <peer-ip>` → interface must be Tailscale's `utunN` (the one whose `inet` == `tailscale ip -4`), NOT the VPN's utun or the LAN gateway.
   - Linux: `ip route get <peer-ip>` → must be `dev tailscale0`. Also `ip rule show`, `ip route show table 52`, and **`sudo nft list ruleset | grep -iE 'tproxy|redirect'`** (Linux VPNs often hijack via nftables, not routes).
3. **🔴 `nc -z` LIES.** The VPN's TUN completes the TCP handshake locally, so `nc -z <peer> <port>` says "succeeded" on ANY port with no data flowing. Verify at app layer instead:
   `(sleep 2) | nc -G 4 <peer-ip> 22 | head -1` → real `SSH-2.0-…` banner, or empty = you're NOT reaching the service.
4. **Proxy layer (for the browser):** macOS `scutil --proxy` (look at ExceptionsList + ExcludeSimpleHostnames); Linux `env | grep -i proxy`, `gsettings get org.gnome.system.proxy ignore-hosts`. Compare `curl --noproxy '*' https://<node>.<tailnet>.ts.net/` (direct) vs the same through the proxy — direct 200 / proxy 503 ⇒ fix layer 2.

## Step 1 — Fix routing (Layer 1)

**macOS** (Tailscale routes are IFSCOPE-scoped and lose to the VPN's unscoped routes):
```bash
sudo route -n delete -net 100.64.0.0/10 <lan-gateway>        # if VPN added a bad one
sudo route -n add    -net 100.64.0.0/10 -interface <ts-utun> # unscoped, wins by longest-prefix
```
Persist with a LaunchDaemon that re-pins every 10s (the route dies on every VPN reconnect, and the utun number changes). Script finds the Tailscale utun dynamically:
```sh
TS_IP=$(tailscale ip -4 | head -1)
TS_IF=$(ifconfig | awk -v ip="$TS_IP" '/^utun/{n=$1;sub(/:/,"",n)} $1=="inet" && $2==ip {print n; exit}')
CUR=$(route -n get -net 100.64.0.0 | awk '/interface:/{print $2}')
[ "$CUR" != "$TS_IF" ] && { route -n delete -net 100.64.0.0/10 2>/dev/null; route -n add -net 100.64.0.0/10 -interface "$TS_IF"; }
```
→ `/Library/LaunchDaemons/…plist` with `RunAtLoad=true`, `StartInterval=10`. (Full script + plist in playbook §2.2.)

**Ubuntu/Linux** (policy routing, Tailscale uses table 52):
```bash
# preferred: bypass 100.64/10 inside the VPN client (Hiddify/sing-box: outbound "direct"; Clash: IP-CIDR,100.64.0.0/10,DIRECT,no-resolve)
# or force it via a high-priority rule (priority LOWER than the VPN's rules — check `ip rule show`):
sudo ip rule add to 100.64.0.0/10 lookup 52 priority 5000
ip route get 100.95.226.21    # → dev tailscale0
# if hijack is via nftables/TPROXY: sudo nft insert rule inet <table> <chain> ip daddr 100.64.0.0/10 return
```
Persist with a **systemd service + timer** (`OnUnitActiveSec=10`) that re-applies the rule/route. (Full units in playbook §3.3.)

## Step 2 — Fix the system proxy (Layer 2, for browsers)
The browser sends `*.ts.net` (dotted names) to the VPN's HTTP proxy, which can't reach `100.x`. Add `*.ts.net` (+ `100.64.0.0/10`) to the client's **own** proxy-bypass — the VPN overwrites OS-level proxy exceptions, so it must be set inside the client:
- **Shadowrocket:** config `[General]` → `skip-proxy = …, *.ts.net, 100.64.0.0/10` → reconnect. Verify `scutil --proxy | grep ts.net`. (Config is binary plist in `rule.db` — edit via the app's plain-text editor, not externally.)
- **Clash/Mihomo, sing-box, etc.:** the equivalent bypass/`no_proxy` list.
- **Linux extras:** `export no_proxy="localhost,127.0.0.1,.ts.net,100.64.0.0/10"` and `gsettings set org.gnome.system.proxy ignore-hosts "['localhost','127.0.0.0/8','::1','.ts.net','100.64.0.0/10']"`.
- ❌ Do NOT waste time on `[Rule] DOMAIN-SUFFIX,ts.net,DIRECT`, `[Host]`, or `networksetup -setproxybypassdomains` — none of them change whether the browser uses the proxy.
- Simple dotless names (`myserver`) often already bypass the proxy (macOS `ExcludeSimpleHostnames=1`).

## Step 3 — (optional) Clean HTTPS name, no port
On the peer that hosts a web UI: `sudo tailscale serve --bg <port>` → `https://<node>.<tailnet>.ts.net` with a valid Let's Encrypt cert. Requires **HTTPS Certificates** enabled in the tailnet admin (`https://login.tailscale.com/admin/dns`).

## Step 4 — Verify (run after every change)
```bash
tailscale ping <peer>                                  # tunnel alive
route -n get <peer-ip> | grep interface                # macOS → Tailscale utun
ip route get <peer-ip>                                 # Linux → dev tailscale0
(sleep 2) | nc -G 4 <peer-ip> 22 | head -1             # real SSH banner (NOT nc -z)
scutil --proxy | grep ts.net                           # macOS: *.ts.net present
curl --noproxy '*' -o /dev/null -w '%{http_code}\n' https://<node>.<tailnet>.ts.net/   # 200
route -n get 1.1.1.1 / ip route get 1.1.1.1            # regression: normal internet STILL via VPN
```

## Gotchas (learned the hard way)
- `nc -z` succeeds on any port because the VPN TUN fakes the handshake — always check a real app-layer response.
- `tailscale ping` working ≠ fixed — it bypasses the OS route table.
- The VPN's "Bypass reserved IPs" sends `100.64.0.0/10` to the **physical LAN gateway** (correct for real LANs, fatal for CGNAT).
- Fixing routing does NOT fix the browser (separate proxy layer).
- Fixes vanish on VPN reconnect and the interface number changes → always persist + resolve the interface dynamically.
- Never disable the VPN's global mode "to make it work" — goal is BOTH: tailnet direct, everything else through the VPN.
