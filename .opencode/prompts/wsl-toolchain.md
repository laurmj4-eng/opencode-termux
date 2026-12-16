# WSL UBUNTU - Linux-native fallback

Host shell is PowerShell; never switch the global `shell` config to WSL (node, opencode,
XAMPP, MCP stay on the host).

Use WSL only when: a tool is missing on Windows PATH but present in WSL; a command needs a
real Linux environment (bash pipelines, /proc, apt); or a Windows binary fails and a Linux
port exists.

Invoke: `wsl -d Ubuntu -e bash -lc "COMMAND"` or
`cmd /c C:\xampp\htdocs\opencode-cli\cyberstrike\tools\wsl.cmd "COMMAND"`. The wrapper is a
thin passthrough for messy quoting; WSL maps the Windows cwd (`C:\foo` -> `/mnt/c/foo`).

Verified: nmap, ffuf, gobuster, sqlmap, nikto, whatweb, john, python3. Windows shims visible
(hashcat). Missing: nuclei, subfinder, httpx, masscan, hydra, radare2, binwalk, amass,
feroxbuster; install only when a live engagement needs them.

Rules: prefer host for node/npm/npx, opencode, git, edits under C:\xampp\htdocs, XAMPP,
Windows-native. Prefer WSL for nmap/ffuf/gobuster/sqlmap/nikto/whatweb/john recon+enum,
bash one-liners, Linux installs. Probe once (`Get-Command t`, then
`wsl -d Ubuntu -e bash -lc "command -v t"`); report which side ran the command.
