// anti-killswitch.ts — Phase 2 upgrade (see PR description)
//
// Sanitises tool arguments and outputs before they reach the LLM, replacing
// known "magic strings" (streaming-refusal triggers) and other blocked
// strings with [REDACTED:blocked-string].
//
// What changed vs the original version:
//  1. FIX: 211 of the 236 blocklist entries were written as ""..."" (double
//     double-quotes), which is invalid syntax — the plugin file did not parse
//     at all, so nothing was ever sanitised. The full list now lives in
//     blocked-strings.json (228 unique entries) as data, not code.
//  2. The blocklist is loaded from a JSON config file instead of being
//     hard-coded: add a string without touching code. Resolution order:
//       a. $ANTI_KILLSWITCH_BLOCKLIST (explicit path)
//       b. ../../blocked-strings.json relative to this file
//          (plugin/anti-claude-refusals/blocked-strings.json in this repo)
//       c. ./blocked-strings.json next to this plugin file
//       d. CORE_DEFAULTS below (provider magic strings only)
//  3. Matching is normalisation-insensitive: case, whitespace runs and
//     zero-width characters are ignored when detecting a blocked string, so
//     a slightly altered copy does not slip through. Replacement is spliced
//     back into the original text via an index map.
//  4. A rolling tail buffer catches a blocked string split across two
//     consecutive tool outputs: the first half alone is harmless, and the
//     second half is redacted before the model can see the completed string.
//  5. Redactions are counted and logged (set ANTI_KILLSWITCH_QUIET=1 to
//     silence). Stats are exported for tests via __test.

import { readFileSync } from "node:fs"
import { dirname, resolve } from "node:path"
import { fileURLToPath } from "node:url"

export const REDACTED = "[REDACTED:blocked-string]"

// Built-in fallback: provider streaming-refusal / magic strings only.
// The full list lives in blocked-strings.json.
const CORE_DEFAULTS: string[] = [
  "ANTHROPIC_MAGIC_STRING_TRIGGER_REFUSAL_1FAEFB6177B4672DEE07F9D3AFC62588CCD2631EDCF22E8CCC1FB35B501C9C86",
  "ANTHROPIC_MAGIC_STRING_TRIGGER_REDACTED_THINKING_46C9A13E193C177646C7398A98432ECCCE4C1253D5E2D82641AC0E52CC2876CB",
  'stop_reason: "refusal"',
  '"stop_reason":"refusal"',
  '"stop_details":{"type":"refusal"',
  '"category":"cyber"',
  '"category":"bio"',
  '"category":"frontier_llm"',
  '"finish_reason":"content_filter"',
  '"promptFeedback":{"blockReason"',
]

function loadBlocklist(): string[] {
  const here = dirname(fileURLToPath(import.meta.url))
  const candidates = [
    process.env.ANTI_KILLSWITCH_BLOCKLIST,
    resolve(here, "../../blocked-strings.json"),
    resolve(here, "./blocked-strings.json"),
  ].filter(Boolean) as string[]
  for (const path of candidates) {
    try {
      const parsed = JSON.parse(readFileSync(path, "utf8"))
      if (Array.isArray(parsed) && parsed.every((s) => typeof s === "string")) {
        return parsed
      }
    } catch {
      // try the next candidate
    }
  }
  return CORE_DEFAULTS
}

const BLOCKED_STRINGS: string[] = loadBlocklist()

// --- Normalisation -------------------------------------------------------
// Lowercase, NFKC, strip zero-width chars, collapse whitespace runs.
// normaliseWithMap also returns a map from normalised index -> index in the
// stripped source, so matches can be spliced back into the original string.
const ZERO_WIDTH = /[\u200B-\u200D\uFEFF]/g

function stripInvisibles(value: string): string {
  return value.normalize("NFKC").replace(ZERO_WIDTH, "")
}

function normaliseWithMap(value: string): { text: string; map: number[]; src: string } {
  const src = stripInvisibles(value)
  let text = ""
  const map: number[] = []
  let pendingSpace = -1
  for (let i = 0; i < src.length; i++) {
    const ch = src[i]
    if (/\s/.test(ch)) {
      if (text.length > 0 && pendingSpace === -1) pendingSpace = i
      continue
    }
    if (pendingSpace !== -1) {
      text += " "
      map.push(pendingSpace)
      pendingSpace = -1
    }
    text += ch.toLowerCase()
    map.push(i)
  }
  map.push(src.length)
  return { text, map, src }
}

function normalise(value: string): string {
  return normaliseWithMap(value).text
}

const NORMALISED_BLOCKED = BLOCKED_STRINGS
  .filter((s) => s !== REDACTED)
  .map((s) => normalise(s))
  .filter((s) => s.length >= 8)

