# Termux / Android launcher

`opencode.sh` is the Termux-native equivalent of `opencode.ps1`. The `opencode`
command on `PATH` is a symlink to this script; the real OpenCode binary stays at
`/data/data/com.termux/files/usr/bin/opencode-1`.

## Install / re-link

```bash
chmod +x opencode.sh
ln -sfn "$PWD/opencode.sh" /data/data/com.termux/files/usr/bin/opencode
```

If the repo moves, re-run the `ln -sfn` line. Override the binary with
`OPENCODE_BIN=/path/to/opencode`.

## Usage

```bash
opencode                          # persona menu (interactive TUI), hacker if scripted
opencode -Persona hacker          # hacker overlay + anti-refusal layer
opencode -Persona default         # web-lead boss + Ops fleet
opencode -Persona vpn             # vpn-lead boss
opencode -MCP                     # enable all 7 hacker MCPs for this launch
opencode -MCPOnly cve,osint       # enable a subset
opencode -Persona vpn -MCPOnly dns,fetch  # opt-in VPN MCPs (paused by default)
opencode -DryRun                  # print resolved state, do not launch
opencode run "..."                # passthrough args go to the real binary
```

The launcher rewrites the persona overlay on every launch:

- `C:\xampp\htdocs\opencode-cli` -> this repo root
- `C:\Users\emili\...` -> `$HOME/...`
- removes the `http://127.0.0.1:8099/v1` dashboard-proxy `baseURL` (the
  dashboard is Windows-only here, so the CLI talks to the normal OpenCode
  provider endpoint)
- swaps `.opencode/prompts/wsl-toolchain.md` for
  `.opencode/prompts/termux-toolchain.md`, so the always-on instruction matches
  Android instead of the Windows/WSL host (the Windows launcher keeps the WSL
  doc)
- points `skills.paths` at the active persona shelves (`.opencode/skills-hacker`
  + `.opencode/skills-ops-core`, or `.opencode/skills-vpn` +
  `.opencode/skills-ops-core` for VPN); `.opencode/skills` is never used, so
  project-level auto-discovery cannot leak attack skills into another persona

It writes `~/.config/opencode/opencode.jsonc`, deploys the persona agent and
plugins, then calls `opencode reload` so the background service picks up the
swap. `-DryRun` skips the reload.

## Skills

Skills are registered through `skills.paths` roots; a root is scanned for
`<id>/SKILL.md` children, so a path pointing straight at one skill directory
loads nothing.

| Persona | Skills | Source |
| ------- | ------ | ------ |
| hacker  | 66     | `.opencode/skills-hacker` (56) + `.opencode/skills-ops-core` (10 shared) |
| vpn     | 21     | `.opencode/skills-vpn` (11) + `.opencode/skills-ops-core` (10 shared) |
| default | 33     | `~/.config/opencode/default-persona-skills` (generated dev shelf) |

The shelves stay separate and share one ops core:

- `.opencode/skills-hacker` - hacker/specialist skills. It is deliberately not
  `.opencode/skills`, because project auto-discovery would otherwise load the
  attack shelf into every persona.
- `.opencode/skills-ops-core` - the 10 shared ops skills used by both hacker and
  VPN: `cloud-audit`, `container-security`, `enterprise-vpn-attack`,
  `evasion-expert`, `network-assassin`, `offensive-linux-privesc`,
  `payload-mutator`, `recon`, `scope`, `security-reporting`.
- `.opencode/skills-vpn` - VPN + mobile APK skills. Overlapping upstream VPN
  skills were merged and kept as references: `vpn-setup/references/` holds
  `wireguard.md`, `homelab-wireguard.md`, `vpn-legacy.md`;
  `3x-ui-setup/references/` holds `x-ui-deploy.md` plus the `x-ui-deploy/`
  directory. Mobile APK skills (added 2026-12-22 from GitHub OSINT, MIT /
  Apache-2.0 sources listed in each `references/SOURCES.md`): `mobile-ui-ux`,
  `mobile-frontend`, `mobile-backend`.
- Root `skills/*.md` duplicates were archived to
  `.opencode/skills-archive/legacy-2026-12-22/`.

