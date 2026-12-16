import type { AgentInfo } from "./types"

export interface PersonaOption {
  name: string
  label: string
  description: string
}

/**
 * The picker is deliberately restricted to these two personas.
 * Everything else the opencode server reports as a primary agent
 * (build/"Default", plan, internal helpers) is filtered out.
 */
const PERSONA_ORDER: readonly string[] = ["hacker", "web-lead"]

const PERSONA_LABELS: Record<string, string> = {
  hacker: "Hacker",
  "web-lead": "Web-Lead",
}

export const DEFAULT_PERSONA = PERSONA_ORDER[0]

const INTERNAL_AGENT_NAMES: ReadonlySet<string> = new Set(["compaction", "summary", "title"])

export function isSelectableAgent(agent: AgentInfo): boolean {
  if (agent.mode !== "primary") return false
  if (agent.hidden) return false
  const name = agent.name.toLowerCase()
  if (INTERNAL_AGENT_NAMES.has(name)) return false
  return PERSONA_ORDER.includes(name)
}

export function personaOptions(agents: AgentInfo[]): PersonaOption[] {
  const unique = new Map<string, AgentInfo>()
  for (const agent of agents) {
    if (!isSelectableAgent(agent)) continue
    const key = agent.name.toLowerCase()
    if (!unique.has(key)) unique.set(key, agent)
  }
  const ordered: AgentInfo[] = []
  for (const name of PERSONA_ORDER) {
    const agent = unique.get(name)
    if (agent) ordered.push(agent)
  }
  return ordered.map((agent) => {
    const key = agent.name.toLowerCase()
    return {
      name: agent.name,
      label: PERSONA_LABELS[key] ?? agent.name,
      description: agent.description ?? "",
    }
  })
}

export function personaLabel(name: string | null | undefined, agents?: AgentInfo[]): string {
  const value = name ?? ""
  if (value === "") return PERSONA_LABELS[DEFAULT_PERSONA] ?? DEFAULT_PERSONA
  if (agents) {
    const option = personaOptions(agents).find((o) => o.name === value)
    if (option) return option.label
  }
  return PERSONA_LABELS[value.toLowerCase()] ?? value
}

export function resolvePersona(name: string | null | undefined, agents: AgentInfo[]): string | null {
  const candidate = name ?? ""
  const agent = agents.find((a) => a.name === candidate)
  if (candidate && agent && isSelectableAgent(agent)) {
    return candidate
  }
  const options = personaOptions(agents)
  if (options.length > 0) {
    return options[0].name
  }
  return null
}
