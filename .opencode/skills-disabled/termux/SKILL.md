---
name: termux
description: Termux/Android execution environment for this repo. Use when a tool is missing, a command behaves differently than Windows/Linux docs claim, raw-socket nmap scans are denied, installs or upgrades are needed, or an environment health check is requested. Triggers on "termux", "android", "command not found", "pkg install", "nmap -sS", "doctor".
category: infra
tags: termux,android,environment,tooling,nmap
---

# Termux environment

Android kernel (aarch64) + Termux userland. `$PREFIX` = `/data/data/com.termux/files/usr`.
Commands run as the Termux app uid (`untrusted_app`), no root, no `su`.
No WSL, no proot distro, no `cmd.exe`. Never emit `wsl ...` or `cmd /c ...`.

## What runs where

| Need | Use |
|---|---|
| First pass | `cs-enum TARGET` (bash port of `enum.cmd`) |
| Port scan | `nmap` shim (`tools/nmap.sh`); `-sS`/`-A` auto-mapped |
| UDP probe | `tools/termux-udp-scan.py -p PORTS HOST` |
| Fuzz | `ffuf -w cyberstrike/.cyberstrike/wordlists/common-paths.txt -u URL/FUZZ -mc 200,301,403` |
| Nuclei | nuclei 2.8.9 + `$HOME/nuclei-templates` (v9.3.4) |
| JWT | `$HOME/tools/jwt_tool/jwt_tool.py` (Py3.14 patched; exits 1 after success) |
| PowerShell helpers | `pwsh -NoProfile -ExecutionPolicy Bypass -File tools\X.ps1` |

## Install roots

- `pkg install ...` -> `$PREFIX/bin`
- `pip install --break-system-packages ...` -> `$PREFIX/lib/python3.14/site-packages`
- `npm i -g ...` -> `$PREFIX/lib/node_modules`
- Manual tools -> `$HOME/tools`

## Hard limits

- Raw sockets denied (uid + SELinux): `nmap -sS`, `-sU`, `-O`, `-sI`, SCTP fail.
  Shim: `-sS`->`-sT`, `-A`->`-sV -sC`, UDP->userspace probe, drops `-O`.
- No `uvx`; MCP servers requiring it cannot start.
- `nuclei -severity critical,high` is slow (~1700 templates); critical-only completes.
- Commands over 120s are killed - cap scans and pivot.
- Android scoped storage: stay under `$HOME` unless the operator grants wider paths.

## Doctor

`tools/termux-doctor.sh` = status. Modes: `--fix`, `--attack`, `--nmap`,
`--nuclei`, `--jwt`. Output is `OK/WARN/MISS` per tool; run it before debugging
a missing command.

## Pitfalls

- Don't look for `/usr/share/wordlists`; it does not exist here.
- Don't invoke `wsl -d Ubuntu`; there is no WSL on this device.
- Long-lived servers: bind `127.0.0.1`, background them, record the PID.
- `opencode.sh` is the Termux launcher; it rewrites the live config every run and
  swaps the WSL instruction file for `termux-toolchain.md`.