The default persona expects a web-dev shelf at
`~/.config/opencode/default-persona-skills`. That Windows shelf is not part of
this checkout, so the launcher populates the root from the shared dev shelf in
`tools/oh-my-open-pentest/packages/shared-skills/skills`: `ast-grep`,
`debugging`, `frontend`, `git-master`, `lsp-setup`, `programming`, `refactor`,
`remove-ai-slops`, `review-work`, `ultraresearch`, `ulw-plan`, `visual-qa`,
`ui-ux-pro-max`, plus `termux`, `hyperplan`, `github-triage`,
`pre-publish-review`, `web-security-hardening`, and the 15 vendored Godot skills
(33 entries). The old alias IDs (`code-review-playbook`, `debugging-playbook`,
`refactoring-legacy-code`, `impeccable`, `ui-styling`, `design`,
`design-system`, `react-nextjs-patterns`, `typescript-senior`,
`backend-api-design`) were removed; the default overlay and its agents now use
the real skill names.

Validate the layout from any directory:

```bash
python3 "$CYBERSTRIKE_REPO_ROOT/tests/skills_layout_check.py"
```

Dashboard key changes: rotating the active key (Key button / PATCH
`/api/keys/:id`) rewrites `~/.local/share/opencode/auth.json` and activates the
same key on the running OpenCode v2 service (`POST /api/credential` +
`/activate`). The username is only written to `opencode.jsonc` when it actually
changes, so a key change no longer forces a config/plugin reload.

Verify a persona's skill list by switching to it and reloading:

```bash
opencode -Persona vpn -DryRun   # rewrites the live config only
/data/data/com.termux/files/usr/bin/opencode-1 reload
```

Use the real binary for `reload`: calling `opencode reload` through the launcher
re-applies the default (hacker) persona first.

## Dashboard (localhost:8099)

The API key dashboard under `dashboard/` runs on Termux with Bun.

```bash
pkg install bun
cd dashboard
bun install          # zod
./start.sh --background
```

Open `http://localhost:8099` in Chrome on the device. `start.sh` mirrors
`start.ps1`:

```bash
./start.sh                 # foreground
./start.sh --background    # detached, logs to dashboard-termux.log
./start.sh --status        # pid + HTTP check
./start.sh --stop
./start.sh --port 899      # different port
```

`oc` is the terminal entry point (`/data/data/com.termux/files/usr/bin/oc`
symlinks to `dashboard/src/wrapper.ts`):

```bash
oc                 # start the dashboard, open it in Chrome, run opencode
oc accounts        # terminal multi-account table
oc --help
```

`oc accounts` renders the same pool the dashboard serves and talks to the
dashboard API, so the terminal and the browser stay in sync:

- up/down or `j`/`k` move, `enter` sets the active account (the dashboard also
  syncs the CLI auth file), `space` toggles enabled, `r` refreshes, `q` quits.
  The active row carries a green `●`.
- A non-interactive shell gets the table printed once instead of the keyed
  view, which is useful for scripts.
- If the dashboard is not running, `oc accounts` starts it first.

State lives in `~/.config/opencode/` (`opencode-accounts.json`,
`active-account.json`, `usage-tracker.json`), the same files the launcher
rewrites. Accounts, keys, and recovery endpoints work.

Windows-only endpoints fail on Android: the proxy toggle shells out to
`netsh`, the router restart to `taskkill`, and the autoloop supervisor to
`node` with a `C:\...\autoloop` default directory. They are the proxy/router
controls, not the key management UI.

## TUI scrolling

Terminal-client settings live in `~/.config/opencode/cli.json`, not
`opencode.jsonc`. The current low-end profile:

```json
{
  "$schema": "https://opencode.ai/v2/cli.json",
  "animations": false,
  "mouse": true,
  "cursor": { "blinking": false },
  "scroll": { "speed": 1, "acceleration": false },
  "session": {
    "scrollbar": true,
    "image_preview": false,
    "thinking": "hide",
    "grouping": "none",
    "markdown": "source",
    "tps": false,
    "sidebar": "hide"
  },
  "prompt": { "image_preview": true, "hints": false }
}
```

- `mouse: true` sends touch swipes to the TUI as wheel events instead of
  scrolling the terminal scrollback, so the transcript scrolls as one unit.
- `scroll.speed: 1` with `acceleration: false` maps one terminal row of finger
  travel to one TUI row. Termux emits one wheel event per terminal row, so
  speed 3 plus acceleration overshoots and feels jumpy.
