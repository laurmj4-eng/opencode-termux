#!/usr/bin/env bash
# ============================================================================
# termux-doctor.sh — CyberStrike Termux toolchain doctor
# ============================================================================
# Usage:
#   tools/termux-doctor.sh            status only
#   tools/termux-doctor.sh --fix      install core (pkg + pip)
#   tools/termux-doctor.sh --attack   core + attack tools (sqlmap, rustscan,
#                                     impacket, jwt_tool, ffuf, gobuster, hydra,
#                                     hashcat, powershell, nuclei)
#   tools/termux-doctor.sh --nmap     (re)install the unprivileged nmap shim +
#                                     userspace UDP probe only
#   tools/termux-doctor.sh --nuclei   (re)install the pinned nuclei template set
#   tools/termux-doctor.sh --jwt      patch jwt_tool for Python 3.14 and rewrite
#                                     its config-repairing wrapper
#
# Termux notes:
#   - /tmp does not exist on Android; TMPDIR ($PREFIX/tmp) is used instead.
#   - nmap runs unprivileged here: no SYN/raw scans. `--nmap` installs a shim that
#     downgrades raw modes to -sT and bridges -sU to a userspace UDP probe.
#   - hashcat is built from source against the vendor OpenCL driver; hydra comes
#     from TUR. Neither is packaged in termux-main.
# ============================================================================
set -u

MODE="${1:-status}"
TMP="${TMPDIR:-${PREFIX:-/data/data/com.termux/files/usr}/tmp}"
mkdir -p "$TMP" 2>/dev/null
BIN="${PREFIX:-/data/data/com.termux/files/usr}/bin"

self_dir=$(cd "$(dirname "$0")" 2>/dev/null && pwd)

have() { command -v "$1" >/dev/null 2>&1; }
ok()   { printf 'OK   %-22s %s\n' "$1" "${2:-}"; }
miss() { printf 'MISS %-22s\n' "$1"; }

install_nmap_shim() {
  local src="$self_dir/nmap.sh" udp="$self_dir/termux-udp-scan.py"
  if [ ! -f "$src" ] || [ ! -f "$udp" ]; then
    echo "warn: nmap shim sources missing in $self_dir" >&2
    return 1
  fi
  # Keep the packaged binary (including a pkg-upgraded one) behind the shim.
  if [ -e "$BIN/nmap" ] && ! grep -q 'termux-nmap' "$BIN/nmap" 2>/dev/null; then
    mv -f "$BIN/nmap" "$BIN/nmap.real" || return 1
  fi
  cp "$src" "$BIN/nmap" || return 1
  cp "$udp" "$BIN/termux-udp-scan.py" || return 1
  chmod 755 "$BIN/nmap" "$BIN/termux-udp-scan.py" || return 1
  ok "nmap shim" "raw -> -sT, -sU -> userspace probe"
}

install_nuclei_templates() {
  local dir="$HOME/nuclei-templates" n url f
  n=$(find "$dir" -name '*.yaml' 2>/dev/null | wc -l | tr -d ' ')
  if [ "${n:-0}" -ge 1000 ]; then
    ok "nuclei templates" "$n yaml (v9.3.4-compatible)"
    return 0
  fi
  # Engine 2.8.9 is the last Android-safe build; its updater cannot parse
  # current release metadata ("Version string empty"). Pin the last templates
  # release from before the engine release (2023-02-10).
  url="https://github.com/projectdiscovery/nuclei-templates/archive/refs/tags/v9.3.4.tar.gz"
  f="$TMP/nuclei-templates-v9.3.4.tar.gz"
  echo "[*] nuclei templates <- v9.3.4 (pinned for engine 2.8.9)"
  curl -fL --max-time 300 -o "$f" "$url" || { echo "MISS nuclei templates (download failed)" >&2; return 1; }
  rm -rf "$dir"; mkdir -p "$dir" || return 1
  tar -xzf "$f" -C "$dir" --strip-components=1 || { echo "MISS nuclei templates (extract failed)" >&2; return 1; }
  rm -f "$f"
  n=$(find "$dir" -name '*.yaml' 2>/dev/null | wc -l | tr -d ' ')
  if [ "${n:-0}" -ge 1000 ]; then
    ok "nuclei templates" "$n yaml (v9.3.4-compatible)"
  else
    echo "MISS nuclei templates (only ${n:-0} yaml)" >&2
    return 1
  fi
}

