export type SeverityTier = "critical" | "medium" | "low"

export interface SeverityToken {
  tier: SeverityTier
  label: string
  start: number
  end: number
}

export const SEVERITY_LABELS: Record<string, SeverityTier> = {
  CRITICAL: "critical",
  HIGH: "critical",
  SEVERE: "critical",
  MEDIUM: "medium",
  MODERATE: "medium",
  WARNING: "medium",
  WARN: "medium",
  LOW: "low",
  INFO: "low",
  NOTE: "low",
  PASS: "low",
  OK: "low",
}

const LABEL_ALTERNATION = Object.keys(SEVERITY_LABELS)
  .sort((a, b) => b.length - a.length)
  .join("|")

const TITLE_ALTERNATION = Object.keys(SEVERITY_LABELS)
  .map((label) => label[0] + label.slice(1).toLowerCase())
  .sort((a, b) => b.length - a.length)
  .join("|")

const UPPER_RE = new RegExp(`\\[?\\b(?:${LABEL_ALTERNATION})\\b\\]?`, "g")
const TITLE_RE = new RegExp(
  `(?:\\[(?:${TITLE_ALTERNATION})\\]|\\b(?:${TITLE_ALTERNATION})\\b(?=\\s*(?::|—|–|\\.|\\*|$)))`,
  "g",
)

export function severityTier(label: string): SeverityTier | null {
  const trimmed = label.trim().toUpperCase()
  return SEVERITY_LABELS[trimmed] ?? null
}

export function findSeverityTokens(text: string): SeverityToken[] {
  const tokens: SeverityToken[] = []
  for (const regex of [UPPER_RE, TITLE_RE]) {
    regex.lastIndex = 0
    let match: RegExpExecArray | null
    while ((match = regex.exec(text)) !== null) {
      const raw = match[0]
      const label = raw.startsWith("[") ? raw.slice(1, -1) : raw
      const tier = severityTier(label)
      if (!tier) continue
      tokens.push({ tier, label: label.toUpperCase(), start: match.index, end: match.index + raw.length })
    }
  }
  tokens.sort((a, b) => a.start - b.start || b.end - a.end)
  const unique: SeverityToken[] = []
  for (const token of tokens) {
    const previous = unique[unique.length - 1]
    if (!previous || token.start >= previous.end) unique.push(token)
  }
  return unique
}

const DECORATION_RE = /^[#>*\-|\s]+/

export function leadingSeverity(text: string): SeverityTier | null {
  const stripped = text.replace(DECORATION_RE, "")
  const tokens = findSeverityTokens(stripped)
  if (tokens.length === 0) return null
  const first = tokens[0]
  if (first.start !== 0) return null
  return first.tier
}

export function splitSeverityText(
  text: string
): Array<{ text: string; tier: SeverityTier | null }> {
  if (text.length === 0) return []
  const tokens = findSeverityTokens(text)
  const parts: Array<{ text: string; tier: SeverityTier | null }> = []
  let cursor = 0
  for (const token of tokens) {
    if (token.start > cursor) {
      parts.push({ text: text.slice(cursor, token.start), tier: null })
    }
    parts.push({ text: text.slice(token.start, token.end), tier: token.tier })
    cursor = token.end
  }
  if (cursor < text.length) {
    parts.push({ text: text.slice(cursor), tier: null })
  }
  return parts
}