- `session.thinking: "hide"` and `session.tps: false` stop the transcript and
  footer from redrawing on every streamed token.
- `session.markdown: "source"`, `session.grouping: "none"`,
  `session.sidebar: "hide"`, and `animations: false` cut per-frame layout work.
- `session.image_preview: false` keeps transcript images out of the render
  path; `prompt.image_preview: true` still previews an attachment above the
  composer.
- `session.scrollbar: true` shows the transcript position.
- `cursor.blinking: false` removes the periodic cursor redraw.

Restart the TUI after editing `cli.json`: Android has no config watcher
(`watcher backend not supported ... platform=android`), so the file is read at
startup.

Termux exposes no scroll-sensitivity property and its fling loop emits wheel
events without throttling. To cut the event rate further, pinch-zoom to a
larger font (fewer terminal rows per swipe) and avoid fast flings. Keyboard
fallbacks: `PageUp`/`PageDown`, and `Ctrl+Alt+Y` / `Ctrl+Alt+E` scroll one
line. If only the plain Termux scrollback, outside the TUI, janks, it is
app/OS rendering: increase font size, disable battery optimization for Termux,
and update the app.

### Native smooth scrolling (web UI)

The TUI scrolls one terminal row per touch event; no config makes it match
Android inertial scrolling. The web client runs in Chrome, so scrolling uses
Chrome's native fling and GPU rendering.

```bash
opencode web        # launcher: apply persona, pair, open Chrome
```

The launcher prints a `http://127.0.0.1:49374/auth/connect/...` link and opens
it in Chrome (falling back to `termux-open-url`). The link is one-time and
expires in five minutes; rerun the command for a fresh one. Sessions, agents,
and models are shared with the TUI, so the current session continues in the
browser. Run it from a second Termux session to keep the TUI open. The
`.bashrc` function `opencode-1 web` does the same pair-and-open without the
persona reload.

### Active account badge

`plugin/tui/account-badge/tui.tsx` is deployed to
`~/.config/opencode/plugins/account-badge/` on every launch. It appends a green
`●` and the active account's Gmail to `home.footer.status` and
`prompt.footer.status`, reading `opencode-accounts.json` every 2 seconds. A
switch in the dashboard or in `oc accounts` therefore shows up in the TUI
without a restart; an empty pool renders nothing.

```bash
opencode plugin list   # account-badge shows as a local plugin
```

## Sending images (screenshots, photos)

The TUI cannot paste a bitmap from the Android clipboard: Termux clipboard
paste carries text only, and OpenCode attaches images as files. The composer
bar attaches files instead.

### Composer buttons (fastest)

The bar above the prompt has one attach button while nothing is staged:

- `[Gal]` - Android gallery/files picker (Termux:API).

The picker selects one file per choice; after each pick it reopens
automatically for the next one. Press Back when done. Files stack as a
single chip (`IMG:name (+N)`, up to five). Tap `[Send]` (or press Enter),
type a caption, and it goes with the attachment; `[x]` drops the staged
files. Slash commands `/gallery`, `/paste`, `/attach` and `/camera` still
work for keyboard-only use.

`[Cam]` and `[Gal]` need the `termux-api` package and the Termux:API app:

```bash
pkg install termux-api
termux-open /storage/emulated/0/Download/termux-api.apk   # then tap Install
```

The APK must be signed with the same certificate as the installed Termux
build (shared UID), which the copy in `Download/` is.

### `pic` helper (second Termux session)

`pic` is installed at `$PREFIX/bin/pic` (symlink to `tools/pic.sh`):

```bash
pic                 # newest screenshot/photo -> <tui cwd>/pics/, prints the mention
pic -p              # Android file picker (pkg install termux-api + Termux:API app)
pic -l              # list staged pictures
pic -c              # show TUI workdir and staging directory
pic /path/photo.jpg # stage a specific file
```

1. Take a screenshot (Android saves it under
   `/storage/emulated/0/Pictures/Screenshots`) or save a photo.
2. In a second Termux session run `pic`. It copies the newest image into
   `<tui cwd>/pics/` and prints `@pics/<file>`.
