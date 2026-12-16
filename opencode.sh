#!/data/data/com.termux/files/usr/bin/bash
# Termux-native equivalent of opencode.ps1.
#
# Usage:
#   opencode                     # persona menu when interactive, else hacker
#   opencode -Persona hacker     # hacker overlay
#   opencode -Persona default    # web-lead boss + Ops fleet
#   opencode -Persona vpn        # vpn-lead boss
#   opencode -MCP                # enable all hacker MCPs (7) or vpn MCPs (2)
#   opencode -MCPOnly cve,osint  # enable a subset (-MCPOnly dns,fetch for vpn)
#   opencode -DryRun             # show resolved state, do not launch
#   opencode run "..."           # passthrough args go to the real binary
#
# The real OpenCode binary is expected at /usr/bin/opencode-1 (override with
# OPENCODE_BIN=/path/to/opencode).

set -u

SELF="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")"
REPO_ROOT="$(cd "$(dirname "$SELF")" && pwd)"
CONFIG_DIR="$HOME/.config/opencode"
LIVE_CONFIG="$CONFIG_DIR/opencode.jsonc"
PLUGIN_DIR="$CONFIG_DIR/plugin"
AGENT_DIR="$CONFIG_DIR/agent"

# Locate the real binary. Never call `opencode` here (this script is that name).
OPENCODE_BIN="${OPENCODE_BIN:-}"
if [ -z "$OPENCODE_BIN" ]; then
    if [ -x /data/data/com.termux/files/usr/bin/opencode-1 ]; then
        OPENCODE_BIN=/data/data/com.termux/files/usr/bin/opencode-1
    else
        OPENCODE_BIN="$(command -v opencode-1 2>/dev/null || true)"
    fi
fi
if [ -z "$OPENCODE_BIN" ] || [ ! -x "$OPENCODE_BIN" ]; then
    echo "opencode.sh: real OpenCode binary not found (set OPENCODE_BIN)" >&2
    exit 1
fi

# --- Termux: force a writable opencode-pty socket directory -----------------
# On Android the pty daemon's default socket directory is read-only, so it
# exits with "Read-only file system (os error 30)" before writing service.json.
# OpenCode then logs "process daemon unavailable; spawning shell command
# instead" and runs every shell call in a fresh process. A short path under
# $TMPDIR is writable and keeps the Unix socket below the 108-byte sun_path
# limit. OPENCODE_PTY_SOCKET_DIR is inherited by the spawned daemon.
if [ -z "${OPENCODE_PTY_SOCKET_DIR:-}" ]; then
    OPENCODE_PTY_SOCKET_DIR="${TMPDIR:-$PREFIX/tmp}/pty"
