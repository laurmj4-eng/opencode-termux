// Pure request-role policy for the shared dashboard proxy.
//
// Boss limit recovery is reserved for primary agents. Workers and auxiliary
// endpoints (jev / systemone) must pass 429/5xx/dead-key responses straight
// through: a worker limit must not move the active API key, and a
// decision-model call must never consume recovery.

export type RecoveryRole = "boss" | "worker" | "aux" | "unknown"
export type FailoverMode = "all" | "boss" | "off"

export interface RecoveryPolicyConfig {
  bossModels: string[]
  auxModels: string[]
}

export interface RequestClassification {
  role: RecoveryRole
  reason: string
  persona: string | null
  agent: string | null
}

export function normalizeModel(model: string): string {
  const value = String(model || "").toLowerCase().trim()
  const slash = value.indexOf("/")
  return slash >= 0 ? value.slice(slash + 1) : value
}

function bodyModel(bodyText: string | null): string {
  if (!bodyText) return ""
  try {
    const body = JSON.parse(bodyText) as { model?: unknown }
    return normalizeModel(String(body?.model || ""))
  } catch {
    return ""
  }
}

function isAuxPath(subPath: string): boolean {
  const path = String(subPath || "").toLowerCase().replace(/^\/+/, "")
  return path === "systemone" || path.startsWith("systemone/")
}

export function classifyRequest(
  headers: Headers,
  subPath: string,
  bodyText: string | null,
  cfg: RecoveryPolicyConfig,
): RequestClassification {
  const persona = headers.get("x-cyberstrike-persona")
  const agent = headers.get("x-cyberstrike-agent")

  // Auxiliary endpoints/models never participate in recovery, even if they
  // carry a session header, a boss role header, or match the boss allowlist.
  if (isAuxPath(subPath)) {
    return { role: "aux", reason: "aux-endpoint", persona, agent }
  }
  const model = bodyModel(bodyText)
  if (model && cfg.auxModels.some((m) => normalizeModel(m) === model)) {
    return { role: "aux", reason: "aux-model", persona, agent }
  }

  const declared = String(headers.get("x-cyberstrike-role") || "").toLowerCase().trim()
  const hasParent = Boolean(
    headers.get("x-opencode-parent-session-id") || headers.get("x-parent-session-id"),
  )
  if (declared === "boss" || declared === "aux") {
    return { role: declared, reason: "role-header", persona, agent }
  }
  if (declared === "worker") {
    // The TUI boss can carry a stale worker header from the role-stamp plugin.
    // The allowlisted boss model plus the absence of a parent session is the
    // authoritative boss signal; subagents always carry a parent header.
    if (!hasParent && model && cfg.bossModels.some((m) => normalizeModel(m) === model)) {
      return { role: "boss", reason: "boss-model-override", persona, agent }
    }
    return { role: "worker", reason: "role-header", persona, agent }
  }

  if (hasParent) {
    return { role: "worker", reason: "parent-header", persona, agent }
  }
  if (headers.get("x-opencode-session-id")) {
    return { role: "boss", reason: "session-header", persona, agent }
  }
  if (model && cfg.bossModels.some((m) => normalizeModel(m) === model)) {
    return { role: "boss", reason: "model-allowlist", persona, agent }
  }
  return { role: "unknown", reason: "unknown", persona, agent }
}

export function failoverAllowed(role: RecoveryRole, mode: FailoverMode): boolean {
  if (role === "aux") return false
  if (mode === "off") return false
  if (mode === "all") return true
  return role === "boss"
}
