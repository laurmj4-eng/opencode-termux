# TERMUX / ANDROID - native execution environment

This session runs inside Termux on Android. The kernel is Linux (aarch64), the
userland is Termux, and every command executes as the Termux app uid
(`untrusted_app`, no root, no `su`). There is no WSL and no `cmd.exe` here -
never emit `wsl ...` or `cmd /c ...`. A Kali rootfs IS available via
`proot-distro` (see PROOT-DISTRO below) for tools with no Termux build.

## PATHS

- Userland prefix: `$PREFIX` = `/data/data/com.termux/files/usr`
- Binaries: `$PREFIX/bin` (bash, python3, node, git, nmap shim, pwsh, ffuf, ...)
- npm globals: `$PREFIX/lib/node_modules`; bun: `$PREFIX/bin/bun`
- User tools: `$HOME/tools` (jwt_tool, hashcat build, ...)
- Go: toolchain 1.27.5; `GOBIN=$PREFIX/bin go install ...@latest` lands binaries
  in `$PREFIX/bin` (subfinder, httpx installed this way)
- Nuclei templates: `$HOME/nuclei-templates` (pinned v9.3.4, nuclei 2.8.9)
- ffuf wordlist: `"$CYBERSTRIKE_REPO_ROOT/cyberstrike/.cyberstrike/wordlists/common-paths.txt"`
- Repo: `$CYBERSTRIKE_REPO_ROOT` (exported by the launcher; the path above is
  `/data/data/com.termux/files/home/opencode-CLI-attacker-main`)

## REPO ROOT

The launcher exports `CYBERSTRIKE_REPO_ROOT`. When the session is opened in
another project or folder, prefix every repo-relative path with it:

```bash
pwsh -NoProfile -ExecutionPolicy Bypass -File "$CYBERSTRIKE_REPO_ROOT/tools/fleet-audit.ps1" ...
"$CYBERSTRIKE_REPO_ROOT/tools/fleet-heartbeat.ps1" ...
```

Relative `tools/...`, `piso-evidence/...`, and `chmsu-evidence/...` paths only
work when cwd is the repo. Target files keep using the session cwd.

## FIRST PASS

`cs-enum TARGET` - Termux port of `enum.cmd` (DNS, headers, tech signals,
common-path status codes). `enum.cmd` itself needs `cmd.exe` and cannot run here.

## TOOLS THAT WORK

nmap (shim), ffuf, gobuster, sqlmap, hydra, nc, hashcat, dig, whois, curl,
python3, node, pwsh, nuclei, jwt_tool, subfinder (v2.17.0), httpx, rustscan,
impacket 0.13.1 (GetNPUsers.py, GetUserSPNs.py, secretsdump.py, psexec.py,
wmiexec.py, smbexec.py, ticketer.py, ntlmrelayx.py on PATH).

NOT on the Termux PATH: nikto, whatweb, john, metasploit, masscan, docker,
wireshark/tshark, splunk. nikto, whatweb, john and metasploit live in the Kali
rootfs.

PowerShell helpers run on top of Linux via `pwsh`:
`pwsh -NoProfile -ExecutionPolicy Bypass -File tools\fleet-audit.ps1 ...`

## PROOT-DISTRO (KALI)

Container `kali-rolling` installed (Kali GNU/Linux Rolling 2026.4, aarch64).
- Login: `proot-distro login kali-rolling`; one-shot:
  `proot-distro login kali-rolling -- bash -lc "COMMAND"`
- Inside: nikto 2.6.1, whatweb 0.6.4, john 1.9.0-jumbo-1, metasploit-framework
  6.5.12 (`msfconsole -v` and `msfvenom` verified). None are on the Termux PATH.
- proot does NOT grant capabilities: raw-socket nmap scans still fail inside it.
- msf database is NOT initialized: proot cannot persist `chown`, so `initdb`
  fails with "data directory ... has wrong ownership". `msfconsole` runs
  DB-less; use native Termux `postgresql` over 127.0.0.1 if a DB is required.
- systemd/postgresql maintainer scripts were patched for proot (machine-id and
  sysusers calls made no-ops); a systemd package upgrade re-extracts them.
- Install other images with `proot-distro install <image>`; v5 pulls Docker
  images, so use `kalilinux/kali-rolling`, not `kali`.

## LIMITS (kernel-enforced)

- Raw sockets denied: `-sS`, `-sU`, `-O`, `-sI` and SCTP scans fail.
  The nmap shim maps: `-sS` -> `-sT`, `-A` -> `-sV -sC`, UDP -> userspace
  `tools/termux-udp-scan.py`, and drops `-O`/traceroute.
- `uvx` is absent; MCP servers pinned to `uvx` cannot start.
- `nuclei -severity critical,high` loads ~1700 templates and is slow on ARM;
  critical-only completes. Prefer targeted templates.
- Android storage is scoped; stay inside `$HOME` unless the operator grants more.
- Commands over 120s get killed: cap scans, batch work, pivot.

## DOCTOR

`tools/termux-doctor.sh` - status (default), `--fix` core, `--attack` core +
attack tools, `--nmap` shim + UDP probe, `--nuclei` pinned templates,
`--jwt` Py3.14 patch. Run it first when a tool is missing or behaving oddly.

## RULES

- Prefer Termux-native tools; enter the Kali rootfs only for tools that have no
  Termux build (nikto, whatweb, john, metasploit).
- Use `$PREFIX`/`$HOME` paths, not `/usr/share`, `/opt` or `C:\...`.
- Long-lived servers: bind 127.0.0.1 and background them.
- Report which side ran a command only when a Windows/WSL host is actually in play;
  here everything is Termux.