3. In the TUI composer type `@`, then `shot-` (or `pics/shot`), and select the
   file from the search results. `Ctrl+X` then `i` opens the attachment list;
   previews are enabled in `cli.json`.
4. Send with a model that accepts image input, for example
   `nemotron-3.5-super-vl-free`. A text-only model rejects or ignores the
   attachment.

`OPENCODE_PIC_DIR` overrides the staging directory. The script reads the
running TUI's working directory from `/proc`, so `pics/` lands in the session
location the `@` search indexes; with no TUI running it uses `$PWD`.

## Screenshot inspection (agent workflow)

Read the whole frame before judging a screenshot. A fixed color filter misses
elements: the tab work spinner is amber `#bf8a68` (green 138), so a "yellow"
filter with `g > 150` reported zero pixels for it.

1. Read the full PNG first (`read shot.png`), never a crop.
2. Scan the whole frame - every saturated cluster is reported with bbox,
   center and real color, no hue filter and no truncation by default:

   ```bash
   python3 tools/screen-scan.py scan /path/shot.png
   ```

3. Crop only a bbox the scan reported:

   ```bash
   python3 tools/screen-scan.py crop /path/shot.png /path/crop.png 340 80 400 125 --scale 6
   ```

## Termux limitations

- `-MCP`/`-MCPOnly` rewrite the config correctly, but the MCP servers need
  `node` (and `uvx` for the VPN `fetch` server). Install those first:
  `pkg install nodejs-lts`, `pip install uv`.
- The fleet/heartbeat/Jev tooling under `tools/` now runs on Termux under PowerShell 7.
  `powershell` is symlinked to `pwsh`. Use `[SOLO]` in a prompt (or
  `CYBERSTRIKE_DISPATCH_GATE=off`) when you deliberately do not want the dispatch gate to
  wait on fleet quorum.
- The Windows key dashboard, router restart, and DB maintenance hooks are not
  ported.
- OpenCode 2.3.2 does not run V1 plugins. The persona hooks ship as V2 adapters
  under `plugin/v2/` (`default-orchestrator`, `hacker-orchestrator`,
  `vpn-orchestrator`, `role-stamp`, `fleet-telemetry`). `opencode.sh` deploys them to
  `~/.config/opencode/plugins/<id>/` together with the unchanged V1 engine as
  `core.js`, and writes `~/.config/opencode/cyberstrike-runtime.json` so a
  long-lived OpenCode service picks up the current persona and repo root. The
  legacy `plugin` array is stripped from the Termux live config; the persona
  overlays keep it for the Windows/V1 launcher.
  - OpenCode 2.3.2 drops the `signal` option in `ctx.event.subscribe`; the V2
    adapters stop consumption locally (abort race + `iterator.return()`).
  - Verified: under the hacker persona, `nmap -sT 127.0.0.1` is blocked before
    execution with `[HACKER-DISPATCH-GATE] Blocked bash: Jev not attempted;
    quorum 0/4 distinct models`. The gate log records the classification
    (`target=127.0.0.1`), each block, and the `idle-continue`; role-stamp
    stamps `x-cyberstrike-role: boss`; fleet telemetry appends
    `telemetry.event` records.
  - Gate: `.opencode/logs/hacker-dispatch-gate.jsonl`; role stamp (debug):
    `CYBERSTRIKE_ROLE_DEBUG=1` -> `.opencode/logs/role-stamp.log`; telemetry:
    `piso-evidence/fleet/telemetry.jsonl`.
  - Verify after a suspect launch:
    `grep -c '"event":"block"' .opencode/logs/hacker-dispatch-gate.jsonl` and
    `tail -3 piso-evidence/fleet/telemetry.jsonl`.
  - Target actions are detected by command position, not by raw text:
    `echo "nmap ..."`, `grep nmap notes.md`, and prompt text passed to
    `opencode run` pass, while `bash -c`, `cmd /c`, `powershell -Command`,
    `sudo`/`env`/`timeout`/`xargs` prefixes, `$(...)`, backticks, a pipe into a
    shell, `find -exec`, and `node -e`/`python -c` payloads still block. The
    shipped V1 engine and the VPN engine share the parser; tests:
    `node tools/test-hacker-gate.mjs`, `node tools/test-vpn-gate.mjs`.
- Android clipboard images cannot be pasted into the TUI. Stage them with
  `pic` and attach with `@` (see "Sending images").