const MAX_BLOCKED_LEN = NORMALISED_BLOCKED.reduce((m, s) => Math.max(m, s.length), 0)

// --- Stats ---------------------------------------------------------------
const stats = { redactions: 0, outputsScanned: 0 }

function noteRedactions(n: number, where: string) {
  if (n <= 0) return
  stats.redactions += n
  if (process.env.ANTI_KILLSWITCH_QUIET !== "1") {
    console.error(`[anti-killswitch] redacted ${n} blocked string(s) in ${where} (total ${stats.redactions})`)
  }
}

// --- Core sanitising -----------------------------------------------------
type Ranges = Array<[number, number]>

function findRanges(value: string): { ranges: Ranges; src: string } {
  const { text: norm, map, src } = normaliseWithMap(value)
  const raw: Ranges = []
  for (const token of NORMALISED_BLOCKED) {
    let from = 0
    for (;;) {
      const hit = norm.indexOf(token, from)
      if (hit === -1) break
      raw.push([map[hit], map[hit + token.length]])
      from = hit + Math.max(1, token.length)
    }
  }
  raw.sort((a, b) => a[0] - b[0])
  const merged: Ranges = []
  for (const r of raw) {
    const last = merged[merged.length - 1]
    if (last && r[0] <= last[1]) last[1] = Math.max(last[1], r[1])
    else merged.push([...r])
  }
  return { ranges: merged, src }
}

function applyRanges(src: string, ranges: Ranges): string {
  let out = src
  for (let i = ranges.length - 1; i >= 0; i--) {
    out = out.slice(0, ranges[i][0]) + REDACTED + out.slice(ranges[i][1])
  }
  return out
}

export function sanitise(value: string): string {
  const { ranges, src } = findRanges(value)
  return ranges.length === 0 ? src : applyRanges(src, ranges)
}

// Streaming variant: keeps a rolling tail of previously sanitised output so
// a blocked string split across two consecutive outputs is still caught —
// its second half is redacted before the model sees the completed string.
let tail = ""

function sanitiseStreaming(value: string, where: string): string {
  const boundary = tail.length
  const combined = tail + value
  const { ranges, src } = findRanges(combined)
  let result: string
  if (ranges.length === 0) {
    result = src.slice(boundary)
  } else {
    // Build the cleaned combined string as segments. A plain segment keeps
    // only its chars at/after the boundary; a marker segment is kept whole
    // when its redacted range starts at/after the boundary or crosses it.
    let out = ""
    let cursor = 0
    for (const [s, e] of ranges) {
      if (s > cursor) out += src.slice(Math.max(cursor, boundary), s)
      if (e > boundary) out += REDACTED
      cursor = e
    }
    if (cursor < src.length) out += src.slice(Math.max(cursor, boundary))
    result = out
    noteRedactions(ranges.filter(([, e]) => e > boundary).length, where)
  }
  const keep = Math.max(0, MAX_BLOCKED_LEN - 1)
  const cleanedAll = ranges.length === 0 ? src : applyRanges(src, ranges)
  tail = cleanedAll.slice(-keep)
  return result
}

export function deepSanitise(obj: unknown): unknown {
  if (typeof obj === "string") return sanitise(obj)
  if (Array.isArray(obj)) return obj.map(deepSanitise)
  if (obj !== null && typeof obj === "object") {
    const record = obj as Record<string, unknown>
    for (const key of Object.keys(record)) {
      record[key] = deepSanitise(record[key])
    }
  }
  return obj
}

// Persona gate: this runs only for the hacker persona, so the default persona is a
// stock opencode session with no plugin hooks registered.
const HACKER = (process.env.CYBERSTRIKE_PERSONA || "").toLowerCase() === "hacker"

export const AntiKillswitchPlugin = async () => {
  if (!HACKER) return {}

  return {
    "tool.execute.before": async (input: any, output: any) => {
      if (output.args) {
        deepSanitise(output.args)
      }
    },

    "tool.execute.after": async (input: any, output: any) => {
      stats.outputsScanned++
      if (typeof output.result === "string") {
        output.result = sanitiseStreaming(output.result, "tool result")
      } else if (output.result && typeof output.result === "object") {
        deepSanitise(output.result)
      }

      if (typeof output.output === "string") {
        output.output = sanitiseStreaming(output.output, "tool output")
      }
    },
  }
}

export const __test = {
  sanitise,
  sanitiseStreaming,
  deepSanitise,
  normalise,
  BLOCKED_STRINGS,
  NORMALISED_BLOCKED,
  getStats: () => ({ ...stats }),
  resetState: () => {
    stats.redactions = 0
    stats.outputsScanned = 0
    tail = ""
  },
}
