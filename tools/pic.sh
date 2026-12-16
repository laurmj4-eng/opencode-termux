#!/data/data/com.termux/files/usr/bin/bash
# pic - stage an Android picture for the OpenCode TUI.
#
# The TUI cannot paste a bitmap from the Android clipboard: Termux clipboard
# paste is text-only. Attachments are files, picked with @ in the composer.
# This helper copies the newest screenshot/photo (or a file you name) into
# <TUI workdir>/pics and prints the exact @mention to type.
#
# Usage:
#   pic                 stage the newest screenshot or camera photo
#   pic PATH            stage PATH (png, jpg, jpeg, webp, gif, pdf)
#   pic -p              open the Android file picker (needs termux-api)
#   pic -l              list staged pictures
#   pic -c              show TUI workdir and staging directory
#
# Env: OPENCODE_PIC_DIR  override the staging directory.

set -u

die() { printf 'pic: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
usage: pic [option|path]

  pic            stage the newest screenshot or camera photo
  pic PATH       stage PATH (png, jpg, jpeg, webp, gif, pdf)
  pic -p         open the Android file picker (needs termux-api)
  pic -l         list staged pictures
  pic -c         show TUI workdir and staging directory

env: OPENCODE_PIC_DIR  override the staging directory
EOF
}

# --- TUI working directory --------------------------------------------------
# Attach search runs from the session location, so stage inside the cwd of the
# running interactive TUI. Read it from /proc; the app shares the Termux uid.
tui_cwd() {
    for pid in $(pgrep -f 'opencode-1' 2>/dev/null); do
        cmd=$(tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null | head -n1)
        case "$cmd" in
            */opencode-1) ;;
            *) continue ;;
        esac
        args=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null)
        # Skip one-shot subcommands; keep the interactive TUI (and mini).
        case "$args" in
            *" serve "*|*" run "*|*" reload "*|*" api "*|*" debug "*|*" session "*|*" models "*|*" plugin "*|*" auth "*|*" mcp "*|*" service "*|*" upgrade"*|*" update"*|*" uninstall"*|*" pair"*|*" stats"*|*" acp"*)
                continue ;;
        esac
        cwd=$(readlink "/proc/$pid/cwd" 2>/dev/null) || continue
        [ -n "$cwd" ] && { printf '%s\n' "$cwd"; return 0; }
    done
    return 1
}

workdir=$(tui_cwd || true)
[ -n "${workdir:-}" ] || workdir=$(readlink -f "$PWD" 2>/dev/null || printf '%s' "$PWD")
dest=${OPENCODE_PIC_DIR:-"$workdir/pics"}

# --- format detection (no `file` on Termux) ---------------------------------
sniff_ext() {
    magic=$(od -An -tx1 -N12 "$1" 2>/dev/null | tr -d ' \n')
    case "$magic" in
        89504e47*) printf 'png' ;;
        ffd8ff*)   printf 'jpg' ;;
        47494638*) printf 'gif' ;;
        25504446*) printf 'pdf' ;;
        52494646*) [ "${magic:16:8}" = "57454250" ] && printf 'webp' ;;
        ????????66747970*) printf 'heic' ;;
    esac
}

# --- newest picture ---------------------------------------------------------
newest_image() {
    find -H \
        "$HOME/storage/pictures/Screenshots" \
        "$HOME/storage/dcim/Screenshots" \
        "$HOME/storage/pictures" \
        "$HOME/storage/dcim/Camera" \
        "$HOME/storage/downloads" \
        -maxdepth 3 -type f \
        \( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' \
           -o -iname '*.webp' -o -iname '*.gif' \) \
        -not -path '*/.*' -printf '%T@ %p\n' 2>/dev/null \
    | sort -nr | head -n1 | cut -d' ' -f2-
}

# --- staging ----------------------------------------------------------------
stage() {
    src=$1
    [ -f "$src" ] || die "not a file: $src"
    [ -r "$src" ] || die "not readable: $src"
    [ -s "$src" ] || die "empty file: $src"

    size=$(stat -c %s "$src" 2>/dev/null || printf '0')
    case "$size" in ''|*[!0-9]*) size=0 ;; esac
    [ "$size" -le 20971520 ] || die "file is over the 20 MiB attachment limit: $src"

    ext=$(sniff_ext "$src")
    case "$ext" in
        png|jpg|gif|webp|pdf) ;;
        heic) die "HEIC/HEIF is not a supported attachment; export the photo as JPEG first" ;;
        *)    die "unsupported image bytes (need PNG, JPEG, GIF, WebP, or PDF): $src" ;;
    esac

    mkdir -p "$dest" || die "cannot create $dest"

    prefix=img
    case "$src" in
        *Screenshot*|*/Screenshots/*) prefix=shot ;;
    esac
    base="${prefix}-$(date +%Y%m%d-%H%M%S)"
    out="$dest/$base.$ext"
    n=1
    while [ -e "$out" ]; do
        out="$dest/$base-$n.$ext"
        n=$((n + 1))
    done

    cp -- "$src" "$out" || die "copy failed: $src -> $out"

    rel=$out
    case "$out" in
        "$workdir"/*) rel=${out#"$workdir"/} ;;
    esac

    kb=$((size / 1024))
    printf 'staged  %s (%s KB)\n' "$out" "$kb"
    if [ "$rel" = "$out" ]; then
        printf 'attach  %s\n' "$out"
        printf 'note    staged outside the TUI workdir; type an @ path that matches the session location\n'
    else
        printf 'attach  @%s\n' "$rel"
        printf 'next    type that @ mention in the TUI composer (needs a model with image input)\n'
    fi
}

case "${1:-}" in
    ''|--newest)
        src=$(newest_image)
        [ -n "${src:-}" ] || die "no screenshots/photos found in shared storage (took a screenshot yet?)"
        stage "$src"
        ;;
    -h|--help)
        usage
        ;;
    -p|--pick)
        command -v termux-storage-get >/dev/null 2>&1 \
            || die "termux-storage-get missing; run: pkg install termux-api (and install the Termux:API app)"
        mkdir -p "$dest" || die "cannot create $dest"
        tmp="$dest/.pick.$$"
        rm -f "$tmp"
        termux-storage-get "$tmp" >/dev/null 2>&1 || die "file picker cancelled or failed"
        [ -s "$tmp" ] || die "file picker returned no data"
        stage "$tmp"
        rm -f "$tmp"
        ;;
    -l|--list)
        [ -d "$dest" ] && find "$dest" -maxdepth 1 -type f -printf '%TY-%Tm-%Td %TH:%TM  %8s  %f\n' 2>/dev/null | sort -r \
            || printf 'no staged pictures (%s missing)\n' "$dest"
        ;;
    -c|--where)
        printf 'tui workdir : %s\nstaging dir : %s\n' "$workdir" "$dest"
        ;;
    -*)
        die "unknown option: $1 (try: pic -h)"
        ;;
    *)
        stage "$1"
        ;;
esac