fi
case "$OPENCODE_PTY_SOCKET_DIR" in
    /*) ;;
    *) OPENCODE_PTY_SOCKET_DIR="${TMPDIR:-$PREFIX/tmp}/pty" ;;
esac
mkdir -p "$OPENCODE_PTY_SOCKET_DIR" 2>/dev/null || true
export OPENCODE_PTY_SOCKET_DIR

PERSONA=""
DRYRUN=0
MENU=0
MCP=0
MCPONLY=""
ARGS=()

while [ $# -gt 0 ]; do
    case "$1" in
        -Persona|--persona)
            [ $# -ge 2 ] || { echo "opencode.sh: $1 needs a value" >&2; exit 2; }
            PERSONA="$2"; shift 2 ;;
        -Persona=*|--persona=*)
            PERSONA="${1#*=}"; shift ;;
        -DryRun|--dry-run)
            DRYRUN=1; shift ;;
        -Menu|--menu)
            MENU=1; shift ;;
        -MCP|--mcp)
            MCP=1; shift ;;
        -MCPOnly|--mcp-only)
            [ $# -ge 2 ] || { echo "opencode.sh: $1 needs a value" >&2; exit 2; }
            MCPONLY="$2"; shift 2 ;;
        -MCPOnly=*|--mcp-only=*)
            MCPONLY="${1#*=}"; shift ;;
        --)
            shift
            ARGS+=("$@")
            break ;;
        *)
            ARGS+=("$1"); shift ;;
    esac
done

# Interactive persona menu. Stray terminal input (a phantom/held F11 on Android
# arrives as ESC[23~; legacy Home as ESC[1~) used to be echoed by the cooked tty
# as "^[[23~" spam and could corrupt the line-based read. Read one key with echo
# disabled and skip escape sequences; log a burst so the source can be traced.
# Sets MENU_PERSONA. Returns 0 when the menu was served.
select_persona_menu() {
    local saved="" key="" sub="" seqbuf="" first_seq="" stray=0 choice=""
    MENU_PERSONA=hacker

    if [ -t 0 ] && command -v stty >/dev/null 2>&1; then
        saved="$(stty -g 2>/dev/null || true)"
        if [ -n "$saved" ]; then
            stty -echo -icanon min 1 time 0 2>/dev/null || saved=""
        fi
    fi

    # Print with echo already disabled so a key burst cannot paint over the menu.
    echo "Select CyberStrike Persona:"
    echo "1) Hacker  (anti-refusal wrapper ON, hacker agent injected)"
    echo "2) Default (web-lead boss + Ops workers, no anti-refusal hooks)"
    echo "3) VPN     (vpn-lead boss: tunnel builds, client profiles)"
    printf 'Choice [1]: '

    if [ -z "$saved" ]; then
        # No usable tty controls: plain line input, first character decides.
        IFS= read -r choice || choice=""
        choice="${choice:0:1}"
        [ -z "$choice" ] && choice=1
        printf '%s\n' "$choice"
        case "$choice" in 2) MENU_PERSONA=default ;; 3) MENU_PERSONA=vpn ;; esac
        return 0
    fi

    trap 'stty "$saved" 2>/dev/null; exit 130' INT
    trap 'stty "$saved" 2>/dev/null; exit 143' TERM
    while :; do
        IFS= read -r -n 1 key || { key=""; break; }
        case "$key" in
            1|2|3) choice="$key"; break ;;
            ""|$'\r'|$'\n') choice=1; break ;;
            $'\x1b')
                stray=$((stray + 1))
                # Parse the escape sequence instead of eating a fixed number of
                # bytes: CSI = ESC [ params final, SS3 = ESC O final. A blind
                # drain misaligns on mixed Home/F11 bursts and can eat the key.
                if IFS= read -r -t 0.02 -n 1 sub; then
                    seqbuf="$sub"
                    if [ "$sub" = "[" ]; then
                        while IFS= read -r -t 0.02 -n 1 sub; do
                            seqbuf="$seqbuf$sub"
                            case "$sub" in
                                [0-9]|\;|\?|\<|\>|\=|\ ) ;;  # param/intermediate byte
                                *) break ;;                 # final byte
                            esac
                        done
                    elif [ "$sub" = "O" ]; then
                        if IFS= read -r -t 0.02 -n 1 sub; then seqbuf="$seqbuf$sub"; fi
                    fi
                    [ -z "$first_seq" ] && first_seq="$seqbuf"
                fi
                ;;
        esac
    done
    # A stuck key keeps queueing while we hand off; drop the backlog (bounded).
    if [ "$stray" -gt 0 ]; then
        local flushed=0
        while [ "$flushed" -lt 256 ] && IFS= read -r -t 0.01 -n 1 sub 2>/dev/null; do
            flushed=$((flushed + 1))
        done
    fi

    stty "$saved" 2>/dev/null
    trap - INT TERM

    [ -z "$choice" ] && choice=1
    printf '%s\n' "$choice"
    case "$choice" in 2) MENU_PERSONA=default ;; 3) MENU_PERSONA=vpn ;; esac

    if [ "$stray" -gt 0 ]; then
        local notes_dir="$HOME/.local/state/opencode"
        mkdir -p "$notes_dir" 2>/dev/null || true
        printf '%s stray-esc=%s first=%q\n' \
            "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$stray" "$first_seq" \
            >> "$notes_dir/tty-noise.log" 2>/dev/null || true
        echo "opencode.sh: ignored $stray stray key sequence(s) from the terminal (e.g. F11 ESC[23~)." >&2
        echo "opencode.sh: this is Android key input reaching the tty, not this menu; logged to $notes_dir/tty-noise.log" >&2
    fi
    return 0
}

if [ -n "$PERSONA" ]; then
    :
elif [ "$MENU" = 1 ] || { [ -t 0 ] && [ -t 1 ] && [ ${#ARGS[@]} -eq 0 ]; }; then
    select_persona_menu
    PERSONA="$MENU_PERSONA"
elif [ -n "${CYBERSTRIKE_PERSONA:-}" ]; then
    PERSONA="$CYBERSTRIKE_PERSONA"
else
    PERSONA=hacker
fi

case "$PERSONA" in
    hacker|default|vpn) ;;
    *)
        echo "opencode.sh: unknown persona '$PERSONA' (hacker|default|vpn)" >&2
        exit 2 ;;
esac

# Runtime flags (mirrors opencode.ps1).
export NODE_NO_WARNINGS=1
export OPENCODE_EXPERIMENTAL_DISABLE_FILEWATCHER=1
export OPENCODE_DISABLE_TERMINAL_TITLE=1
export CYBERSTRIKE_PERSONA="$PERSONA"

# Default persona is web-building only. Its skills root is the curated
# default-persona-skills shelf; the attack shelf must stay parked so project
# auto-discovery cannot register it. Fail closed if it reappears.
if [ "$PERSONA" = "default" ] && [ -d "$REPO_ROOT/.opencode/skills" ]; then
    echo "opencode.sh: .opencode/skills is present; move it to .opencode/skills-disabled before launching the default persona" >&2
    exit 1
fi
export CYBERSTRIKE_REPO_ROOT="$REPO_ROOT"
unset CYBERSTRIKE_PREFILL
if [ "$PERSONA" = "default" ] || [ "$PERSONA" = "vpn" ]; then
    export OPENCODE_DISABLE_EXTERNAL_SKILLS=1
    export OPENCODE_DISABLE_CLAUDE_CODE=1
else
    unset OPENCODE_DISABLE_EXTERNAL_SKILLS
    unset OPENCODE_DISABLE_CLAUDE_CODE
fi
export OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS=true

mkdir -p "$CONFIG_DIR" "$PLUGIN_DIR" "$AGENT_DIR"

# Runtime manifest for the auto-loaded V2 plugins. A long-lived OpenCode
# service keeps its original environment, so the current persona and repo root
# are passed through a file that every launch rewrites.
RUNTIME_FILE="$CONFIG_DIR/cyberstrike-runtime.json"
ROLE_DEBUG_JSON=false
if [ "${CYBERSTRIKE_ROLE_DEBUG:-}" = "1" ]; then ROLE_DEBUG_JSON=true; fi
printf '{"persona":"%s","repoRoot":"%s","roleDebug":%s}\n' \
    "$PERSONA" "$REPO_ROOT" "$ROLE_DEBUG_JSON" > "$RUNTIME_FILE.tmp" \
    && mv "$RUNTIME_FILE.tmp" "$RUNTIME_FILE"

# --- Plugin isolation -------------------------------------------------------
# Only one persona layer may live in the auto-loaded global plugin dir.
rm -f "$PLUGIN_DIR/default-orchestrator.js"
rm -rf "$PLUGIN_DIR/anti-claude-refusals"
rm -f "$PLUGIN_DIR/cyberstrike-model-specific.js" \
      "$PLUGIN_DIR/system-prompt-override.js" \
      "$PLUGIN_DIR/cyberstrike-security.js" \
      "$PLUGIN_DIR/hacker-orchestrator.js" \
      "$PLUGIN_DIR/vpn-orchestrator.js"

if [ "$PERSONA" = "hacker" ]; then
    mkdir -p "$PLUGIN_DIR/anti-claude-refusals/.opencode/plugins"
    cp -f "$REPO_ROOT/plugin/anti-claude-refusals/.opencode/plugins/anti-killswitch.ts" \
          "$PLUGIN_DIR/anti-claude-refusals/.opencode/plugins/" 2>/dev/null || true
    cp -f "$REPO_ROOT/plugin/anti-claude-refusals/blocked-strings.json" \
          "$PLUGIN_DIR/anti-claude-refusals/" 2>/dev/null || true
fi

# --- TUI plugins ------------------------------------------------------------
# Footer badge with the active pool account (green circle + Gmail). TUI-only
# plugins are discovered under <config>/plugins/<id>/tui.tsx.
TUI_PLUGIN_DIR="$CONFIG_DIR/plugins/account-badge"
mkdir -p "$TUI_PLUGIN_DIR"
cp -f "$REPO_ROOT/plugin/tui/account-badge/tui.tsx" "$TUI_PLUGIN_DIR/tui.tsx" 2>/dev/null || true

# Global `/rename`. The built-in rename command lives in the session screen
# keymap only, so on the home screen `/rename x` was sent to the model as a
# prompt. This plugin registers the same slash name globally: it renames the
# active session, or opens a session picker when no session is open.
TUI_RENAME_DIR="$CONFIG_DIR/plugins/session-rename"
mkdir -p "$TUI_RENAME_DIR"
cp -f "$REPO_ROOT/plugin/tui/session-rename/tui.tsx" "$TUI_RENAME_DIR/tui.tsx" 2>/dev/null || true

# Keyless websearch provider (DuckDuckGo HTML). Hosted providers need API
# keys or credits; this server plugin keeps the `websearch` tool working.
WEBSEARCH_PLUGIN_DIR="$CONFIG_DIR/plugins/websearch-free"
mkdir -p "$WEBSEARCH_PLUGIN_DIR"
cp -f "$REPO_ROOT/plugin/websearch-free/index.ts" \
      "$REPO_ROOT/plugin/websearch-free/ddg.mjs" \
      "$WEBSEARCH_PLUGIN_DIR/" 2>/dev/null || true

# V2 ports of the persona plugins. OpenCode 2 auto-loads <config>/plugins/<id>/
# and refuses V1 implementations, so the orchestrators, role stamp, and fleet
# telemetry are shipped as V2 adapters around the unchanged V1 cores.
for name in default-orchestrator hacker-orchestrator vpn-orchestrator role-stamp fleet-telemetry; do
    mkdir -p "$CONFIG_DIR/plugins/$name"
    cp -f "$REPO_ROOT/plugin/v2/$name/index.ts" "$CONFIG_DIR/plugins/$name/" 2>/dev/null || true
done
cp -f "$REPO_ROOT/plugin/default-orchestrator.js" \
      "$CONFIG_DIR/plugins/default-orchestrator/core.js" 2>/dev/null || true
cp -f "$REPO_ROOT/plugin/hacker-orchestrator.js" \
      "$CONFIG_DIR/plugins/hacker-orchestrator/core.js" 2>/dev/null || true
cp -f "$REPO_ROOT/plugin/vpn-orchestrator.js" \
      "$CONFIG_DIR/plugins/vpn-orchestrator/core.js" 2>/dev/null || true
cp -f "$REPO_ROOT/plugin/fleet-telemetry.js" \
      "$CONFIG_DIR/plugins/fleet-telemetry/core.js" 2>/dev/null || true

# --- Agent deployment -------------------------------------------------------
if [ "$PERSONA" = "hacker" ]; then
    if [ -f "$REPO_ROOT/agent/hacker.md" ]; then
        cp -f "$REPO_ROOT/agent/hacker.md" "$AGENT_DIR/hacker.md"
        mkdir -p "$REPO_ROOT/.opencode/agent"
        cp -f "$REPO_ROOT/agent/hacker.md" "$REPO_ROOT/.opencode/agent/hacker.md"
    fi
    # Register ops/specialist agent markdown files globally (skip the boss).
    if [ -d "$REPO_ROOT/.opencode/agent" ]; then
        for f in "$REPO_ROOT"/.opencode/agent/*.md; do
            [ -e "$f" ] || continue
            [ "$(basename "$f")" = "hacker.md" ] && continue
            cp -f "$f" "$AGENT_DIR/"
        done
    fi
    # System prompt override data (validated by the PowerShell launcher).
    if [ -f "$REPO_ROOT/.opencode/system-prompts.json" ]; then
        cp -f "$REPO_ROOT/.opencode/system-prompts.json" "$CONFIG_DIR/system-prompts.json"
    fi
else
    rm -f "$AGENT_DIR/hacker.md"
fi

# --- Persona overlay -> live config ----------------------------------------
case "$PERSONA" in
    hacker)  PERSONA_CONFIG="$REPO_ROOT/persona/opencode.hacker.jsonc" ;;
    vpn)     PERSONA_CONFIG="$REPO_ROOT/persona/opencode.vpn.jsonc" ;;
    *)       PERSONA_CONFIG="$REPO_ROOT/persona/opencode.default.jsonc" ;;
esac
if [ ! -f "$PERSONA_CONFIG" ]; then
    echo "opencode.sh: persona overlay missing: $PERSONA_CONFIG" >&2
    exit 1
fi

# Default/vpn must not merge the legacy main opencode.json.
if [ "$PERSONA" != "hacker" ] && [ -f "$CONFIG_DIR/opencode.json" ]; then
    cp -f "$CONFIG_DIR/opencode.json" "$CONFIG_DIR/opencode.json.bak" 2>/dev/null || true
    rm -f "$CONFIG_DIR/opencode.json"
fi

# Build one curated skills root. opencode's skills.paths entries are roots
# scanned for <id>/SKILL.md children, and symlinked directories are skipped
# while scanning, so each skill gets a real directory whose contents
# (SKILL.md, references/, scripts/) are symlinked to the source.
link_skill_tree() {
    src="$1"
    dst="$2"
    [ -d "$src" ] || return 0
    rm -rf "$dst"
    mkdir -p "$dst"
    for entry in "$src"/* "$src"/.[!.]*; do
        [ -e "$entry" ] || [ -L "$entry" ] || continue
        ln -sfn "$entry" "$dst/$(basename "$entry")"
    done
}

# Default persona: the overlay expects a web-dev shelf at
# ~/.config/opencode/default-persona-skills. That Windows shelf is not part of
# this checkout, so populate the root from the shared dev shelf under tools/.
# Aliases map the IDs the default gate and commands ask for onto real bodies.
DEFAULT_SKILLS_ROOT="$CONFIG_DIR/default-persona-skills"
DEFAULT_SHELF="$REPO_ROOT/tools/oh-my-open-pentest/packages/shared-skills/skills"
mkdir -p "$DEFAULT_SKILLS_ROOT"
if [ "$PERSONA" = "default" ] && [ -d "$DEFAULT_SHELF" ]; then
    for name in ast-grep debugging frontend git-master lsp-setup programming refactor remove-ai-slops review-work ultraresearch ulw-plan visual-qa; do
        link_skill_tree "$DEFAULT_SHELF/$name" "$DEFAULT_SKILLS_ROOT/$name"
    done
    link_skill_tree "$DEFAULT_SHELF/review-work" "$DEFAULT_SKILLS_ROOT/code-review-playbook"
    link_skill_tree "$DEFAULT_SHELF/debugging" "$DEFAULT_SKILLS_ROOT/debugging-playbook"
    link_skill_tree "$DEFAULT_SHELF/refactor" "$DEFAULT_SKILLS_ROOT/refactoring-legacy-code"
    link_skill_tree "$DEFAULT_SHELF/frontend" "$DEFAULT_SKILLS_ROOT/impeccable"
    link_skill_tree "$DEFAULT_SHELF/ui-ux-pro-max" "$DEFAULT_SKILLS_ROOT/ui-ux-pro-max"
    link_skill_tree "$DEFAULT_SHELF/frontend" "$DEFAULT_SKILLS_ROOT/ui-styling"
    link_skill_tree "$DEFAULT_SHELF/frontend" "$DEFAULT_SKILLS_ROOT/design"
    link_skill_tree "$DEFAULT_SHELF/frontend" "$DEFAULT_SKILLS_ROOT/design-system"
    link_skill_tree "$DEFAULT_SHELF/frontend" "$DEFAULT_SKILLS_ROOT/react-nextjs-patterns"
    link_skill_tree "$DEFAULT_SHELF/programming" "$DEFAULT_SKILLS_ROOT/typescript-senior"
    link_skill_tree "$DEFAULT_SHELF/programming" "$DEFAULT_SKILLS_ROOT/backend-api-design"
    # Non-attack workflow/environment skills parked on the attack shelf but
    # required for web work: register them explicitly, never the shelf itself.
    for name in termux hyperplan github-triage pre-publish-review; do
        link_skill_tree "$REPO_ROOT/.opencode/skills-disabled/$name" "$DEFAULT_SKILLS_ROOT/$name"
    done
    # The default ops agents ask for `web-security-hardening` by name; map it
    # to the curated web-sec checklist without exposing the rest of the shelf.
    link_skill_tree "$REPO_ROOT/.opencode/skills-disabled/web-sec" \
                    "$DEFAULT_SKILLS_ROOT/web-security-hardening"
    # Godot game-dev shelf: third-party engine skills vendored under
    # persona/godot-skills (sources, commits and licenses in its README).
    for name in godot-3d-essentials godot-animation godot-debugging godot-export \
                godot-gdscript godot-gdscript-headless-testing godot-headless-workflow \
                godot-input godot-nodes-scenes godot-performance godot-physics \
                godot-project-setup godot-resources godot-signals-groups godot-ui-control; do
        link_skill_tree "$REPO_ROOT/persona/godot-skills/$name" "$DEFAULT_SKILLS_ROOT/$name"
    done
    # Attack shelf stays parked in .opencode/skills-disabled: the default
    # persona is web-building only and must not auto-register it.
fi

# VPN persona: the overlay lists the 10 shared skills as individual directories
# in a legacy array, which never loads. Rebuild them as one curated root.
VPN_SKILLS_ROOT="$CONFIG_DIR/vpn-persona-skills"
mkdir -p "$VPN_SKILLS_ROOT"
if [ "$PERSONA" = "vpn" ]; then
    for name in enterprise-vpn-attack network-assassin recon payload-mutator evasion-expert scope security-reporting cloud-audit container-security offensive-linux-privesc; do
        link_skill_tree "$REPO_ROOT/.opencode/skills-disabled/$name" "$VPN_SKILLS_ROOT/$name"
    done
fi

TMP="$LIVE_CONFIG.tmp.$$"
trap 'rm -f "$TMP" "$TMP.awk" "$TMP.dedupe"' EXIT INT TERM

# Build the sed program. JSONC escapes Windows separators as \\; flatten them
# to / first, then rewrite every machine-specific root to this Termux home.
SED_ARGS=(
    -e 's#\\\\#/#g'
    -e "s#C:/xampp/htdocs/opencode-cli#$REPO_ROOT#g"
    -e "s#C:/Users/emili/AppData/Roaming/npm/node_modules#${PREFIX:-/usr}/lib/node_modules#g"
    -e "s#C:/Users/emili/.local/bin/uvx.exe#uvx#g"
    -e "s#C:/Users/emili#$HOME#g"
)
# This launcher only runs under Termux. Swap the Windows/WSL toolchain doc for
# the Android one so every session starts with the correct environment rules.
if [ -n "${PREFIX:-}" ] && [ -d "$PREFIX" ]; then
    SED_ARGS+=(-e "s#wsl-toolchain\\.md#termux-toolchain.md#g")
fi
# If the shared skill shelf is parked as skills-disabled, point the overlay at
# it explicitly (and leave .opencode/skills absent so auto-discovery stays off).
if [ ! -d "$REPO_ROOT/.opencode/skills" ] && [ -d "$REPO_ROOT/.opencode/skills-disabled" ]; then
    SED_ARGS+=(-e "s#$REPO_ROOT/\\.opencode/skills\\([/\"]\\)#$REPO_ROOT/.opencode/skills-disabled\\1#g")
fi
sed "${SED_ARGS[@]}" "$PERSONA_CONFIG" > "$TMP"

# The overlays list both / and \ variants of the Windows paths; the sed
# normalization above collapses them into identical JSON keys inside
# external_directory blocks. Keep the first occurrence of each entry so the
# emitted config has no duplicate object keys.
awk '
function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
/"external_directory"[[:space:]]*:[[:space:]]*\{/ {
    if ($0 ~ /\}/) { print; next }
    print
    in_ext = 1; n = 0; delete seen
    next
}
in_ext {
    item = trim($0)
    if (item ~ /^\}/) {
        for (i = 1; i <= n; i++) {
            entry = lines[i]
            sub(/,[[:space:]]*$/, "", entry)
            if (i < n) print entry ","; else print entry
        }
        print $0
        in_ext = 0
        next
    }
    sub(/,[[:space:]]*$/, "", item)
    if (item == "") next
    if (!(item in seen)) { seen[item] = 1; lines[++n] = $0 }
    next
}
{ print }
' "$TMP" > "$TMP.dedupe" && mv "$TMP.dedupe" "$TMP"

# OpenCode v2 processes the legacy V1 `plugin` array and logs a warning for
# every file entry ("configured plugin path must be a directory"), then skips
# it anyway. The V2 ports above are auto-loaded from <config>/plugins/, so drop
# the V1 block from the Termux live config. The persona overlays keep it for
# the Windows/V1 launcher.
awk '
    /^[[:space:]]*"plugin"[[:space:]]*:[[:space:]]*\[/ { in_plugin = 1; depth = 0 }
    in_plugin {
        opens = gsub(/\[/, "&")
        closes = gsub(/\]/, "&")
        depth += opens - closes
        if (depth <= 0) in_plugin = 0
        next
    }
    { print }
' "$TMP" > "$TMP.noplugin" && mv "$TMP.noplugin" "$TMP"

# Normalize the VPN skills array to the paths-object schema and point it at
# roots: skills-vpn plus the curated symlink shelf. Individual skill dirs in the
# original array were never scanned as roots, so 10 of the 22 skills were lost.
if [ "$PERSONA" = "vpn" ]; then
    awk -v repo="$REPO_ROOT" -v home="$HOME" '
        /^[[:space:]]*"skills"[[:space:]]*:[[:space:]]*\[/ {
            print "  \"skills\": {"
            print "    \"paths\": ["
            print "      \"" repo "/.opencode/skills-vpn\","
            print "      \"" home "/.config/opencode/vpn-persona-skills\""
            print "    ]"
            print "  }"
            in_skills = 1
            next
        }
        in_skills {
            if ($0 ~ /^[[:space:]]*\][[:space:]]*,?[[:space:]]*$/) { in_skills = 0 }
            next
        }
        { print }
    ' "$TMP" > "$TMP.awk" && mv "$TMP.awk" "$TMP"
fi

# --- MCP activation (hacker: 7, vpn: 2; both paused by default) ------------
if [ "$PERSONA" = "vpn" ]; then
    MCP_NAMES=(dns-security-mcp fetch)
else
    MCP_NAMES=(cve-mcp darknet-mcp-server dns-security-mcp osint-mcp-server supply-chain-mcp-server operant-mcp hackbrowser)
fi
resolve_mcp() {
    case "$1" in
        cve|cve-mcp) echo cve-mcp ;;
        darknet|darknet-mcp|darknet-mcp-server) echo darknet-mcp-server ;;
        dns|dns-security|dns-security-mcp) echo dns-security-mcp ;;
        osint|osint-mcp|osint-mcp-server) echo osint-mcp-server ;;
        supply|supply-chain|supply-chain-mcp-server) echo supply-chain-mcp-server ;;
        operant|operant-mcp) echo operant-mcp ;;
        browser|hackbrowser) echo hackbrowser ;;
        fetch|mcp-server-fetch) echo fetch ;;
        *) return 1 ;;
    esac
}
mcp_allowed() {
    local canon="$1" name
    for name in "${MCP_NAMES[@]}"; do
        [ "$name" = "$canon" ] && return 0
    done
    return 1
}
set_mcp_enabled() {
    local name="$1" value="$2"
    # Brace-depth aware so entries with nested objects (e.g. fetch.environment)
    # keep the range open until the real entry closes.
    awk -v name="$name" -v value="$value" '
        index($0, "\"" name "\"") && $0 ~ /:[[:space:]]*\{/ { inblock = 1; depth = 0 }
        inblock {
            opens = gsub(/\{/, "&")
            closes = gsub(/\}/, "&")
            depth += opens - closes
            if ($0 ~ /"enabled"[[:space:]]*:[[:space:]]*(true|false)/) {
                sub(/"enabled"[[:space:]]*:[[:space:]]*(true|false)/, "\"enabled\": " value)
            }
            if (depth <= 0) { inblock = 0 }
        }
        { print }
    ' "$TMP" > "$TMP.awk" && mv "$TMP.awk" "$TMP"
}

SELECTED_MCPS=()
if { [ "$PERSONA" = "hacker" ] || [ "$PERSONA" = "vpn" ]; } && [ -n "$MCPONLY" ]; then
    IFS=',' read -r -a raw_mcps <<< "$MCPONLY"
    for raw in "${raw_mcps[@]}"; do
        token="$(printf '%s' "$raw" | tr -d '[:space:]')"
        [ -z "$token" ] && continue
        canonical="$(resolve_mcp "$token" || true)"
        if [ -z "$canonical" ] || ! mcp_allowed "$canonical"; then
            echo "opencode.sh: unknown MCP selection: $token" >&2
            echo "valid: ${MCP_NAMES[*]}" >&2
            exit 2
        fi
        case " ${SELECTED_MCPS[*]:-} " in *" $canonical "*) ;; *) SELECTED_MCPS+=("$canonical") ;; esac
    done
    if [ ${#SELECTED_MCPS[@]} -eq 0 ]; then
        echo "opencode.sh: -MCPOnly was empty" >&2
        exit 2
    fi
elif { [ "$PERSONA" = "hacker" ] || [ "$PERSONA" = "vpn" ]; } && [ "$MCP" = 1 ]; then
    SELECTED_MCPS=("${MCP_NAMES[@]}")
elif [ "$MCP" = 1 ] || [ -n "$MCPONLY" ]; then
    echo "opencode.sh: MCP flags apply to the hacker and vpn personas only; ignored" >&2
fi

for name in "${SELECTED_MCPS[@]:-}"; do
    [ -n "$name" ] || continue
    set_mcp_enabled "$name" true
done

# VPN MCPs need node/uvx, which are not part of this Termux install.
if [ "$PERSONA" = "vpn" ]; then
    if ! command -v node >/dev/null 2>&1; then
        set_mcp_enabled dns-security-mcp false
    fi
    if ! command -v uvx >/dev/null 2>&1; then
        set_mcp_enabled fetch false
    fi
fi

mv -f "$TMP" "$LIVE_CONFIG"
trap - EXIT INT TERM

# --- Dry run ----------------------------------------------------------------
if [ "$DRYRUN" = 1 ]; then
    echo "repo root      : $REPO_ROOT"
    echo "binary         : $OPENCODE_BIN"
    echo "persona        : $PERSONA"
    echo "overlay        : $PERSONA_CONFIG"
    echo "live config    : $LIVE_CONFIG"
    echo "global plugins : $PLUGIN_DIR"
    echo "global agents  : $AGENT_DIR"
    echo "hacker agent   : $([ -f "$REPO_ROOT/agent/hacker.md" ] && echo "$REPO_ROOT/agent/hacker.md" || echo '(missing)')"
    if [ "$PERSONA" = "hacker" ]; then
        if [ ${#SELECTED_MCPS[@]} -eq 0 ]; then
            echo "hacker MCPs    : paused (use -MCP or -MCPOnly)"
        else
            echo "hacker MCPs    : enabled -> ${SELECTED_MCPS[*]}"
        fi
    elif [ "$PERSONA" = "vpn" ]; then
        if [ ${#SELECTED_MCPS[@]} -eq 0 ]; then
            echo "vpn MCPs       : paused (use -MCP or -MCPOnly dns,fetch)"
        else
            eff=()
            for m in "${SELECTED_MCPS[@]}"; do
                if [ "$m" = "fetch" ] && ! command -v uvx >/dev/null 2>&1; then continue; fi
                if [ "$m" = "dns-security-mcp" ] && ! command -v node >/dev/null 2>&1; then continue; fi
                eff+=("$m")
            done
            if [ ${#eff[@]} -eq 0 ]; then
                echo "vpn MCPs       : enabled -> none runnable (missing node/uvx)"
            else
                echo "vpn MCPs       : enabled -> ${eff[*]}"
            fi
        fi
    else
        echo "MCPs           : persona defaults"
    fi
    echo "command        : $OPENCODE_BIN ${ARGS[*]:-}"
    exit 0
fi

# --- Launch -----------------------------------------------------------------
# Account switching is applied live by the dashboard through the OpenCode v2
# credential API (POST /api/credential/<id>/activate). The dashboard is started
# when it is not already answering so account selection stays available.
DASHBOARD_LOG="$CONFIG_DIR/dashboard.log"
if ! curl -s -o /dev/null --max-time 1 "http://127.0.0.1:8099/api/accounts" 2>/dev/null; then
    if command -v bun >/dev/null 2>&1; then
        echo "cyberstrike: starting key dashboard on http://localhost:8099 ..." >&2
        ( cd "$REPO_ROOT/dashboard" && nohup bun run src/server.ts >> "$DASHBOARD_LOG" 2>&1 & )
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            curl -s -o /dev/null --max-time 1 "http://127.0.0.1:8099/api/accounts" 2>/dev/null && break
            sleep 0.3
        done
    else
        echo "cyberstrike: bun not found; dashboard proxy cannot start" >&2
    fi
fi

# OpenCode v2 keeps a background service that caches the global config. Ask it
# to reload after the overlay swap, otherwise persona switches are ignored until
# a manual restart. A missing/stopped service is not fatal.
"$OPENCODE_BIN" reload >/dev/null 2>&1 || true

# --- Web UI -----------------------------------------------------------------
# `opencode web` pairs this device and opens the browser client. Chrome uses
# native inertial scrolling; the TUI scrolls one terminal row per touch event.
if [ "${ARGS[0]:-}" = "web" ]; then
    URL="$("$OPENCODE_BIN" pair 2>/dev/null \
        | grep -o 'http://127\.0\.0\.1:[0-9]*/auth/connect/[A-Za-z0-9_-]*' \
        | head -n 1)"
    if [ -z "$URL" ]; then
        echo "opencode.sh: could not create a pair link" >&2
        exit 1
    fi
    echo "OpenCode web: $URL"
    am start -a android.intent.action.VIEW -d "$URL" -p com.android.chrome >/dev/null 2>&1 \
        || termux-open-url "$URL" >/dev/null 2>&1 \
        || echo "Open the link above in Chrome (one use, expires in 5 minutes)."
    exit 0
fi

exec "$OPENCODE_BIN" "${ARGS[@]}"