## Attack toolchain (Termux)

`tools/termux-doctor.sh` installs and verifies the native toolchain:

```bash
tools/termux-doctor.sh            # status only
tools/termux-doctor.sh --fix      # core: python, pip, openssl-tool, jq, wget, dig, whois, node
tools/termux-doctor.sh --attack   # + sqlmap, impacket, jwt_tool, ffuf, gobuster, hydra
tools/termux-doctor.sh --nmap     # nmap shim + userspace UDP probe only
tools/termux-doctor.sh --nuclei   # pinned nuclei template set only
tools/termux-doctor.sh --jwt      # jwt_tool Python 3.14 patch + repair wrapper
```

Verified on this device (Android 13, aarch64):

- python 3.14 + pip, openssl 3.6.5, jq 1.8.2, node 24, dig, whois, nmap, nc, git, curl
- sqlmap 1.10.12, impacket 0.13.1 (`GetNPUsers.py`, `GetUserSPNs.py`, `secretsdump.py`)
- jwt_tool (`$HOME/tools/jwt_tool`, wrapper `jwt_tool`), ffuf 2.3.0, gobuster 3.8.2, hydra 9.7
- nuclei 2.8.9 + templates 9.3.4 (5017 YAML), hashcat 8.1.0, powershell 7.6.11, Mali-G57 OpenCL
- subfinder 2.17.0 + httpx (Go 1.27.5, installed to `$PREFIX/bin`); Kali Rolling 2026.4
  rootfs via `proot-distro login kali-rolling` (nikto 2.6.1, whatweb 0.6.4,
  john 1.9.0-jumbo-1, metasploit-framework 6.5.12; msf DB not initialized in proot)
- ffuf wordlist: `cyberstrike/.cyberstrike/wordlists/common-paths.txt` (202 entries)
- CyberStrike scripts: `tools/jwt_pwn.sh`, `tools/ad_path.sh`, `cyberstrike/tools/enum.sh`

`cs-enum` is the Termux port of `enum.cmd` (fingerprint + common-path probe):

```bash
cs-enum https://target.example
cs-enum https://target.example wordlist.txt
```

Attack-script notes:

- `/tmp` does not exist on Android; `TMPDIR` (`$PREFIX/tmp`) is used instead. `jwt_pwn.sh`
  and `ad_path.sh` honor `TMPDIR` and fall back to it.
- `jwt_pwn.sh` resolves `jwt_tool` from the repo, `$HOME/tools/jwt_tool`, or `PATH`; the old
  `/c/...` Windows path is gone.
- jwt_tool 2.3.0 breaks on Python 3.14: `configparser` now rejects the colon-bearing comment
  keys in `createConfig`, so the write aborts before `[argvals]` and every run dies with
  `KeyError: 'argvals'`. `tools/termux-doctor.sh --jwt` patches both `ConfigParser` sites to
  use `=` as the only delimiter and rewrites the `jwt_tool` wrapper to back up an incomplete
  config and rebuild it before execution. Verified: HS256 signing, alg:none variants, and
  token decode all produce output; deleting or corrupting `~/.jwt_tool/jwtconf.ini` self-heals
  on the next run.
- nmap is unprivileged: `$PREFIX/bin/nmap` is a shim in front of the real binary
  (`nmap.real`). It rewrites every raw mode to its userspace equivalent with a warning:
  `-sS/-sA/-sW/-sM/-sN/-sF/-sX` -> `-sT`; `-sU` -> `termux-udp-scan.py`, a connected
  `SOCK_DGRAM` probe with nmap's `open/closed/open|filtered` model (installed next to the
  shim, protocol payloads for DNS/NTP/SSDP/mDNS); `-A` -> `-sV -sC`; `-O`/`--traceroute`
  are dropped, with `-O` adding `-sV` as the unprivileged hint; `-sI/-sO/-sY/-sZ` exit 2.
  Verified: `nmap -sSU -p 22,9999 127.0.0.1` against a local UDP echo server returned
  `9999/udp open` plus `22/tcp closed`; `nmap -A 127.0.0.1` ran `-sV -sC`.
  Install/repair with `tools/termux-doctor.sh --nmap`.
