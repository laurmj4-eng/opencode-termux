import sqlite3
import os
import sys
import json
import argparse

def prune_session_parts(c, sid, keep_tail=10):
    msgs = [r[0] for r in c.execute("SELECT id FROM message WHERE session_id = ? ORDER BY time_created ASC", (sid,)).fetchall()]
    if len(msgs) <= keep_tail:
        return 0
    old_msg_ids = set(msgs[:-keep_tail])
    parts = c.execute(f"SELECT id, data FROM part WHERE message_id IN ({','.join(['?']*len(old_msg_ids))})", list(old_msg_ids)).fetchall()
    
    pruned_count = 0
    for pid, pdata_raw in parts:
        try:
            pdata = json.loads(pdata_raw)
        except Exception:
            continue
        ptype = pdata.get('type')
        mod = False
        if ptype == 'tool' and 'state' in pdata and isinstance(pdata['state'], dict):
            st = pdata['state']
            if 'output' in st and isinstance(st['output'], str) and len(st['output']) > 300:
                st['output'] = st['output'][:200] + "\n...[truncated historical tool output]..."
                mod = True
            if 'metadata' in st and len(str(st['metadata'])) > 100:
                st['metadata'] = {}
                mod = True
        elif ptype == 'reasoning' and 'text' in pdata and isinstance(pdata['text'], str) and len(pdata['text']) > 300:
            pdata['text'] = pdata['text'][:200] + "\n...[truncated historical reasoning]..."
            mod = True
        elif ptype == 'text' and 'text' in pdata and isinstance(pdata['text'], str) and len(pdata['text']) > 1500:
            pdata['text'] = pdata['text'][:600] + "\n...[truncated historical response]..."
            mod = True
            
        if mod:
            c.execute("UPDATE part SET data = ? WHERE id = ?", (json.dumps(pdata), pid))
            pruned_count += 1
            
    return pruned_count

def main():
    ap = argparse.ArgumentParser(description="Repair OpenCode sessions stuck in compaction or token traps.")
    ap.add_argument("--title", default=None, help="Match session by title substring")
    ap.add_argument("--sid", default=None, help="Match session by ID")
    ap.add_argument("--all", action="store_true", help="Reset all bloated sessions (>200k tokens)")
    ap.add_argument("--prune", action="store_true", help="Prune historical tool output parts in bloated sessions")
    args = ap.parse_args()

    db_path = os.path.expanduser('~/.local/share/opencode/opencode.db')
    if not os.path.exists(db_path):
        print(f"opencode.db not found at {db_path}")
        return 1

    conn = sqlite3.connect(db_path)
    c = conn.cursor()

    # 1. Purge dangling compaction trigger parts (causes infinite compaction loop)
    dangling_parts = [r[0] for r in c.execute("SELECT id FROM part WHERE json_extract(data, '$.type') = 'compaction'").fetchall()]
    if dangling_parts:
        c.execute(f"DELETE FROM part WHERE id IN ({','.join(['?']*len(dangling_parts))})", dangling_parts)
        print(f"Purged {len(dangling_parts)} dangling compaction trigger parts.")

    # 2. Purge empty 0-part compaction failure messages
    empty_compaction = [r[0] for r in c.execute(
        "SELECT id FROM message WHERE id NOT IN (SELECT DISTINCT message_id FROM part)"
    ).fetchall()]
    
    if empty_compaction:
        placeholders = ','.join(['?'] * len(empty_compaction))
        c.execute(f"DELETE FROM message WHERE id IN ({placeholders})", empty_compaction)
        print(f"Purged {len(empty_compaction)} broken/empty messages.")
    else:
        print("No broken/empty messages found.")

    # 3. Reset runaway tokens_input & optional prune
    target_sessions = []
    if args.sid:
        target_sessions = [args.sid]
    elif args.title:
        target_sessions = [r[0] for r in c.execute("SELECT id FROM session WHERE title LIKE ?", (f"%{args.title}%",)).fetchall()]
    elif args.all or (not args.title and not args.sid):
        target_sessions = [r[0] for r in c.execute("SELECT id FROM session WHERE tokens_input > 100000").fetchall()]

    for sid in target_sessions:
        c.execute("UPDATE session SET tokens_input = 12000, time_compacting = NULL WHERE id = ?", (sid,))
        prune_count = prune_session_parts(c, sid)
        print(f"Session {sid}: reset tokens to 12k, pruned {prune_count} oversized historical parts.")

    # 3b. Unlink shared/parent sessions so each session compacts independently without gathering old history
    unlinked = c.execute("UPDATE session SET parent_id = NULL WHERE parent_id IS NOT NULL").rowcount
    if unlinked:
        print(f"Unlinked {unlinked} child sessions from shared parents for isolated unique-session compaction.")

    c.execute("UPDATE session SET time_compacting = NULL WHERE time_compacting IS NOT NULL")

    conn.commit()
    conn.close()

    # 4. Clean compaction-state.json
    state_path = os.path.join(r'C:\xampp\htdocs\opencode-cli\.opencode', 'compaction-state.json')
    if os.path.exists(state_path):
        try:
            with open(state_path, 'w', encoding='utf-8') as f:
                f.write('{}\n')
            print("Cleared compaction-state.json.")
        except Exception as e:
            print(f"Warning clearing compaction-state.json: {e}")

    return 0

if __name__ == '__main__':
    sys.exit(main())
