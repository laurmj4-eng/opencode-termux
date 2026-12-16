#!/usr/bin/env bash
# ============================================================================
# nmap.sh — Termux nmap shim
# ============================================================================
# Android does not grant CAP_NET_RAW to app UIDs. This shim keeps nmap usable
# on an unrooted device:
#
#   -sS/-sA/-sW/-sM/-sN/-sF/-sX  raw TCP scans  -> -sT connect scan
#   -sU                          raw UDP scan   -> termux-udp-scan.py
#                                                   (connected SOCK_DGRAM probe)
#   -A                           aggressive (-O -sV -sC --traceroute)
#                                                 -> -sV -sC (raw parts dropped)
#   -O/--osscan-*                raw OS detect  -> skipped, -sV added instead
#   --traceroute                 raw traceroute -> skipped
#   -sI/-sO/-sY/-sZ              no userspace equivalent -> clear error
#   -D/-S/--spoof-mac/--send-*   raw packet crafting -> skipped
#
# Everything else (ports, -sV, -sC, NSE, output flags) is passed through.
# The real binary is expected at <dir-of-this-script>/nmap.real.
# ============================================================================
set -u

self_dir=$(cd "$(dirname "$0")" 2>/dev/null && pwd)

find_real() {
  for c in \
    "${NMAP_REAL:-}" \
    "$self_dir/nmap.real" \
    "${PREFIX:-/data/data/com.termux/files/usr}/bin/nmap.real" \
    "$(command -v nmap.real 2>/dev/null || true)"
  do
    [ -n "$c" ] && [ -x "$c" ] && { printf '%s\n' "$c"; return 0; }
  done
  return 1
}

REAL=$(find_real) || {
  echo "[termux-nmap] real nmap binary not found (expected nmap.real next to this shim)" >&2
  exit 127
}

warn() { printf '[termux-nmap] %s\n' "$*" >&2; }

IN=("$@")
n=${#IN[@]}
args=()
hosts=()
downgraded=()
skipped=()
want_udp=0
want_tcp=0
need_os_fallback=0
aggressive=0
ports=""
top_ports=""
i=0

is_value_opt() {
  case "$1" in
    -p|--exclude-ports|-oN|-oX|-oG|-oA|-oS|-oH|-iL|-iR|--exclude|--script|--script-args|\
    --script-args-file|--script-timeout|--data|--data-string|--data-length|--source-port|\
    -g|-e|--dns-servers|--host-timeout|--min-rate|--max-rate|--min-parallelism|\
    --max-parallelism|--max-retries|--min-hostgroup|--max-hostgroup|--scan-delay|\
    --max-scan-delay|--version-intensity|--ttl|--ip-options|--mtu|--scanflags|\
    --stats-every|--top-ports)
      return 0
      ;;
  esac
  return 1
}

while [ "$i" -lt "$n" ]; do
  a="${IN[$i]}"
  case "$a" in
    -sI)
      warn "-sI idle scan cannot be emulated without CAP_NET_RAW"
      exit 2
      ;;
    -sO|-sY|-sZ)
      warn "$a requires CAP_NET_RAW and has no userspace equivalent"
      exit 2
      ;;
    -sSU|-sUS)
      want_udp=1
      want_tcp=1
      downgraded+=("-sS")
      i=$((i + 1))
      continue
      ;;
    -sS|-sA|-sW|-sM|-sN|-sF|-sX)
      downgraded+=("$a")
      want_tcp=1
      i=$((i + 1))
      continue
      ;;
    -sU)
      want_udp=1
      i=$((i + 1))
      continue
      ;;
    -sT)
      want_tcp=1
      args+=("$a")
      i=$((i + 1))
      continue
      ;;
    -A)
      # -A = -O -sV -sC --traceroute; keep the two unprivileged parts.
      args+=("-sV" "-sC")
      want_tcp=1
      aggressive=1
      i=$((i + 1))
      continue
      ;;
    -O|--osscan-limit|--osscan-guess)
      skipped+=("$a")
      need_os_fallback=1
      i=$((i + 1))
      continue
      ;;
    --max-os-tries)
      skipped+=("$a")
      need_os_fallback=1
      i=$((i + 2))
      continue
      ;;
    --traceroute)
      skipped+=("$a")
      i=$((i + 1))
      continue
      ;;
    -D|--decoy|-S|--spoof-mac)
      skipped+=("$a")
      i=$((i + 2))
      continue
      ;;
    --spoof-mac=*|--send-eth|--send-ip)
      skipped+=("$a")
      i=$((i + 1))
      continue
      ;;
    -p)
      if [ "$i" -lt "$((n - 1))" ]; then
        ports="${IN[$((i + 1))]}"
        i=$((i + 2))
      else
        i=$((i + 1))
      fi
      continue
      ;;
    -p*)
      ports="${a#-p}"
      i=$((i + 1))
      continue
      ;;
    --top-ports)
      [ "$i" -lt "$((n - 1))" ] && top_ports="${IN[$((i + 1))]}"
      args+=("$a")
      if [ -n "$top_ports" ]; then
        args+=("$top_ports")
        i=$((i + 2))
      else
        i=$((i + 1))
      fi
      continue
      ;;
    --top-ports=*)
      top_ports="${a#*=}"
      args+=("$a")
      i=$((i + 1))
      continue
      ;;
    -*)
      args+=("$a")
      if is_value_opt "$a" && [ "$i" -lt "$((n - 1))" ]; then
        args+=("${IN[$((i + 1))]}")
        i=$((i + 2))
      else
        i=$((i + 1))
      fi
      continue
      ;;
    *)
      hosts+=("$a")
      args+=("$a")
      i=$((i + 1))
      continue
      ;;
  esac
