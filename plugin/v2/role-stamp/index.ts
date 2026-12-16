// role-stamp (V2) - stamps CyberStrike request-role headers on every model call.
//
// OpenCode 2 does not run V1 plugins, so this is the V2 port of
// plugin/role-stamp.js (kept for Windows/V1). It registers
// session.hook("http.request") and mutates the outgoing request headers:
//
//   x-cyberstrike-role:    boss | worker
//   x-cyberstrike-agent:   agent name
//   x-cyberstrike-persona: hacker | default | vpn
//
// The dashboard treats x-cyberstrike-role as authoritative, so the three
// declared persona bosses get boss-only limit recovery while every other agent
// (built-ins and subagents, including unknown names) is fail-closed to worker.
//
// Hard no-op unless CYBERSTRIKE_PERSONA is default, hacker, or vpn. Never throws.
// Debug: CYBERSTRIKE_ROLE_DEBUG=1 appends one line per stamped request to
// $CYBERSTRIKE_REPO_ROOT/.opencode/logs/role-stamp.log.

import { appendFileSync, mkdirSync, readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"

import { Plugin } from "@opencode/plugin"

const ENV_PERSONA = (process.env.CYBERSTRIKE_PERSONA || "").trim().toLowerCase()
const ENV_DEBUG = process.env.CYBERSTRIKE_ROLE_DEBUG === "1"
const BOSSES = new Set(["web-lead", "hacker", "vpn-lead"])

function readRuntime(): Record<string, any> {
  try {
    const here = dirname(fileURLToPath(import.meta.url))
    const file = join(here, "..", "..", "cyberstrike-runtime.json")
    return JSON.parse(readFileSync(file, "utf8"))
  } catch {
    return {}
  }
}

function roleFor(agent: string) {
  return BOSSES.has(String(agent || "").trim().toLowerCase()) ? "boss" : "worker"
}

function debugLog(root: string, enabled: boolean, fields: Record<string, unknown>) {
  if (!enabled) return
  try {
    const file = join(root, ".opencode", "logs", "role-stamp.log")
    mkdirSync(dirname(file), { recursive: true })
    appendFileSync(file, `${JSON.stringify({ ts: new Date().toISOString(), ...fields })}\n`)
  } catch {}
}

export default Plugin.define({
  id: "cyberstrike.role-stamp",
  async setup(ctx) {
    const runtime = readRuntime()
    const persona = String(runtime.persona || ENV_PERSONA).trim().toLowerCase()
    const active = persona === "default" || persona === "hacker" || persona === "vpn"
    if (!active) return

    const debug = runtime.roleDebug === true || ENV_DEBUG
    const root = String(runtime.repoRoot || process.env.CYBERSTRIKE_REPO_ROOT || process.cwd())

    await ctx.session.hook("http.request", (event: any) => {
      try {
        const headers = event?.request?.headers
        if (!headers || typeof headers.set !== "function") return
        const agent = String(event?.agent || "").trim()
        const role = roleFor(agent)
        headers.set("x-cyberstrike-role", role)
        headers.set("x-cyberstrike-agent", agent || "unknown")
        headers.set("x-cyberstrike-persona", persona || "unknown")
        debugLog(root, debug, {
          sessionID: event?.sessionID,
          agent,
          role,
          persona,
          kind: event?.kind,
        })
      } catch {}
    })
  },
})