pip_install() {
  python3 -m pip install "$@" 2>"$TMP/pip.err" \
    || python3 -m pip install --break-system-packages "$@" 2>>"$TMP/pip.err" \
    || { sed -n '1,5p' "$TMP/pip.err"; return 1; }
}

status() {
  echo "== core =="
  for t in python3 pip openssl curl git jq wget nmap nc ssh tar unzip; do
    if have "$t"; then ok "$t" "$(command -v "$t")"; else miss "$t"; fi
  done
  if [ -x "$BIN/nmap" ] && [ -e "$BIN/nmap.real" ]; then
    ok "nmap shim" "raw scans downgraded; -sU uses userspace probe"
  elif have nmap; then
    printf 'WARN %-22s %s\n' "nmap shim" "not installed (run --nmap)"
  fi
  if [ -f "$BIN/termux-udp-scan.py" ]; then
    ok "udp probe" "$BIN/termux-udp-scan.py"
  else
    miss "udp probe"
  fi
  echo "== attack =="
  for t in sqlmap rustscan ffuf gobuster nuclei jwt_tool hashcat hydra; do
    if have "$t"; then ok "$t" "$(command -v "$t")"; else miss "$t"; fi
  done
  if [ -f "$HOME/tools/jwt_tool/jwt_tool.py" ]; then
    if grep -q 'delimiters=("=",)' "$HOME/tools/jwt_tool/jwt_tool.py"; then
      ok "jwt_tool py3.14" "patched"
    else
      printf 'WARN %-22s %s\n' "jwt_tool py3.14" "unpatched (run --jwt)"
    fi
    if [ -f "$HOME/.jwt_tool/jwtconf.ini" ] && grep -q '^\[argvals\]' "$HOME/.jwt_tool/jwtconf.ini"; then
      ok "jwt_tool config" "ok"
    else
      printf 'WARN %-22s %s\n' "jwt_tool config" "stale (run --jwt)"
    fi
  fi
  if have nuclei; then
    if nuclei -version >/dev/null 2>&1; then
      ok "nuclei health" "runs"
    else
      printf 'WARN %-22s %s\n' "nuclei health" "crashes (Android seccomp: faccessat2)"
    fi
    n=$(find "$HOME/nuclei-templates" -name '*.yaml' 2>/dev/null | wc -l | tr -d ' ')
    if [ "${n:-0}" -ge 1000 ]; then
      ok "nuclei templates" "$n yaml"
    else
      miss "nuclei templates"
    fi
  fi
  wl="$self_dir/../cyberstrike/.cyberstrike/wordlists/common-paths.txt"
  if [ -f "$wl" ]; then ok "ffuf wordlist" "$wl"; else miss "ffuf wordlist"; fi
  echo "== fleet =="
  if have powershell; then ok powershell "$(command -v powershell)"; else miss powershell; fi
  if have pwsh; then ok pwsh "$(command -v pwsh)"; else miss pwsh; fi
  echo "== python modules =="
  if have python3; then
    python3 - <<'PY' 2>/dev/null || echo "MISS python modules (python3 broken)"
import importlib
for m in ("jwt", "requests", "impacket"):
    try:
        importlib.import_module(m)
        print(f"OK   module {m}")
    except Exception:
        print(f"MISS module {m}")
PY
  else
    miss python3
  fi
}

fix_base() {
  have pkg || { echo "pkg not found - this is not a Termux environment" >&2; return 1; }
  pkg update -y || return 1
  pkg install -y python python-pip openssl jq wget dnsutils whois nodejs-lts netcat-openbsd nmap || return 1
  pip_install --upgrade pip || true
  pip_install pyjwt requests || return 1
  install_nmap_shim || echo "warn: nmap shim install failed" >&2
}

gh_asset_url() { # <owner/repo> <asset regex>
  curl -fsSL --max-time 30 "https://api.github.com/repos/$1/releases/latest" \
    | jq -r --arg re "$2" '.assets[]?.browser_download_url | select(test($re))' 2>/dev/null \
    | head -1
}

