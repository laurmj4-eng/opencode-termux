import { mkdtemp, writeFile } from "fs/promises"
import { tmpdir } from "os"
import { join } from "path"
import { readFleetState } from "../src/fleet-state"

let failures = 0
function check(cond: unknown, label: string, detail?: unknown) {
  if (cond) {
    console.log(`PASS ${label}`)
  } else {
    failures += 1
    console.error(`FAIL ${label}`, detail ?? "")
  }
}

// Fresh temp dir with one job.created + one job.done event.
const dir = await mkdtemp(join(tmpdir(), "oc-fleet-state-"))
const ts = new Date().toISOString()
const ts2 = new Date(Date.now() + 1000).toISOString()
const events = [
  { ts, event: "job.created", event_id: "e1", job_id: "evt-job" },
  { ts: ts2, event: "job.done", event_id: "e2", job_id: "evt-job" },
]
await writeFile(join(dir, "events.jsonl"), events.map((e) => JSON.stringify(e)).join("\n") + "\n")

// Legacy artifacts.
await writeFile(join(dir, "legacy.meta.json"), JSON.stringify({}))
const progress = `QUEUED\nSTEP 1 ${ts2} cmd\nDONE ${ts2}\n`
await writeFile(join(dir, "legacy.progress"), progress)

const r1 = await readFleetState(dir)
check(r1.ok === true, "readFleetState(tempDir) ok", r1)
if (r1.ok) {
  const jobs = (r1.state as any)?.jobs ?? {}
  const evt = jobs["evt-job"]
  check(!!evt, "event job present", jobs)
  check(evt?.status === "done", "event job status done", evt?.status)
  check(evt?.terminal === true, "event job terminal", evt?.terminal)
  const leg = jobs["legacy"]
  check(!!leg, "legacy job present", jobs)
  check(leg?.status === "done", "legacy job status done", leg?.status)
  check(leg?.terminal === true, "legacy job terminal", leg?.terminal)
  check(leg?.source === "legacy", "legacy job source=legacy", leg?.source)
}

// Nonexistent dir: expect ok=true with zero jobs (documented choice).
const missing = join(tmpdir(), "oc-fleet-state-missing-" + Date.now())
const r2 = await readFleetState(missing)
check(r2.ok === true, "readFleetState(nonexistent) ok", r2)
if (r2.ok) {
  const jobs = (r2.state as any)?.jobs ?? {}
  check(Object.keys(jobs).length === 0, "nonexistent dir zero jobs", jobs)
}

console.log(failures === 0 ? "RESULT PASS failures=0" : `RESULT FAIL failures=${failures}`)
process.exit(failures === 0 ? 0 : 1)
