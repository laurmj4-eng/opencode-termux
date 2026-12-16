// role-stamp.js - stamps CyberStrike request-role headers on every chat call.
//
// Registered by persona/opencode.default.jsonc, persona/opencode.hacker.jsonc,
// and persona/opencode.vpn.jsonc via absolute repo path; opencode.ps1 copies the
// overlay verbatim, and the other plugins already load the same way. Hard no-op
// unless CYBERSTRIKE_PERSONA is default, hacker, or vpn.
//
// The dashboard treats x-cyberstrike-role as authoritative, so the three declared
// persona bosses get boss-only limit recovery while every other agent is
// fail-closed to worker. Never throws.

const PERSONA = (process.env.CYBERSTRIKE_PERSONA || "").trim().toLowerCase()
const ACTIVE = PERSONA === "default" || PERSONA === "hacker" || PERSONA === "vpn"

// Only the declared persona commanders are bosses. Built-ins and every
// subagent (including unknown names) are workers: no shared key/WARP recovery.
const BOSSES = new Set(["web-lead", "hacker", "vpn-lead"])

function roleFor(agent) {
  const name = String(agent || "").trim().toLowerCase()
  return BOSSES.has(name) ? "boss" : "worker"
}

export default async function roleStamp() {
  if (!ACTIVE) return {}
  return {
    "chat.headers": async (input, output) => {
      try {
        if (!output || typeof output !== "object" || !output.headers) return
        const agent = String(input?.agent || "").trim()
        output.headers["x-cyberstrike-role"] = roleFor(agent)
        output.headers["x-cyberstrike-agent"] = agent || "unknown"
        output.headers["x-cyberstrike-persona"] = PERSONA || "unknown"
      } catch {}
    },
  }
}
