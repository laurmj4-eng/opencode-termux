import type { SessionInfo } from "./types"

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

export function relativeTime(ts: number, now: number = Date.now()): string {
  const diff = Math.max(0, now - ts)
  const sec = Math.floor(diff / 1000)
  if (sec < 60) return "now"
  const min = Math.floor(sec / 60)
  if (min < 60) return `${min}m`
  const hours = Math.floor(min / 60)
  if (hours < 24) return `${hours}h`
  const days = Math.floor(hours / 24)
  if (days < 7) return `${days}d`
  const d = new Date(ts)
  return `${MONTHS[d.getMonth()]} ${d.getDate()}`
}

function compact(n: number, divisor: number, suffix: string): string {
  const v = n / divisor
  const s = v.toFixed(1)
  return `${s.endsWith(".0") ? s.slice(0, -2) : s}${suffix}`
}

export function formatTokens(n: number | undefined): string {
  if (n === undefined || !Number.isFinite(n) || n <= 0) return "0"
  if (n < 1000) return String(Math.round(n))
  if (n < 1_000_000) return compact(n, 1000, "k")
  return compact(n, 1_000_000, "M")
}

export function formatCost(n: number | undefined): string {
  if (n === undefined || !Number.isFinite(n) || n <= 0) return "$0.00"
  if (n < 0.1) {
    const s = n.toFixed(3)
    return s === "0.000" ? "$0.00" : `$${s}`
  }
  return `$${n.toFixed(2)}`
}

export function formatDuration(ms: number): string {
  if (!Number.isFinite(ms) || ms < 0) return "0.0s"
  if (ms < 1000) return `${(ms / 1000).toFixed(1)}s`
  const total = Math.round(ms / 1000)
  if (total < 60) return `${total}s`
  const m = Math.floor(total / 60)
  const s = total % 60
  return `${m}m ${String(s).padStart(2, "0")}s`
}

export function formatClock(ts: number): string {
  const d = new Date(ts)
  return `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`
}

export function truncate(s: string, n: number): string {
  if (n <= 0) return ""
  if (s.length <= n) return s
  return `${s.slice(0, Math.max(0, n - 3))}...`
}

export function sessionTitle(s: SessionInfo): string {
  const t = (s as unknown as { title?: unknown }).title
  if (typeof t === "string" && t.trim()) return t.trim()
  return "Untitled session"
}

export function groupByDay(sessions: SessionInfo[]): Array<{ label: string; items: SessionInfo[] }> {
  const now = new Date()
  const startToday = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime()
  const day = 86_400_000
  const groups: Array<{ label: string; items: SessionInfo[] }> = []
  const push = (label: string, item: SessionInfo) => {
    let g = groups.find((x) => x.label === label)
    if (!g) {
      g = { label, items: [] }
      groups.push(g)
    }
    g.items.push(item)
  }
  for (const s of sessions) {
    const t = (s as unknown as { time?: { updated?: number } }).time?.updated ?? 0
    if (t >= startToday) push("Today", s)
    else if (t >= startToday - day) push("Yesterday", s)
    else if (t >= startToday - 8 * day) push("Previous 7 days", s)
    else push("Older", s)
  }
  return groups
}

export function estimateTokens(text: string): number {
  return Math.ceil(text.length / 4)
}

export async function copyText(text: string): Promise<boolean> {
  try {
    if (typeof navigator !== "undefined" && navigator.clipboard) {
      await navigator.clipboard.writeText(text)
      return true
    }
  } catch {
    return false
  }
  try {
    if (typeof document === "undefined") return false
    const ta = document.createElement("textarea")
    ta.value = text
    ta.style.position = "fixed"
    ta.style.opacity = "0"
    document.body.appendChild(ta)
    ta.select()
    const ok = document.execCommand("copy")
    document.body.removeChild(ta)
    return ok
  } catch {
    return false
  }
}

export function modelLabel(m: { providerID: string; id?: string; modelID?: string }): string {
  return `${m.providerID}/${m.id ?? m.modelID ?? ""}`
}
