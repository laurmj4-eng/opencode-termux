#!/usr/bin/env python3
"""Validate the three-persona skill layout.

Run from anywhere: python3 tests/skills_layout_check.py
Exit 0 = layout is consistent, 1 = at least one violation.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
OPENCODE = REPO / ".opencode"
HOME = Path.home()
DEFAULT_SHELF = HOME / ".config" / "opencode" / "default-persona-skills"

ERRORS: list[str] = []
NOTES: list[str] = []


def err(msg: str) -> None:
    ERRORS.append(msg)


def note(msg: str) -> None:
    NOTES.append(msg)


def read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8", errors="replace")


def skill_dirs(root: Path) -> dict[str, Path]:
    found: dict[str, Path] = {}
    if not root.is_dir():
        return found
    for child in sorted(root.iterdir()):
        if not child.is_dir():
            continue
        md = child / "SKILL.md"
        if md.is_file():
            found[child.name] = md
    return found


def frontmatter(md: Path) -> tuple[str, str] | None:
    text = read_text(md)
    if not text.startswith("---"):
        return None
    end = text.find("\n---", 3)
    if end == -1:
        return None
    fm = text[3:end]
    name = ""
    desc_parts: list[str] = []
    in_desc = False
    for line in fm.splitlines():
        m = re.match(r"^name:\s*(.*)$", line)
        if m:
            name = m.group(1).strip().strip("'\"")
            continue
        m = re.match(r"^description:\s*(.*)$", line)
        if m:
            val = m.group(1).strip()
            if val in (">", "|", ">-", "|-", ""):
                in_desc = True
            else:
                desc_parts.append(val.strip("'\""))
                in_desc = False
            continue
        if in_desc:
            if line.startswith((" ", "\t")):
                desc_parts.append(line.strip())
            elif line.strip():
                in_desc = False
    return name, " ".join(desc_parts).strip()


def check_persona_config(filename: str, required_roots: list[str], forbid_array: bool) -> None:
    path = REPO / "persona" / filename
    if not path.is_file():
        err(f"missing persona config: {path}")
        return
    text = read_text(path)
    if forbid_array and re.search(r'"skills"\s*:\s*\[', text):
        err(f"{filename}: legacy skills array found; use skills.paths")
    if not re.search(r'"skills"\s*:\s*\{', text):
        err(f"{filename}: skills is not an object with paths")
        return
    for root in required_roots:
        if root not in text:
            err(f"{filename}: skills.paths is missing {root}")
    if "/.opencode/skills\"" in text:
        err(f"{filename}: points at auto-discovered .opencode/skills; use skills-hacker")


def check_shelf(name: str, root: Path) -> dict[str, Path]:
    skills = skill_dirs(root)
    if not skills:
        err(f"{name}: shelf has no <id>/SKILL.md entries at {root}")
        return skills
    ids = set(skills)
    dupes: dict[str, list[str]] = {}
    for sid, md in skills.items():
        fm = frontmatter(md)
        if fm is None:
            err(f"{name}/{sid}: missing frontmatter")
            continue
        skill_name, desc = fm
        if not skill_name:
            err(f"{name}/{sid}: missing name")
        elif skill_name != sid:
            err(f"{name}/{sid}: name '{skill_name}' does not match directory")
        if not desc:
            err(f"{name}/{sid}: missing description")
        elif not (30 <= len(desc) <= 320):
            err(f"{name}/{sid}: description length {len(desc)} outside 30..320")
        norm = re.sub(r"\s+", " ", desc).strip().lower()
        if norm:
            dupes.setdefault(norm, []).append(sid)
    for desc, who in dupes.items():
        if len(who) > 1:
            err(f"{name}: duplicate description shared by {', '.join(who)}")
    note(f"{name}: {len(skills)} skills")
    return skills


def main() -> int:
    # 1. Auto-discovery shelf must not exist: it is what leaked attack skills into
    #    the default persona and blocked the second persona.
    if (OPENCODE / "skills").exists():
        err(".opencode/skills exists; the hacker shelf must be .opencode/skills-hacker")
    if (REPO / "skills").exists():
        err("repo-root skills/ exists; it duplicates the shelves and must stay archived")

    # 2. Persona configs.
    check_persona_config("opencode.hacker.jsonc", ["skills-hacker", "skills-ops-core"], False)
    check_persona_config("opencode.vpn.jsonc", ["skills-vpn", "skills-ops-core"], True)
    check_persona_config("opencode.default.jsonc", ["default-persona-skills"], False)

    # 3. Shelves and duplicates.
    core = check_shelf("ops-core", OPENCODE / "skills-ops-core")
    hacker = check_shelf("hacker", OPENCODE / "skills-hacker")
    vpn = check_shelf("vpn", OPENCODE / "skills-vpn")
    for sid in sorted(set(core) & set(hacker)):
        err(f"skill '{sid}' is in both ops-core and hacker")
    for sid in sorted(set(core) & set(vpn)):
        err(f"skill '{sid}' is in both ops-core and vpn")

    # 4. VPN merges preserved as references.
    for rel in (
        "vpn-setup/references/wireguard.md",
        "vpn-setup/references/homelab-wireguard.md",
        "vpn-setup/references/vpn-legacy.md",
        "3x-ui-setup/references/x-ui-deploy.md",
    ):
        if not (OPENCODE / "skills-vpn" / rel).is_file():
            err(f"vpn merge reference missing: {rel}")

    # 4b. Mobile APK skills registered in the VPN shelf (GitHub OSINT 2026-12-22).
    for sid in ("mobile-ui-ux", "mobile-frontend", "mobile-backend"):
        if sid not in vpn:
            err(f"vpn shelf missing mobile skill: {sid}")
    for rel in (
        "mobile-ui-ux/SKILL.md",
        "mobile-ui-ux/references/mobile-design-laws.md",
        "mobile-ui-ux/references/m3-expressive.md",
        "mobile-ui-ux/references/stacks/jetpack-compose.csv",
        "mobile-ui-ux/references/stacks/react-native.csv",
        "mobile-ui-ux/references/stacks/flutter.csv",
        "mobile-ui-ux/references/SOURCES.md",
        "mobile-frontend/SKILL.md",
        "mobile-frontend/references/android-compose-playbook.md",
        "mobile-frontend/references/termux-apk-build.md",
        "mobile-frontend/references/cross-platform.md",
        "mobile-frontend/references/SOURCES.md",
        "mobile-backend/SKILL.md",
        "mobile-backend/references/mobile-api-contract.md",
        "mobile-backend/references/firebase.md",
        "mobile-backend/references/supabase.md",
        "mobile-backend/references/android-networking-data.md",
        "mobile-backend/references/SOURCES.md",
    ):
        if not (OPENCODE / "skills-vpn" / rel).is_file():
            err(f"vpn mobile skill file missing: {rel}")

    # 5. Default shelf aliases removed (generated shelf, check only if present).
    aliases = [
        "code-review-playbook", "debugging-playbook", "refactoring-legacy-code",
        "impeccable", "ui-styling", "design", "design-system",
        "react-nextjs-patterns", "typescript-senior", "backend-api-design",
    ]
    if DEFAULT_SHELF.is_dir():
        for alias in aliases:
            if (DEFAULT_SHELF / alias).exists():
                err(f"default shelf still has alias skill: {alias}")

    # 6. Launcher must not park/redirect the shelf anymore.
    sh = read_text(REPO / "opencode.sh")
    if re.search(r'mv[^\n]*\.opencode/skills"\s+"[^\n]*skills-disabled', sh):
        err("opencode.sh still parks the shelf as skills-disabled")
    if "move it to .opencode/skills-disabled" in sh:
        err("opencode.sh still fails closed on .opencode/skills")
    if re.search(r'link_skill_tree[^\n]*vpn-persona-skills', sh):
        err("opencode.sh still rebuilds the vpn-persona-skills symlink shelf")
    if sh.find("mv -f \"$TMP\" \"$LIVE_CONFIG\"") < sh.find("# --- Dry run"):
        err("opencode.sh dry-run still writes the live config")

    for line in NOTES:
        print(f"note: {line}")
    if ERRORS:
        for line in ERRORS:
            print(f"FAIL: {line}")
        print(f"{len(ERRORS)} layout violation(s)")
        return 1
    print("OK: persona skill layout is consistent")
    return 0


if __name__ == "__main__":
    sys.exit(main())
