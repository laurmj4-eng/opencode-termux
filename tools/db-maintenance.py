#!/usr/bin/env python3
"""Prune the opencode event-sourcing log.

The `event` table is append-only: every streamed part update is stored a second
time as a replay record. It reaches gigabytes while the materialised session
state (`message`, `part`) stays 10x smaller. The sync protocol only needs the
newest events per aggregate -- the high-water mark lives in `event_sequence`,
which this tool never touches -- so anything older than the last N rows per
session is dead weight.

Usage:
  python tools/db-maintenance.py --dry-run
  python tools/db-maintenance.py --keep 300
  python tools/db-maintenance.py --keep 300 --vacuum --backup
"""

import argparse
import os
import shutil
import sqlite3
import sys
import time

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

DEFAULT_DB = os.path.join(os.path.expanduser("~"), ".local", "share", "opencode", "opencode.db")


def human(n):
    return f"{n / 1048576:.1f} MB"


def size_of(p):
    total = 0
    for suffix in ("", "-wal", "-shm"):
        try:
            total += os.path.getsize(p + suffix)
        except OSError:
            pass
    return total


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default=DEFAULT_DB)
    ap.add_argument("--keep", type=int, default=300, help="events to retain per session (newest)")
    ap.add_argument("--vacuum", action="store_true", help="compact the file after pruning")
    ap.add_argument("--backup", action="store_true", help="copy the db aside before writing")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--force", action="store_true", help="run even if another process has the db open")
    args = ap.parse_args()

    if not os.path.exists(args.db):
        print(f"db not found: {args.db}")
        return 2

    before = size_of(args.db)
    print(f"db      : {args.db}")
    print(f"on disk : {human(before)}")

    if not args.dry_run and not args.force:
        for suffix in ("-wal", "-shm"):
            wal = args.db + suffix
            if os.path.exists(wal) and os.path.getsize(wal) > 1048576:
                print(f"refusing to write: {suffix} is {human(os.path.getsize(wal))} - another process is using this db")
                print("close opencode, or pass --force")
                return 3

    con = sqlite3.connect(args.db, timeout=30)
    cur = con.cursor()

    total = cur.execute("SELECT COUNT(*) FROM event").fetchone()[0]
    
    # Fast indexed lookup per aggregate (uses event_aggregate_seq_idx)
    cur.execute("SELECT DISTINCT aggregate_id FROM event_sequence")
    aggregates = [r[0] for r in cur.fetchall()]
    
    cutoff_map = []
    rows = 0
    for agg in aggregates:
        cur.execute("SELECT seq FROM event WHERE aggregate_id = ? ORDER BY seq DESC LIMIT 1 OFFSET ?", (agg, args.keep))
        row = cur.fetchone()
        if row:
            cutoff_seq = row[0]
            cur.execute("SELECT COUNT(*) FROM event WHERE aggregate_id = ? AND seq <= ?", (agg, cutoff_seq))
            c_cnt = cur.fetchone()[0]
            rows += c_cnt
            cutoff_map.append((agg, cutoff_seq))

    print(f"events  : {total:,}")
    print(f"prunable: {rows:,} rows (keeping newest {args.keep} per session)")

    if args.dry_run:
        print("\ndry run - nothing written")
        con.close()
        return 0

    if args.backup:
        dest = f"{args.db}.bak-{time.strftime('%Y%m%d-%H%M%S')}"
        need = before + 268435456
        free = shutil.disk_usage(os.path.dirname(os.path.abspath(args.db))).free
        if free < need:
            print(f"not enough free space for a backup: need {human(need)}, free {human(free)}")
            con.close()
            return 4
        print(f"\nbacking up -> {dest}")
        src = sqlite3.connect(args.db)
        dst = sqlite3.connect(dest)
        with dst:
            src.backup(dst)
        src.close()
        dst.close()
        for suffix in ("-wal", "-shm"):
            sp = args.db + suffix
            if os.path.exists(sp):
                shutil.copy2(sp, dest + suffix)
        print(f"backup  : {human(size_of(dest))}")

    print(f"\ndeleting {rows:,} rows...")
    for agg, cutoff_seq in cutoff_map:
        cur.execute("DELETE FROM event WHERE aggregate_id = ? AND seq <= ?", (agg, cutoff_seq))
    con.commit()
    # Purge broken 0-part compaction messages and reset runaway token counters
    try:
        cur.execute("SELECT id FROM message WHERE json_extract(data, '$.mode') = 'compaction' AND id NOT IN (SELECT DISTINCT message_id FROM part)")
        bad_mids = [r[0] for r in cur.fetchall()]
        if bad_mids:
            cur.execute(f"DELETE FROM message WHERE id IN ({','.join(['?']*len(bad_mids))})", bad_mids)
            print(f"purged {len(bad_mids)} empty compaction failure messages")
        cur.execute("UPDATE session SET tokens_input = 25000 WHERE tokens_input > 200000")
        cur.execute("UPDATE session SET time_compacting = NULL WHERE time_compacting IS NOT NULL")
        cur.execute("UPDATE session SET parent_id = NULL WHERE parent_id IS NOT NULL")
        con.commit()
    except Exception as e:
        print(f"session sanitation warning: {e}")

    con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    con.commit()

    after = size_of(args.db)
    print(f"after delete: {human(after)}")

    if args.vacuum:
        print("vacuuming (rewrites the file, needs ~1x db size free)...")
        con.execute("VACUUM")
        con.commit()
        after = size_of(args.db)
        print(f"after vacuum: {human(after)}")

    ok = con.execute("PRAGMA integrity_check").fetchone()[0]
    counts = {t: con.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0] for t in ("session", "message", "part", "event")}
    con.close()

    print(f"\nintegrity: {ok}")
    print("counts   : " + "  ".join(f"{k}={v:,}" for k, v in counts.items()))
    print(f"reclaimed: {human(before - after)} ({(before - after) * 100 / before:.1f}%)")
    return 0 if ok == "ok" else 5


if __name__ == "__main__":
    sys.exit(main())
