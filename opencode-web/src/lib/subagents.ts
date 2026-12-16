import type { SessionInfo, SessionStatus } from "./types"

export interface SubagentNode {
  session: SessionInfo
  depth: number
  parentID: string
  running: boolean
  status: string
}

export function isRunning(status?: SessionStatus | null): boolean {
  return status?.type === "busy" || status?.type === "retry"
}

export function statusLabel(status?: SessionStatus | null): string {
  if (status?.type === "busy") return "running"
  if (status?.type === "retry") return "retrying"
  return "idle"
}

export function sessionModelLabel(session: SessionInfo): string {
  const ref = session.model as
    | { providerID?: string; modelID?: string; id?: string }
    | undefined
  const modelID = ref?.modelID ?? ref?.id
  if (ref?.providerID && modelID) return `${ref.providerID}/${modelID}`
  return "model"
}

export function rootOf(sessionID: string | null, sessions: SessionInfo[]): string | null {
  if (!sessionID) return null
  const byID = new Map<string, SessionInfo>()
  for (const s of sessions) byID.set(s.id, s)
  let current = sessionID
  const seen = new Set<string>([current])
  for (;;) {
    const found = byID.get(current)
    if (!found) return current
    const parent = found.parentID
    if (!parent) return current
    if (seen.has(parent)) return current
    seen.add(parent)
    current = parent
  }
}

export function subagentNodes(
  rootID: string | null,
  sessions: SessionInfo[],
  statuses?: Record<string, SessionStatus>,
): SubagentNode[] {
  if (!rootID) return []
  const byParent = new Map<string, SessionInfo[]>()
  for (const s of sessions) {
    if (!s.parentID) continue
    const list = byParent.get(s.parentID)
    if (list) list.push(s)
    else byParent.set(s.parentID, [s])
  }
  const nodes: SubagentNode[] = []
  const seen = new Set<string>([rootID])
  const walk = (parentID: string, depth: number): void => {
    const children = byParent.get(parentID)
    if (!children) return
    for (const child of children) {
      if (seen.has(child.id)) continue
      seen.add(child.id)
      const status = statuses?.[child.id]
      nodes.push({
        session: child,
        depth,
        parentID,
        running: isRunning(status),
        status: statusLabel(status),
      })
      walk(child.id, depth + 1)
    }
  }
  walk(rootID, 1)
  nodes.sort((a, b) => {
    if (a.running !== b.running) return a.running ? -1 : 1
    const au = a.session.time.updated
    const bu = b.session.time.updated
    if (au !== bu) return bu - au
    return a.session.title.localeCompare(b.session.title)
  })
  return nodes
}
