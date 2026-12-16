// fleet-telemetry (V2) - emits canonical telemetry.event JSONL records.
//
// OpenCode 2 does not run V1 plugins, so this adapter drives the V1 emitter
// (core.js, copied from plugin/fleet-telemetry.js at deploy time) through the
// V2 hook surface:
//
//   V2 tool.hook("execute.before")  -> V1 tool.execute.before
//   V2 tool.hook("execute.after")   -> V1 tool.execute.after
//   V2 event session.execution.*    -> V1 event session.idle
//
// Records go to ${FLEET_TELEMETRY_DIR:-piso-evidence/fleet}/telemetry.jsonl.
// Hard no-op unless CYBERSTRIKE_PERSONA is default, hacker, or vpn; core.js
// enforces that and every hook is wrapped so telemetry can never throw into
// the host.

import { readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"

import { Plugin } from "@opencode/plugin"

function readRuntime(): Record<string, any> {
  try {
    const here = dirname(fileURLToPath(import.meta.url))
    const file = join(here, "..", "..", "cyberstrike-runtime.json")
    return JSON.parse(readFileSync(file, "utf8"))
  } catch {
    return {}
  }
}

function applyRuntime() {
  const runtime = readRuntime()
  if (runtime.persona) process.env.CYBERSTRIKE_PERSONA = String(runtime.persona)
  if (runtime.repoRoot && !process.env.FLEET_TELEMETRY_DIR) {
    process.env.FLEET_TELEMETRY_DIR = join(String(runtime.repoRoot), "piso-evidence", "fleet")
  }
}

const TERMINAL_EVENTS = [
  "session.idle",
  "session.execution.succeeded",
  "session.execution.failed",
  "session.execution.interrupted",
] as const

export default Plugin.define({
  id: "cyberstrike.fleet-telemetry",
  async setup(ctx) {
    let hooks: any
    try {
      applyRuntime()
      const core = ((await import("./core.js")) as any).default
      hooks = await core()
    } catch (err) {
      console.warn(`[fleet-telemetry] core init failed: ${(err as Error)?.message || err}`)
      return
    }
    if (!hooks || typeof hooks["tool.execute.before"] !== "function") return

    await ctx.tool.hook("execute.before", async (event: any) => {
      try {
        await hooks["tool.execute.before"](
          {
            tool: event?.tool,
            sessionID: event?.sessionID ?? "unknown",
            callID: event?.id ?? null,
          },
          { args: event?.input ?? {} },
        )
      } catch {}
    })

    await ctx.tool.hook("execute.after", async (event: any) => {
      try {
        await hooks["tool.execute.after"](
          {
            tool: event?.tool,
            sessionID: event?.sessionID ?? "unknown",
            callID: event?.id ?? null,
            args: event?.input ?? {},
          },
          {
            metadata: {
              error: event?.status === "error" ? event?.error ?? true : undefined,
            },
          },
        )
      } catch {}
    })

    const controller = new AbortController()
    const seen = new Set<string>()
    void (async () => {
      // OpenCode 2.3.2 drops the `signal` option in event.subscribe, so the
      // stream must be stopped locally. Race each next() against the abort
      // signal and close the iterator on cleanup.
      const iterator = (ctx.event.subscribe({
        types: TERMINAL_EVENTS as any,
        signal: controller.signal,
      }) as AsyncIterable<any>)[Symbol.asyncIterator]()
      try {
        while (!controller.signal.aborted) {
          const result = await new Promise<IteratorResult<any>>((resolve, reject) => {
            const onAbort = () => resolve({ done: true, value: undefined })
            controller.signal.addEventListener("abort", onAbort, { once: true })
            iterator.next().then(
              (value) => {
                controller.signal.removeEventListener("abort", onAbort)
                resolve(value)
              },
              (error) => {
                controller.signal.removeEventListener("abort", onAbort)
                reject(error)
              },
            )
          })
          if (result.done || controller.signal.aborted) break
          const event = result.value
          const id = String((event as any)?.id ?? "")
          if (id) {
            if (seen.has(id)) continue
            seen.add(id)
            if (seen.size > 500) {
              const first = seen.values().next()
              if (!first.done) seen.delete(first.value)
            }
          }
          const sessionID = (event as any)?.data?.sessionID ?? (event as any)?.properties?.sessionID
          if (!sessionID) continue
          await hooks.event({ event: { type: "session.idle", properties: { sessionID } } })
        }
      } catch (err) {
        if ((err as Error)?.name !== "AbortError") {
          console.warn(`[fleet-telemetry] event stream: ${(err as Error)?.message || err}`)
        }
      } finally {
        try {
          void Promise.resolve(iterator.return?.()).catch(() => {})
        } catch {}
      }
    })()

    return () => controller.abort()
  },
})
