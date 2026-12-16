#!/usr/bin/env bash
# ============================================================================
# enum.sh — Termux-native web fingerprint + path probe (port of enum.cmd)
# ============================================================================
# Usage:  enum.sh <url> [wordlist]
# Output: plain-text recon report to stdout
# Deps:   curl, sed, grep; dig/nslookup/python3 for DNS (any one)
# ============================================================================
set -u

TARGET="${1:-}"
WL="${2:-}"
if [ -z "$TARGET" ]; then
  echo "Usage: enum.sh <url> [wordlist]"
  exit 2
fi

TMP="${TMPDIR:-/tmp}"
mkdir -p "$TMP"
UA="Mozilla/5.0 (Linux; Android) CyberStrike-Enum/1.0"
BASE="${TARGET%/}"
HOST="$(printf '%s' "$TARGET" | sed -E 's#^[a-zA-Z]+://##; s#/.*##; s#:.*##')"

echo "[enum] target: $TARGET"

echo
echo "=== 1. DNS ==="
if command -v dig >/dev/null 2>&1; then
  dig +short A "$HOST" | head -5
elif command -v nslookup >/dev/null 2>&1; then
  nslookup "$HOST" 2>/dev/null | awk '/^Address: /{print $2}' | head -5
elif command -v python3 >/dev/null 2>&1; then
  python3 - "$HOST" <<'PY'
import socket, sys
try:
    print("\n".join(socket.gethostbyname_ex(sys.argv[1])[2][:5]))
except Exception as exc:
    print("(no A record / DNS failed)", exc)
PY
else
  echo "(no dig / nslookup / python3)"
fi

echo
echo "=== 2. main fingerprint (headers) ==="
curl -s -k -m 20 -A "$UA" -D - -o /dev/null "$TARGET" 2>/dev/null \
  | tr -d '\r' \
  | grep -iE '^HTTP/|^server:|^x-powered-by:|^content-type:|^location:|^set-cookie:|^strict-transport-security:|^content-security-policy:' \
  | head -20

echo
echo "=== 3. body signals ==="
BODY="$TMP/enum_body.html"
if curl -s -k -m 20 -A "$UA" -L "$TARGET" -o "$BODY" 2>/dev/null && [ -s "$BODY" ]; then
  for k in generator wp-content wp-json framework jquery bootstrap angular react next nuxt laravel csrf admin login; do
    if grep -qi -- "$k" "$BODY"; then echo "  hit: $k"; fi
  done
  TITLE="$(sed -n 's:.*<title[^>]*>\(.*\)</title>.*:\1:p' "$BODY" | head -1)"
  [ -n "$TITLE" ] && echo "  title: $TITLE"
else
  echo "  (body fetch failed)"
fi

echo
echo "=== 4. common paths ==="
if [ -n "$WL" ] && [ -f "$WL" ]; then
  head -200 "$WL" | while IFS= read -r p; do
    [ -z "$p" ] && continue
    curl -s -k -m 10 -A "$UA" -o /dev/null \
      -w "%{http_code} %{size_download}B  $BASE/$p\n" "$BASE/$p" 2>/dev/null
  done
else
  for p in index.php index.html robots.txt sitemap.xml .env .git/HEAD admin/ login/ wp-login.php api/ .well-known/security.txt backup/ phpinfo.php server-status; do
    curl -s -k -m 10 -A "$UA" -o /dev/null \
      -w "%{http_code} %{size_download}B  $BASE/$p\n" "$BASE/$p" 2>/dev/null
  done
fi

echo
echo "=== 5. robots.txt ==="
curl -s -k -m 10 -A "$UA" "$BASE/robots.txt" 2>/dev/null \
  | grep -iE 'disallow|allow|sitemap' | head -10

echo
echo "[enum] done."
