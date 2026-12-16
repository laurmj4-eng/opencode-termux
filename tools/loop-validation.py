"""Report whether the anti-loop detector has fired, and which version fired.

Run after a fresh opencode launch. Reads opencode.db read-only.
  python tools\\loop-validation.py            # last 7 days
  python tools\\loop-validation.py --all      # everything
  python tools\\loop-validation.py --session ses_xxx
"""

import os
import sqlite3
import sys
import json
import datetime

DB = os.path.join(os.path.expanduser("~"), ".local", "share", "opencode", "opencode.db")

NEW_TEXT = "Signature repeated"
OLD_TEXT = "Same command executed 3x in a row"


def main() -> int:
    if not os.path.exists(DB):
        print(f"DB not found: {DB}")
        return 2

    args = sys.argv[1:]
    session_filter = None
    if "--session" in args:
        i = args.index("--session")
        if i + 1 < len(args):
            session_filter = args[i + 1]

    con = sqlite3.connect(f"file:{DB}?mode=ro", uri=True)
    cur = con.cursor()

    q = (
        "SELECT session_id, time_created, json_extract(data,'$.state.output') AS out "
        "FROM part "
        "WHERE json_extract(data,'$.type')='tool' "
        "AND json_extract(data,'$.state.output') LIKE '%[SYSTEM] [LOOP-DETECTED]%' "
    )
    params = []
    if session_filter:
        q += "AND session_id = ? "
        params.append(session_filter)
    q += "ORDER BY time_created DESC LIMIT 200"

    rows = cur.execute(q, params).fetchall()

    if not rows:
        print("No [LOOP-DETECTED] injections recorded.")
        print("Either no loop occurred, or the detector never ran in a session that looped.")
        return 1

    new_hits = 0
    old_hits = 0
    print(f"{'session':<34} {'when':<20} {'ver':<4} version")
    print("-" * 92)

    for sid, ts, out in rows:
        blob = out or ""
        if NEW_TEXT in blob:
            ver = "new"
            new_hits += 1
        elif OLD_TEXT in blob:
            ver = "OLD"
            old_hits += 1
        else:
            ver = "?"
        when = datetime.datetime.fromtimestamp(ts / 1000).strftime("%Y-%m-%d %H:%M:%S")
        print(f"{sid:<34} {when:<20} {ver:<4}")

    print("-" * 92)
    print(f"new-version hits: {new_hits}   old-version hits: {old_hits}")

    if new_hits and not old_hits:
        print("VERDICT: fixed detector is live and firing.")
        return 0
    if old_hits and not new_hits:
        print("VERDICT: stale detector still loaded - restart opencode before trusting a run.")
        return 1
    if new_hits and old_hits:
        print("VERDICT: mixed - some sessions ran the old plugin, some the new one.")
        return 0
    print("VERDICT: injection text not recognised.")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