gh_install() { # <owner/repo> <asset regex> <binary>
  local repo="$1" re="$2" name="$3" url f
  if have "$name"; then ok "$name" "$(command -v "$name")"; return 0; fi
  if ! have curl || ! have jq; then echo "MISS $name (needs curl+jq)" >&2; return 1; fi
  url="$(gh_asset_url "$repo" "$re")"
  if [ -z "$url" ] || [ "$url" = "null" ]; then
    echo "MISS $name (no arm64 asset in $repo latest release)" >&2
    return 1
  fi
  f="$TMP/${url##*/}"
  echo "[*] $name <- $url"
  curl -fL --max-time 180 -o "$f" "$url" || { echo "MISS $name (download failed)" >&2; return 1; }
  case "$f" in
    *.zip)
      unzip -o -j "$f" "$name" -d "$BIN" >/dev/null 2>&1 || unzip -o -j "$f" -d "$BIN" >/dev/null 2>&1
      ;;
    *.tar.gz|*.tgz)
      tar -xzf "$f" -C "$TMP" >/dev/null 2>&1 && cp "$TMP/$name" "$BIN/$name"
      ;;
    *)
      cp "$f" "$BIN/$name"
      ;;
  esac
  chmod 755 "$BIN/$name" 2>/dev/null || true
  if have "$name"; then ok "$name" "$(command -v "$name")"; else echo "MISS $name (extract failed)" >&2; return 1; fi
}

fix_jwt_tool() {
  local py="$HOME/tools/jwt_tool/jwt_tool.py" cfg="$HOME/.jwt_tool/jwtconf.ini"
  if [ ! -f "$py" ]; then
    echo "MISS jwt_tool (clone it first: git clone https://github.com/ticarpi/jwt_tool \"$HOME/tools/jwt_tool\")" >&2
    return 1
  fi
  # Python 3.13+ configparser rejects the colon-bearing comment keys jwt_tool
  # writes, aborting createConfig before [argvals] exists. Restrict the
  # delimiter to '=' for both create and read.
  if ! grep -q 'delimiters=("=",)' "$py"; then
    python3 - "$py" <<'PY'
import sys

p = sys.argv[1]
s = open(p).read()
s = s.replace(
    "config = configparser.ConfigParser(allow_no_value=True)",
    'config = configparser.ConfigParser(allow_no_value=True, delimiters=("=",))',
    1,
)
s = s.replace(
    "    config = configparser.ConfigParser()\n",
    '    config = configparser.ConfigParser(delimiters=("=",))\n',
    1,
)
open(p, "w").write(s)
PY
    ok "jwt_tool patch" "python3.14 configparser delimiters"
  fi
  cat > "$BIN/jwt_tool" <<'WRAP'
#!/usr/bin/env bash
# Termux jwt_tool wrapper: rebuild a stale/incomplete config before running.
set -u
PY="$HOME/tools/jwt_tool/jwt_tool.py"
CFG="$HOME/.jwt_tool/jwtconf.ini"
if [ ! -f "$PY" ]; then
  echo "jwt_tool.py not found at $PY" >&2
  exit 127
fi
if [ ! -f "$CFG" ] || ! grep -q '^\[argvals\]' "$CFG"; then
  [ -f "$CFG" ] && mv "$CFG" "$CFG.stale.$(date +%s)"
  python3 "$PY" >/dev/null 2>&1 || true   # first run builds the config and exits
fi
exec python3 "$PY" "$@"
WRAP
  chmod 755 "$BIN/jwt_tool"
  ok "jwt_tool wrapper" "$BIN/jwt_tool (config self-heal)"
}

