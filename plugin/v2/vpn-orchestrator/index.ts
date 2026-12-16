// V2 port of plugin/vpn-orchestrator.js for OpenCode 2.x.
//
// OpenCode 2 does not run V1 plugin implementations. This adapter keeps the
// battle-tested V1 state machine (core.js, copied from
// plugin/vpn-orchestrator.js at deploy time) and translates V2 hook events
// into the shapes that core expects:
//
//   V2 session.hook("prompt")        -> V1 chat.message
//   V2 session.hook("context")       -> V1 experimental.chat.system.transform
//   V2 tool.hook("execute.before")   -> V1 tool.execute.before
//   V2 event session.execution.*     -> V1 event session.idle
//
// Deployed by opencode.sh to ~/.config/opencode/plugins/vpn-orchestrator/
// with CYBERSTRIKE_REPO_ROOT pointing at the checkout, so state and logs stay
// in the repo (.opencode/state/dispatch-gate-vpn, .opencode/logs).
//
// Active only when CYBERSTRIKE_PERSONA=vpn and CYBERSTRIKE_DISPATCH_GATE is
// not off; core.js enforces both.

import { readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"

import { Plugin } from "@opencode/plugin"

let core: any

function readRuntime(): Record<string, any> {
  try {
    const here = dirname(fileURLToPath(import.meta.url))
    const file = join(here, "..", "..", "cyberstrike-runtime.json")
    return JSON.parse(readFileSync(file, "utf8"))
  } catch {
    return {}
  }
}

function applyRuntime(): Record<string, any> {
  const runtime = readRuntime()
  if (runtime.persona) process.env.CYBERSTRIKE_PERSONA = String(runtime.persona)
  if (runtime.repoRoot) {
    process.env.CYBERSTRIKE_REPO_ROOT = String(runtime.repoRoot)
    if (!process.env.FLEET_TELEMETRY_DIR) {
      process.env.FLEET_TELEMETRY_DIR = join(String(runtime.repoRoot), "piso-evidence", "fleet")
    }
  }
  return runtime
}

const TERMINAL_EVENTS = [
  "session.idle",
  "session.execution.succeeded",
  "session.execution.failed",
  "session.execution.interrupted",
] as const

function textOfContent(content: unknown): Array<{ type: string; text?: string }> {
  if (!Array.isArray(content)) return []
  return content
    .filter((part) => part && typeof part === "object")
    .map((part: any) => (part.type === "text" ? { type: "text", text: String(part.text ?? "") } : { ...part }))
}

function toV1Message(message: any) {
  return {
    info: {
      id: message?.id,
      role: message?.role,
      agent: message?.agent,
    },
    parts: textOfContent(message?.content),
  }
}

function toV1Messages(messages: readonly any[]) {
  return (messages ?? []).map(toV1Message)
}

function makeClient(ctx: any) {
  return {
    session: {
      messages: async ({ path }: any) => {
        const list = await ctx.session.context({ sessionID: path?.id })
        return { data: toV1Messages(list) }
      },
      prompt: async ({ path, body }: any) => {
        const parts = body?.parts ?? []
        const text = parts
          .map((part: any) => String(part?.text ?? ""))
          .filter(Boolean)
          .join("\n")
        if (!text) return
        // Auto-continues (idle gate + native step cap) are marked synthetic and
        // must bypass the V2 prompt hook so they cannot re-trigger admission.
        if (parts.some((part: any) => part?.synthetic === true)) {
          await ctx.session.synthetic({ sessionID: path?.id, text })
          return
        }
        const input: any = { sessionID: path?.id, text }
        if (body?.agent) input.agent = body.agent
        await ctx.session.prompt(input)
      },
    },
  }
}

export default Plugin.define({
  id: "cyberstrike.vpn-orchestrator",
  async setup(ctx) {
    let hooks: any
    try {
      applyRuntime()
      core = ((await import("./core.js")) as any).default
      hooks = await core({ client: makeClient(ctx) })
    } catch (err) {
      console.warn(`[vpn-orchestrator] core init failed: ${(err as Error)?.message || err}`)
      return
    }
    if (!hooks || typeof hooks["chat.message"] !== "function") return

    await ctx.session.hook("prompt", async (event: any) => {
      try {
        const sessionID = event?.sessionID
        if (!sessionID) return
        const text = String(event?.prompt?.text ?? "")
        if (!text.trim()) return

        let agent = String(event?.agent ?? "")
        if (!agent) {
          try {
            const session = await ctx.session.get({ sessionID })
            agent = String((session as any)?.agent ?? "")
          } catch {}
        }
        if (!agent) return

        await hooks["chat.message"](
          { sessionID, agent },
          {
            parts: [{ type: "text", text }],
            message: { role: "user", synthetic: false },
          },
        )
      } catch (err) {
        console.warn(`[vpn-orchestrator] prompt hook: ${(err as Error)?.message || err}`)
      }
    })

    await ctx.session.hook("context", async (event: any) => {
      try {
        const sessionID = event?.sessionID
        if (!sessionID) return
        const agent = String(event?.agent ?? "")
        if (agent) await hooks["chat.params"]({ sessionID, agent })

        const strings = (event.system ?? [])
          .filter((part: any) => part?.type === "text")
          .map((part: any) => String(part.text ?? ""))
        const out = { system: strings }
        await hooks["experimental.chat.system.transform"]({ sessionID, agent }, out)

        const gateText = [...(out.system ?? [])]
          .reverse()
          .find((line: string) => typeof line === "string" && line.includes(core.GATE_MARKER))
        if (!gateText) return

        const kept = (event.system ?? []).filter(
          (part: any) => !(part?.type === "text" && String(part.text ?? "").includes(core.GATE_MARKER)),
        )
        kept.push({ type: "text", text: gateText })
        event.system.splice(0, event.system.length, ...kept)
      } catch (err) {
        console.warn(`[vpn-orchestrator] context hook: ${(err as Error)?.message || err}`)
      }
    })

    await ctx.tool.hook("execute.before", async (event: any) => {
      try {
        const sessionID = event?.sessionID
        if (!sessionID) return
        const args = event?.input
        if (!args || typeof args !== "object") return
        await hooks["tool.execute.before"](
          { tool: event?.tool, sessionID, agent: event?.agent },
          { args },
        )
      } catch (err: any) {
        if (err?.__vpnGate) throw err
        console.warn(`[vpn-orchestrator] tool hook: ${err?.message || err}`)
      }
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
          console.warn(`[vpn-orchestrator] event stream: ${(err as Error)?.message || err}`)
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