done

if [ "${#downgraded[@]}" -gt 0 ]; then
  warn "${downgraded[*]} need CAP_NET_RAW (EPERM on Android); using -sT instead"
fi
if [ "$want_udp" -eq 1 ]; then
  warn "-sU needs CAP_NET_RAW; using the unprivileged UDP probe (connected sockets)"
fi
if [ "${#skipped[@]}" -gt 0 ]; then
  warn "${skipped[*]} need CAP_NET_RAW; skipped"
fi
if [ "$aggressive" -eq 1 ]; then
  warn "-A: OS detection and traceroute need root; ran -sV -sC instead"
fi

run_nmap=1
if [ "$want_udp" -eq 1 ] && [ "$want_tcp" -eq 0 ]; then
  run_nmap=0
  case " ${args[*]} " in
    *" -oN "* | *" -oX "* | *" -oG "* | *" -oA "*)
      warn "-oN/-oX/-oG/-oA capture only the TCP engine; UDP rows print to stdout"
      ;;
  esac
fi

udp_rc=0
if [ "$want_udp" -eq 1 ]; then
  if [ "${#hosts[@]}" -eq 0 ]; then
    warn "-sU needs a target host"
    exit 2
  fi
  scanner="${TERMUX_UDP_SCANNER:-}"
  for candidate in \
    "$self_dir/termux-udp-scan.py" \
    "${PREFIX:-/data/data/com.termux/files/usr}/bin/termux-udp-scan.py"
  do
    [ -z "$scanner" ] && [ -f "$candidate" ] && scanner="$candidate"
  done
  if [ -z "$scanner" ] || [ ! -f "$scanner" ]; then
    warn "UDP probe missing (expected termux-udp-scan.py next to the shim)"
    exit 127
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    warn "python3 not found; install it with: pkg install python"
    exit 127
  fi

  scan_args=(--hosts "${hosts[@]}")
  [ -n "$ports" ] && scan_args+=(--ports "$ports")
  [ -z "$ports" ] && [ -n "$top_ports" ] && scan_args+=(--top "$top_ports")
  scan_args+=(--timeout "${TERMUX_UDP_TIMEOUT:-1.0}")
  python3 "$scanner" "${scan_args[@]}"
  udp_rc=$?
fi

if [ "$run_nmap" -eq 0 ]; then
  exit "$udp_rc"
fi

# Rebuild a TCP-only port list when the user used nmap's protocol qualifiers.
if [ -n "$ports" ]; then
  case "$ports" in
    *U:* | *T:* | *S:*)
      tcp_ports=""
      proto=""
      IFS=, read -r -a chunks <<<"$ports"
      for chunk in "${chunks[@]}"; do
        case "$chunk" in
          U:*) proto="U"; chunk="${chunk#U:}" ;;
          T:*) proto="T"; chunk="${chunk#T:}" ;;
          S:*) proto="S"; chunk="${chunk#S:}" ;;
        esac
        [ "$proto" = "U" ] && continue
        [ -n "$chunk" ] && tcp_ports="${tcp_ports:+$tcp_ports,}$chunk"
      done
      [ -n "$tcp_ports" ] && args+=("-p" "$tcp_ports")
      ;;
    *)
      args+=("-p" "$ports")
      ;;
  esac
fi

if [ "$want_tcp" -eq 1 ]; then
  case " ${args[*]} " in
    *" -sT "*) : ;;
    *) args+=("-sT") ;;
  esac
fi

if [ "$need_os_fallback" -eq 1 ]; then
  case " ${args[*]} " in
    *" -sV "* | *" -sn "* | *" -sL "*) : ;;
    *)
      args+=("-sV")
      warn "-O skipped; added -sV service detection as the unprivileged OS hint"
      ;;
  esac
fi

exec "$REAL" "${args[@]}"
