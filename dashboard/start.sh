#!/data/data/com.termux/files/usr/bin/bash
# Termux launcher for the OpenCode dashboard (Bun), mirroring start.ps1.
#
# Usage:
#   ./start.sh                 # foreground on port 8099
#   ./start.sh --background    # detached, logs to dashboard-termux.log
#   ./start.sh --port 899      # different port
#   ./start.sh --status        # pid + HTTP check
#   ./start.sh --stop          # stop the detached server
set -u

DIR="$(cd "$(dirname "$0")" && pwd)"
PORT="${DASHBOARD_PORT:-8099}"
LOG="$DIR/dashboard-termux.log"
PIDFILE="$DIR/dashboard-termux.pid"
MODE=run

usage() {
    echo "usage: start.sh [--port N] [--background|-b] [--stop] [--status]" >&2
    exit 2
}

while [ $# -gt 0 ]; do
    case "$1" in
        --port) [ $# -ge 2 ] || usage; PORT="$2"; shift 2 ;;
        -b|--background) MODE=background; shift ;;
        --stop) MODE=stop; shift ;;
        --status) MODE=status; shift ;;
        -h|--help) usage ;;
        *) usage ;;
    esac
done

running_pid() {
    if [ -f "$PIDFILE" ]; then
        pid="$(cat "$PIDFILE" 2>/dev/null)"
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            printf '%s' "$pid"
            return 0
        fi
    fi
    # Fallback for a server started outside this script. Anchor the pattern so
    # it matches the bun process, not the shell wrapper whose cmdline contains
    # the same text. `pgrep | head` always exits 0, so test the result.
    pid="$(pgrep -f "^bun run src/server\.ts$" 2>/dev/null | head -1)"
    [ -n "$pid" ] && printf '%s' "$pid"
}

case "$MODE" in
    stop)
        pid="$(running_pid)" || { echo "dashboard: not running"; exit 0; }
        kill "$pid" 2>/dev/null
        sleep 1
        kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null
        rm -f "$PIDFILE"
        echo "dashboard: stopped (pid $pid)"
        ;;
    status)
        pid="$(running_pid)" || { echo "dashboard: not running"; exit 1; }
        code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/api/accounts" 2>/dev/null)"
        echo "dashboard: running (pid $pid, port $PORT, HTTP ${code:-none})"
        ;;
    run|background)
        command -v bun >/dev/null 2>&1 || {
            echo "dashboard: bun not found (pkg install bun)" >&2
            exit 1
        }
        if [ ! -d "$DIR/node_modules/zod" ]; then
            echo "dashboard: installing dependencies" >&2
            (cd "$DIR" && bun install) || exit 1
        fi
        if pid="$(running_pid)"; then
            echo "dashboard: already running (pid $pid) on port $PORT"
            exit 0
        fi
        cd "$DIR" || exit 1
        if [ "$MODE" = background ]; then
            DASHBOARD_PORT="$PORT" nohup bun run src/server.ts >> "$LOG" 2>&1 &
            echo $! > "$PIDFILE"
            sleep 2
            echo "dashboard: http://localhost:$PORT (pid $(cat "$PIDFILE"))"
        else
            echo "dashboard: http://localhost:$PORT (Ctrl-C to stop)"
            DASHBOARD_PORT="$PORT" exec bun run src/server.ts
        fi
        ;;
esac