- Nuclei is pinned to 2.8.9, the last release built with Go 1.19. Newer builds SIGSYS at
  startup because Android seccomp blocks `faccessat2`, which Go's `os/exec.LookPath` uses.
  The 2.8.9 updater cannot parse current release metadata ("Version string empty"), so
  `--nuclei` installs templates v9.3.4 (the last release before the 2023-02-10 engine build,
  5017 YAML) under `$HOME/nuclei-templates`. Verified: `nuclei -u http://127.0.0.1 -severity
  critical` loaded 569 templates and exited 0; a custom template matched a local server.
  `-severity critical,high` loads 1736 templates, which takes minutes on ARM; add `-ni` when
  interactsh is unreachable. No templates are not an error anymore.
- ffuf's documented wordlist now ships in the repo:
  `cyberstrike/.cyberstrike/wordlists/common-paths.txt` (202 paths, WordPress/Laravel/Spring
  actuator/API/backup/admin). Verified: `ffuf -w cyberstrike/.cyberstrike/wordlists/
  common-paths.txt -u http://127.0.0.1:PORT/FUZZ -mc 200,301,403` returned the planted
  `admin/`, `admin`, and `index.html`.
- hashcat is not packaged. `termux-doctor.sh --attack` builds it from source against the
  vendor OpenCL driver: `opencl-vendor-driver` exposes the Mali-G57, the build needs
  `include/sse2neon.h` linked from `deps/sse2neon`, and `make install PREFIX=$PREFIX`
  installs the kernels under `share/hashcat`. Verified: MD5 crack at ~1.1 kH/s on the GPU.
  `ad_path.sh` cracks mode 18200/13100 when hashcat is present and otherwise leaves the
  roasted hashes on disk.
- Fleet helpers run under PowerShell 7: `powershell` is symlinked to `pwsh`, and
  `fleet-boss-report.ps1`, both watchdog scripts, `fleet-audit.ps1`, `fleet-fallback.ps1`,
  `fleet-preflight.ps1`, and the telemetry launcher resolve the host through `Get-PSHostPath`
  instead of hardcoding `powershell.exe`. Watchdog start/stop, `WATCHDOG: alive`,
  `WATCHDOG_RESTARTED`, `fleet-job.ps1`, `fleet-heartbeat.ps1`, and a passing
  `fleet-audit.ps1` run (ledger written to `.opencode/state/report-audit-ledger.jsonl`)
  were verified. Fleet path defaults use `/` separators so `piso-evidence/fleet` resolves
  on both Linux and Windows.
- Jev resolves the key from `$HOME/.config/opencode/opencode-accounts.json`, accepting
  `$OPENCODE_API_KEY` first; a live call returned `is_real noul=0.31`.
- Web search uses a keyless DuckDuckGo provider because the hosted ones need API keys or
  credits (Exa/Tavily/TinyFish 401, OpenCode Console 402). The server plugin
  `plugin/websearch-free` is copied to `~/.config/opencode/plugins/websearch-free` on every
  launch and selected with `"websearch": {"provider": "duckduckgo"}` in the persona config.
  Set `WEBSEARCH_FREE_DEBUG=1` to write provider/query lines to `plugin.log` next to it.
  Verified: a real query returned `https://termuxtools.com/networking-termux-ping-nmap-netcat/`.
- The apt mirror is pinned to `packages-cf.termux.dev` because the previous mirror
  (`termux.danyael.xyz`) delivered ~35 KB/s versus ~2 MB/s on the Cloudflare edge. The old
  file is kept as `sources.list.bak.<epoch>`.
- OpenCode 2 refuses V1 plugin exports ("Plugin must export a default definition with an id
  and an effect or setup function"). Every server plugin is deployed as a V2 adapter under
  `~/.config/opencode/plugins/<id>/` (`index.ts` + a copied `core.js`); the launcher keeps
  the legacy `~/.config/opencode/plugin/` directory empty. `default-orchestrator` follows
  this layout; confirm with
  `grep 'loading plugin.*default-orchestrator' ~/.local/share/opencode/log/opencode.log`.

## Verify

```bash
opencode --version
opencode debug agents | grep -E '"id": "(hacker|web-lead|vpn-lead)"'
opencode -Persona default run "Reply with exactly: OK"
opencode run --agent hacker "Use the websearch tool once with the query termux nmap raw socket. Reply with only the first result URL."
```