fix_attack() {
  pip_install sqlmap impacket || echo "warn: sqlmap/impacket pip install failed" >&2
  if ! have rustscan; then
    pkg install -y rustscan >/dev/null 2>&1 || echo "warn: rustscan install failed" >&2
  fi
  if ! have jwt_tool && [ ! -f "$HOME/tools/jwt_tool/jwt_tool.py" ]; then
    mkdir -p "$HOME/tools"
    git clone --depth 1 https://github.com/ticarpi/jwt_tool "$HOME/tools/jwt_tool" || true
    if [ -f "$HOME/tools/jwt_tool/requirements.txt" ]; then
      pip_install -r "$HOME/tools/jwt_tool/requirements.txt" || true
    fi
  fi
  fix_jwt_tool || true
  if ! have hydra; then
    pkg install -y tur-repo >/dev/null 2>&1 || true
    pkg update -y >/dev/null 2>&1 || true
    pkg install -y thc-hydra >/dev/null 2>&1 || echo "warn: hydra (TUR) install failed" >&2
  fi

  # PowerShell 7 + fleet helpers (plugin invokes `powershell ... tools\fleet-*.ps1`).
  pkg install -y powershell >/dev/null 2>&1 || echo "warn: powershell install failed" >&2
  if have pwsh && [ ! -e "$BIN/powershell" ]; then
    ln -sfn "$(command -v pwsh)" "$BIN/powershell"
  fi

  # hashcat: no Termux package; build against the vendor OpenCL driver.
  if ! have hashcat || [ ! -d "${PREFIX:-/data/data/com.termux/files/usr}/share/hashcat/OpenCL" ]; then
    pkg install -y opencl-headers ocl-icd opencl-vendor-driver >/dev/null 2>&1 || true
    if [ ! -d "$HOME/tools/hashcat" ]; then
      git clone --depth 1 https://github.com/hashcat/hashcat "$HOME/tools/hashcat" >/dev/null 2>&1 \
        || { curl -fL --max-time 300 -o "$TMP/hashcat.tar.gz" \
               "https://codeload.github.com/hashcat/hashcat/tar.gz/refs/heads/master" >/dev/null 2>&1 \
             && tar -xzf "$TMP/hashcat.tar.gz" -C "$HOME/tools" \
             && rm -rf "$HOME/tools/hashcat" \
             && mv "$HOME/tools/hashcat-master" "$HOME/tools/hashcat"; }
    fi
    if [ -d "$HOME/tools/hashcat" ]; then
      echo "[*] building hashcat (several minutes on ARM)..."
      # The Android build path skips -Ideps/sse2neon; include/ is already on the
      # compile line, so expose the submodule header there.
      ln -sfn ../deps/sse2neon/sse2neon.h "$HOME/tools/hashcat/include/sse2neon.h"
      if ( cd "$HOME/tools/hashcat" && make -j"$(nproc)" >/dev/null 2>&1 \
           && make install PREFIX="${PREFIX:-/data/data/com.termux/files/usr}" >/dev/null 2>&1 ); then
        echo "[*] hashcat installed: $(hashcat --version 2>/dev/null)"
      else
        echo "warn: hashcat build failed" >&2
      fi
    fi
  fi

  gh_install ffuf/ffuf 'linux_arm64\.tar\.gz$' ffuf
  gh_install OJ/gobuster '[Ll]inux_arm64\.tar\.gz$' gobuster
  install_nuclei_templates || true

  # nuclei pinned to the last Go 1.19 build: newer releases SIGSYS on Android
  # because seccomp blocks faccessat2 used by os/exec.LookPath.
  if ! have nuclei || ! nuclei -version >/dev/null 2>&1; then
    local nurl="https://github.com/projectdiscovery/nuclei/releases/download/v2.8.9/nuclei_2.8.9_linux_arm64.zip"
    if curl -fL --max-time 180 -o "$TMP/nuclei.zip" "$nurl" \
       && unzip -o -j "$TMP/nuclei.zip" -d "$BIN" >/dev/null 2>&1; then
      chmod 755 "$BIN/nuclei"
    else
      echo "warn: nuclei 2.8.9 install failed" >&2
    fi
  fi
}

case "$MODE" in
  status|--status)
    status
    ;;
  --fix)
    fix_base || exit 1
    status
    ;;
  --attack)
    fix_base || exit 1
    fix_attack || true
    status
    ;;
  --nmap)
    install_nmap_shim || exit 1
    ;;
  --nuclei)
    install_nuclei_templates || exit 1
    ;;
  --jwt)
    fix_jwt_tool || exit 1
    ;;
  *)
    sed -n '2,16p' "$0"
    exit 2
    ;;
esac
