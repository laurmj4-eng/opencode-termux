import { readFile, writeFile, rename, unlink, stat } from "fs/promises"

import { join } from "path"

import { z } from "zod"

import { applyCliSync, findCliKeyIndex } from "./cli-sync"
import { resolveUpstreamBase } from "./upstream"
import { syncActiveToV2 } from "./v2-credential"

import {

  ACCOUNTS_FILE,

  maskAccount,

  maskKey,

  loadAccounts,

  saveAccounts,

  StoreError,

  create,

  update,

  remove,

  toggle,

  setActive,

  createAt,

  removeAt,

  toggleAt,

  updateAt,

  setActiveAt,

  selectNextHealthy,

  selectNextQuotaKey,

  markCooldown,

  clearCooldowns,

  clearAllCooldowns,

  touchAccount,

} from "./accounts"

import {
  classifyRequest,
  failoverAllowed,
  type FailoverMode,
  type RecoveryRole,
} from "./recovery-policy"

const CONFIG_DIR = join(

  process.env.HOME || process.env.USERPROFILE || "",

  ".config",

  "opencode",

)

const USAGE_FILE = process.env.USAGE_FILE || join(CONFIG_DIR, "usage-tracker.json")
const ACTIVE_ACCOUNT_FILE = process.env.ACTIVE_ACCOUNT_FILE || join(CONFIG_DIR, "active-account.json")

async function writeActiveAccount(data: any): Promise<void> {
  try {
    const idx = data.activeIndex
    const acc = data.accounts?.[idx]
    const payload = {
      index: idx,
      email: acc?.email ?? null,
      maskedKey: acc?.apiKey ? maskKey(acc.apiKey) : null,
      updatedAt: new Date().toISOString(),
    }
    const tmp = `${ACTIVE_ACCOUNT_FILE}.tmp-${process.pid}-${Date.now()}`
    await writeFile(tmp, JSON.stringify(payload, null, 2))
    await rename(tmp, ACTIVE_ACCOUNT_FILE)
  } catch (e: any) {
    console.error("[ACTIVE-ACCOUNT]", e?.message || e)
  }
}
const CONFIG_FILE = process.env.OPENCODE_CONFIG_FILE || join(CONFIG_DIR, "opencode.jsonc")
const RECOVERY_CONFIG_FILE = process.env.RECOVERY_CONFIG || join(CONFIG_DIR, "recovery.json")
const OPENCODE_UPSTREAM = (process.env.OPENCODE_UPSTREAM || "https://opencode.ai/inference/openai/v1").replace(/\/+$/, "")
const JEV_UPSTREAM = (process.env.JEV_UPSTREAM || "https://opencode.ai/inference/systemone/v1").replace(/\/+$/, "")
// Transport handling. A DNS/connection failure usually means the WAN is down:
// the operator wants the TUI spinner to keep turning until Wi-Fi reconnects, so
// the proxy holds the client request and re-probes the upstream instead of
// returning a hard error. `holdForReconnect`, `reconnectHoldMs` and
// `reconnectProbeMs` control that hold. The connect timeout bounds a blackholed
// TCP connect; it is cleared as soon as response headers arrive so long
// streaming bodies are never cut. It must stay above the free upstream's
// cold-start/queue time: a 30s cap killed healthy but slow requests and made the
// TUI stop-and-retry mid-response.
// A slow upstream is not an offline network: only a transport failure (DNS,
// refused, reset) starts the hold; a connect timeout still fails that one
// request. Bun closes idle sockets at 255s, so the hold is capped below that.
const UPSTREAM_CONNECT_TIMEOUT_MS = Math.max(1_000, Number(process.env.UPSTREAM_CONNECT_TIMEOUT_MS) || 120_000)
const UPSTREAM_OFFLINE_COOLDOWN_MS = Math.max(1_000, Number(process.env.UPSTREAM_OFFLINE_COOLDOWN_MS) || 15_000)
const RECONNECT_MAX_HOLD_MS = 240_000

// In-memory steering for keys that just answered a free-usage limit. Used only
// to pick the next key for quota failover; never persisted to
// opencode-accounts.json, so no status badge, cooldown or rejected key is written.
// Set QUOTA_KEY_HOLD_MS=0 to disable (tests use this so rotation is deterministic).
const QUOTA_KEY_HOLD_RAW = Number(process.env.QUOTA_KEY_HOLD_MS)
const QUOTA_KEY_HOLD_MS = Number.isFinite(QUOTA_KEY_HOLD_RAW) && process.env.QUOTA_KEY_HOLD_MS !== undefined
  ? Math.max(0, QUOTA_KEY_HOLD_RAW)
  : 30_000
const quotaKeyHoldUntil = new Map<number, number>()
function holdQuotaKey(index: number): void {
  if (QUOTA_KEY_HOLD_MS <= 0) return
  quotaKeyHoldUntil.set(index, Date.now() + QUOTA_KEY_HOLD_MS)
}
function releaseQuotaKey(index: number): void {
  quotaKeyHoldUntil.delete(index)
}
function heldQuotaKeys(now = Date.now()): Set<number> {
  const held = new Set<number>()
  for (const [index, until] of quotaKeyHoldUntil) {
    if (until <= now) quotaKeyHoldUntil.delete(index)
    else held.add(index)
  }
  return held
}

interface RecoveryConfig {
  enabled: boolean
  bossOnly: boolean
  bossModels: string[]
  auxModels: string[]
  maxAttempts: number
  rateLimitCooldownMs: number
  quotaCooldownMs: number
  deadCooldownMs: number
  requestRecoveryBudgetMs: number
  retryAfterMs: number
  transientKeyFailover: FailoverMode
  deadKeyFailover: FailoverMode
  routerRestartOnLimit: boolean
  routerRestartCooldownMs: number
  routerRestartEstimateMs: number
  networkProbeMs: number
  holdForReconnect: boolean
  reconnectHoldMs: number
  reconnectProbeMs: number
}

const DEFAULT_RECOVERY: RecoveryConfig = {
  enabled: true,
  bossOnly: true,
  bossModels: ["opencode/deepseek-v4.1-flash-free"],
  auxModels: ["opencode/jev-1.13-free"],
  maxAttempts: 12,
  rateLimitCooldownMs: 15 * 60_000,
  quotaCooldownMs: 12 * 60 * 60_000,
  deadCooldownMs: 24 * 60 * 60_000,
  requestRecoveryBudgetMs: 60_000,
  retryAfterMs: 15_000,
  transientKeyFailover: "boss",
  deadKeyFailover: "all",
  // Router-level recovery is opt-in: a reboot drops the whole LAN. Only a
  // boss free-usage limit may trigger it, never a worker or aux request.
  routerRestartOnLimit: false,
  routerRestartCooldownMs: 30 * 60_000,
  routerRestartEstimateMs: 3 * 60_000,
  networkProbeMs: 15_000,
  holdForReconnect: true,
  reconnectHoldMs: 120_000,
  reconnectProbeMs: 5_000,
}

const LIMIT_MARKERS = [
  "freeusagelimiterror",
  "free usage limit",
  "free usage exceeded",
  "usage limit",
  "quota",
  "rate limit",
  "rate_limit",
  "too many requests",
]

function limitClass(status: number, text: string): "limit" | "dead" | "server" | "other" {
  const lower = (text || "").toLowerCase()
  const marker = LIMIT_MARKERS.some((m) => lower.includes(m))
  if (status === 429) return "limit"
  if (status === 401 || status === 403) return marker ? "limit" : "dead"
  if (status >= 500) return "server"
  return "other"
}

let recoveryConfigCache: { cfg: RecoveryConfig; mtime: number } | null = null

function coerceRecoveryConfig(raw: unknown): RecoveryConfig {
  const cfg = { ...DEFAULT_RECOVERY }
  if (!raw || typeof raw !== "object") return cfg
  const src = raw as Record<string, unknown>
  for (const key of [
    "enabled",
    "bossOnly",
    "routerRestartOnLimit",
    "holdForReconnect",
  ] as const) {
    if (typeof src[key] === "boolean") cfg[key] = src[key] as boolean
  }
  for (const key of [
    "maxAttempts",
    "rateLimitCooldownMs",
    "quotaCooldownMs",
    "deadCooldownMs",
    "requestRecoveryBudgetMs",
    "retryAfterMs",
    "routerRestartCooldownMs",
    "routerRestartEstimateMs",
    "networkProbeMs",
    "reconnectHoldMs",
    "reconnectProbeMs",
  ] as const) {
    const n = Number(src[key])
    if (Number.isFinite(n) && n >= 0) cfg[key] = Math.floor(n)
  }
  if (Array.isArray(src.bossModels)) {
    cfg.bossModels = src.bossModels.map((m) => String(m)).filter(Boolean)
  }
  if (Array.isArray(src.auxModels)) {
    cfg.auxModels = src.auxModels.map((m) => String(m)).filter(Boolean)
  }
  for (const key of ["transientKeyFailover", "deadKeyFailover"] as const) {
    const value = String(src[key] || "").toLowerCase()
    if (value === "all" || value === "boss" || value === "off") cfg[key] = value as FailoverMode
  }
  cfg.maxAttempts = Math.min(20, Math.max(1, cfg.maxAttempts))
  return cfg
}

async function loadRecoveryConfig(): Promise<RecoveryConfig> {
  try {
    const info = await stat(RECOVERY_CONFIG_FILE)
    if (recoveryConfigCache && recoveryConfigCache.mtime === info.mtimeMs) return recoveryConfigCache.cfg
    const cfg = coerceRecoveryConfig(JSON.parse(await readFile(RECOVERY_CONFIG_FILE, "utf8")))
    recoveryConfigCache = { cfg, mtime: info.mtimeMs }
    return cfg
  } catch {
    return DEFAULT_RECOVERY
  }
}

async function saveRecoveryConfig(patch: Partial<RecoveryConfig>): Promise<RecoveryConfig> {
  const current = await loadRecoveryConfig()
  const cfg = coerceRecoveryConfig({ ...current, ...patch })
  await writeFile(RECOVERY_CONFIG_FILE, JSON.stringify(cfg, null, 2) + "\n", "utf8")
  recoveryConfigCache = null
  return cfg
}

type RecoveryPhase = "idle" | "switching" | "retrying" | "exhausted" | "router-restarting" | "waiting-network"

interface RecoveryState {
  state: RecoveryPhase
  boss: boolean | null
  role: RecoveryRole | null
  persona: string | null
  agent: string | null
  gate: string | null
  reason: string | null
  fromIndex: number | null
  toIndex: number | null
  fromEmail: string | null
  toEmail: string | null
  attempt: number
  lastError: string | null
  nextRetryAt: number | null
  routerRestartAt: string | null
  routerAttempts: number
  routerLastError: string | null
  networkReady: boolean | null
  networkCheckedAt: string | null
  updatedAt: string
}

let lastBossRecovery: RecoveryState | null = null
let lastRequestRecovery: RecoveryState | null = null

let recoveryState: RecoveryState = {
  state: "idle",
  boss: null,
  role: null,
  persona: null,
  agent: null,
  gate: null,
  reason: null,
  fromIndex: null,
  toIndex: null,
  fromEmail: null,
  toEmail: null,
  attempt: 0,
  lastError: null,
  nextRetryAt: null,
  routerRestartAt: null,
  routerAttempts: 0,
  routerLastError: null,
  networkReady: null,
  networkCheckedAt: null,
  updatedAt: new Date().toISOString(),
}

function setRecoveryState(patch: Partial<RecoveryState>): void {
  const next = { ...recoveryState, ...patch, updatedAt: new Date().toISOString() }
  if (patch.state === "idle") next.nextRetryAt = null
  recoveryState = next
  lastRequestRecovery = { ...next }
  if (next.boss === true || next.role === "boss") lastBossRecovery = { ...next }
}

let recoveryQueue: Promise<unknown> = Promise.resolve()

function withRecoveryLock<T>(fn: () => Promise<T>): Promise<T> {
  const run = recoveryQueue.then(fn, fn)
  recoveryQueue = run.catch(() => {})
  return run
}

// The opencode CLI's own credential file. The CLI reads it at startup, so a

// sync here takes effect after restarting the CLI.

const CLI_AUTH_FILE = process.env.CLI_AUTH_FILE || join(

  process.env.HOME || process.env.USERPROFILE || "",

  ".local",

  "share",

  "opencode",

  "auth.json",

)



async function loadCliAuth(): Promise<Record<string, any>> {

  try {

    const raw = await readFile(CLI_AUTH_FILE, "utf-8"); return JSON.parse(raw.replace(/^\uFEFF/, ""))

  } catch {

    return {}

  }

}



// Atomic write so a concurrent CLI read never sees half-written JSON.

async function saveCliAuth(data: Record<string, any>): Promise<void> {

  const tmp = `${CLI_AUTH_FILE}.tmp-${process.pid}-${Date.now()}`

  await writeFile(tmp, JSON.stringify(data, null, 2))

  await rename(tmp, CLI_AUTH_FILE)

}



async function syncUsernameToConfig(email: string): Promise<boolean> {
  if (!email) return false
  try {
    const current = await readFile(CONFIG_FILE, "utf-8")
    const safe = email.replace(/["\\]/g, (c) => `\\${c}`)
    const next = /"username"\s*:/.test(current)
      ? current.replace(/"username"\s*:\s*"[^"]*"/, `"username": "${safe}"`)
      : current.replace("{", `{\n  "username": "${safe}",`)
    // A no-op write still bumps the mtime, which makes the running service
    // reload the config and every plugin for nothing.
    if (next === current) return true
    const tmp = `${CONFIG_FILE}.tmp-${process.pid}-${Date.now()}`
    await writeFile(tmp, next, "utf-8")
    await rename(tmp, CONFIG_FILE)
    return true
  } catch (e: any) {
    console.error("[SYNC-USERNAME]", e?.message || e)
    return false
  }
}

async function syncActiveToCli(
  index: number,
  opts: { importPrevious?: boolean } = {},
): Promise<{
  ok: boolean
  email?: string
  imported?: boolean
  error?: string
  v2?: { activated: boolean; credentialID?: string; error?: string }
}> {
  try {
    const data = await loadAccounts()
    const acc = data.accounts[index]
    if (!acc) return { ok: false, error: "Invalid index" }
    const rawAuth = await loadCliAuth()
    if (!rawAuth || typeof rawAuth !== "object" || Array.isArray(rawAuth)) {
      return { ok: false, error: "opencode auth.json not found — run `opencode auth login` once first" }
    }
    // A key rotation replaces the pool entry, so the outgoing key is no longer
    // a legacy CLI-only key: do not re-import it as a new pool account.
    const auth = opts.importPrevious === false
      ? { ...rawAuth, opencode: { ...(rawAuth.opencode ?? {}), key: acc.apiKey } }
      : rawAuth
    const result = applyCliSync(data.accounts, index, auth)
    if (result.imported) await saveAccounts(data)
    await saveCliAuth(result.authData)
    await syncUsernameToConfig(result.email)
    await writeActiveAccount(data)
    // OpenCode v2 keeps credentials in its background service, not auth.json.
    // Activate the same key there so the running TUI switches without restart.
    const apiKey = result.authData?.opencode?.key || ""
    const v2 = apiKey
      ? await syncActiveToV2(result.email, apiKey)
      : { activated: false, error: "no api key" }
    if (!v2.activated) console.error(`[V2-CRED] ${v2.error}`)
    else console.log(`[V2-CRED] active credential ${v2.credentialID} (${result.email})`)
    return { ok: true, email: result.email, imported: result.imported, v2 }
  } catch (e: any) {
    return { ok: false, error: e?.message || String(e) }
  }
}

interface UsageRecord {

  keyIndex: number

  timestamp: number

  model: string

  tokens: number

  success: boolean

}



interface UsageTracker {

  requests: UsageRecord[]

  lastReset: number

}



function jsonResponse(data: unknown, status = 200): Response {

  return new Response(JSON.stringify(data), {

    status,

    headers: { "Content-Type": "application/json" },

  })

}



async function loadUsage(): Promise<UsageTracker> {

  try {

    const data = await readFile(USAGE_FILE, "utf-8")

    return JSON.parse(data)

  } catch {

    return { requests: [], lastReset: Date.now() }

  }

}



async function saveUsage(data: UsageTracker) {

  await writeFile(USAGE_FILE, JSON.stringify(data, null, 2))

}



// Track a request usage

async function trackUsage(keyIndex: number, model: string, tokens: number, success: boolean) {

  const usage = await loadUsage()

  usage.requests.push({

    keyIndex,

    timestamp: Date.now(),

    model,

    tokens,

    success,

  })

  // Keep only last 24h of data

  const cutoff = Date.now() - 24 * 60 * 60 * 1000

  usage.requests = usage.requests.filter(r => r.timestamp > cutoff)

  await saveUsage(usage)

}



// Get usage stats for a key (free tier: ~200 requests/day, resets at midnight UTC)

function getUsageStats(keyIndex: number, usage: UsageTracker) {

  const now = Date.now()

  const dayStart = new Date()

  dayStart.setUTCHours(0, 0, 0, 0)

  const dayStartMs = dayStart.getTime()

  

  const todayRequests = usage.requests.filter(

    r => r.keyIndex === keyIndex && r.timestamp > dayStartMs

  )

  

  const last24h = usage.requests.filter(

    r => r.keyIndex === keyIndex && r.timestamp > now - 24 * 60 * 60 * 1000

  )

  

  // Free tier limit is ~200 requests per day (per IP)

  const FREE_TIER_LIMIT = 200

  const resetsAt = dayStart.getTime() + 24 * 60 * 60 * 1000

  const hoursUntilReset = Math.max(0, Math.ceil((resetsAt - now) / (1000 * 60 * 60)))

  

  return {

    todayRequests: todayRequests.length,

    last24hRequests: last24h.length,

    freeTierLimit: FREE_TIER_LIMIT,

    usedPercent: Math.round((todayRequests.length / FREE_TIER_LIMIT) * 100),

    resetsAt: new Date(resetsAt).toISOString(),

    hoursUntilReset,

    lastUsed: todayRequests.length > 0 ? todayRequests[todayRequests.length - 1].timestamp : null,

  }

}



// Try to get Go usage (only works for Go subscribers)

async function getGoUsage(apiKey: string) {

  try {

    const res = await fetch("https://opencode.ai/zen/go/v1/usage", {

      headers: {

        Authorization: `Bearer ${apiKey}`,

        "User-Agent": "opencode/1.18.31",

      },

      signal: AbortSignal.timeout(5000),

    })

    if (res.ok) {

      return await res.json()

    }

  } catch {}

  return null

}



function sleep(ms: number, signal?: AbortSignal): Promise<void> {
  return new Promise((resolve) => {
    if (signal?.aborted) return resolve()
    const timer = setTimeout(done, ms)
    function done() {
      clearTimeout(timer)
      signal?.removeEventListener("abort", done)
      resolve()
    }
    signal?.addEventListener("abort", done, { once: true })
  })
}

function transportErrorParts(err: any): { code: string; message: string } {
  const cause = err?.cause
  const code = String(err?.code || cause?.code || "").toUpperCase()
  const message = `${err?.message || err || ""} ${cause?.message || ""}`.toLowerCase()
  return { code, message }
}

function isDnsUnreachableError(err: any): boolean {
  const { code, message } = transportErrorParts(err)
  return (
    code === "ENOTFOUND" ||
    code === "EAI_AGAIN" ||
    message.includes("getaddrinfo") ||
    message.includes("enotfound") ||
    message.includes("eai_again")
  )
}

function isConnectTimeoutError(err: any): boolean {
  const name = String(err?.name || "")
  const { code, message } = transportErrorParts(err)
  // A bare AbortError is not a dead upstream: client interrupts and unrelated
  // aborts carry it too, and treating those as offline tripped the gate.
  return (
    code === "ETIMEDOUT" ||
    code === "UND_ERR_CONNECT_TIMEOUT" ||
    name === "TimeoutError" ||
    message.includes("connect timeout") ||
    message.includes("timed out")
  )
}

function isTransientTransportError(err: any): boolean {
  const { code, message } = transportErrorParts(err)
  if (["ECONNRESET", "ECONNREFUSED", "ETIMEDOUT", "ENOTFOUND", "EAI_AGAIN", "EPIPE", "ECONNABORTED"].includes(code)) return true
  return (
    message.includes("socket connection was closed") ||
    message.includes("unable to connect") ||
    message.includes("getaddrinfo") ||
    message.includes("connection reset") ||
    message.includes("econnreset") ||
    message.includes("fetch failed") ||
    message.includes("timed out")
  )
}

// Circuit breaker: after a DNS/connect failure, answer immediately instead of
// letting every TUI retry sit on a dead upstream. The gate clears on the first
// successful response or when the cooldown expires.
let upstreamOfflineUntil = 0
let upstreamOfflineError: string | null = null

function markUpstreamOffline(message: string): void {
  upstreamOfflineUntil = Date.now() + UPSTREAM_OFFLINE_COOLDOWN_MS
  upstreamOfflineError = message
}

function clearUpstreamOffline(): void {
  if (upstreamOfflineUntil === 0 && upstreamOfflineError === null) return
  upstreamOfflineUntil = 0
  upstreamOfflineError = null
  console.log("[RECOVERY] upstream reachable again; offline gate cleared")
}

function upstreamOfflineResponse(): Response | null {
  const now = Date.now()
  if (now >= upstreamOfflineUntil) return null
  const retryAfter = Math.max(1, Math.ceil((upstreamOfflineUntil - now) / 1000))
  return new Response(
    JSON.stringify({
      error: {
        type: "upstream_offline",
        message: upstreamOfflineError ?? "upstream unreachable",
        retry_after: retryAfter,
      },
    }),
    { status: 503, headers: { "content-type": "application/json", "retry-after": String(retryAfter) } },
  )
}

interface UpstreamAttempt {
  res?: Response
  error?: string
  offline?: boolean
}

interface UpstreamFetchOptions {
  cfg?: RecoveryConfig
  clientSignal?: AbortSignal
}

async function fetchUpstreamWithRetry(
  url: string,
  init: RequestInit,
  opts: UpstreamFetchOptions = {},
): Promise<UpstreamAttempt> {
  const cfg = opts.cfg
  const hold = Boolean(cfg?.holdForReconnect)
  const probeMs = Math.max(250, cfg?.reconnectProbeMs || cfg?.networkProbeMs || 5_000)
  const holdMs = Math.min(RECONNECT_MAX_HOLD_MS, Math.max(0, cfg?.reconnectHoldMs || 0))
  const holdDeadline = hold ? Date.now() + holdMs : Date.now()
  let held = false
  let lastError = ""
  for (let attempt = 0; ; attempt++) {
    if (opts.clientSignal?.aborted) return { error: "client disconnected" }
    // A fresh timeout per attempt. While holding, it is capped by the remaining
    // hold window so the whole request finishes under Bun's idle timeout.
    const timeoutMs = held
      ? Math.max(1_000, Math.min(UPSTREAM_CONNECT_TIMEOUT_MS, holdDeadline - Date.now()))
      : UPSTREAM_CONNECT_TIMEOUT_MS
    const controller = new AbortController()
    const timer = setTimeout(
      () => controller.abort(new Error(`upstream connect timeout after ${timeoutMs}ms`)),
      timeoutMs,
    )
    const onClientAbort = () => controller.abort(new Error("client disconnected"))
    opts.clientSignal?.addEventListener("abort", onClientAbort, { once: true })
    let res: Response | undefined
    let err: any
    try {
      res = await fetch(url, { ...init, signal: controller.signal })
    } catch (e) {
      err = e
    } finally {
      clearTimeout(timer)
      opts.clientSignal?.removeEventListener("abort", onClientAbort)
    }
    if (res) return { res }
    lastError = err?.message || String(err)
    if (opts.clientSignal?.aborted) return { error: "client disconnected" }

    // Slow is not offline: the host resolved, we just missed the header
    // window. Failing this one request is enough; retrying would hide a slow
    // upstream behind a long hold.
    if (!held && isConnectTimeoutError(err)) {
      console.error(`[RECOVERY] upstream slow to send headers: ${lastError}; not marking offline`)
      return { error: lastError }
    }

    if (!isDnsUnreachableError(err) && !isTransientTransportError(err)) return { error: lastError }
    markUpstreamOffline(lastError)

    if (hold && Date.now() < holdDeadline) {
      if (!held) {
        held = true
        const seconds = Math.ceil((holdDeadline - Date.now()) / 1000)
        console.error(`[RECOVERY] upstream unreachable; holding request up to ${seconds}s for reconnect: ${lastError}`)
      }
      await sleep(Math.max(250, Math.min(probeMs, holdDeadline - Date.now())), opts.clientSignal)
      continue
    }

    if (isDnsUnreachableError(err)) {
      console.error(`[RECOVERY] upstream offline (dns); giving up after hold: ${lastError}`)
      return { error: lastError, offline: true }
    }
    if (attempt >= 2) return { error: lastError }
    const wait = 1000 * (attempt + 1)
    console.log(`[RECOVERY] transport retry ${attempt + 1}/2 in ${wait}ms: ${lastError}`)
    await sleep(wait, opts.clientSignal)
  }
}

function upstreamHeaders(req: Request): Record<string, string> {

  const out: Record<string, string> = {}

  for (const [key, value] of req.headers.entries()) {

    const lower = key.toLowerCase()

    // The inbound Host points at 127.0.0.1:8099. Forwarding it makes Bun verify
    // the upstream TLS cert against the wrong name ("unknown certificate
    // verification error"). Let fetch derive Host/Content-Length from the URL/body.

    if (lower === "host" || lower === "content-length" || lower === "connection" || lower === "accept-encoding" || lower === "authorization" || lower === "x-api-key") continue

    out[key] = value

  }

  return out

}

// Bun's fetch transparently decompresses gzip/br but keeps the upstream
// Content-Encoding header. Forwarding it makes clients try to gunzip plain JSON.
function cleanProxyResponse(res: Response): Response {
  const headers = new Headers(res.headers)
  headers.delete("content-encoding")
  headers.delete("content-length")
  headers.delete("transfer-encoding")
  headers.delete("connection")
  return new Response(res.body, { status: res.status, statusText: res.statusText, headers })
}

async function readLimitText(res: Response): Promise<string> {
  try {
    return (await res.clone().text()).slice(0, 4000)
  } catch {
    return ""
  }
}

async function switchKey(fromIndex: number, cooldownMs: number, status: string): Promise<number | null> {
  const next = await selectNextHealthy(fromIndex, cooldownMs, status)
  if (!next) return null
  const sync = await syncActiveToCli(next.index)
  if (!sync.ok) console.error(`[RECOVERY] CLI sync failed: ${sync.error}`)
  return next.index
}

interface BossRecoveryResult {
  nextIndex: number | null
  lastError?: string
  networkReady?: boolean | null
  routerRestarted?: boolean
  routerSkipped?: string | null
}

async function recoverBossLimit(
  cfg: RecoveryConfig,
  fromIndex: number,
  reason: "quota" | "rate",
  role: RecoveryRole,
  tried: ReadonlySet<number> = new Set(),
): Promise<BossRecoveryResult> {
  return withRecoveryLock(async () => {
    setRecoveryState({ state: "switching", reason, attempt: recoveryState.attempt + 1 })
    const cooldown = cfg.rateLimitCooldownMs
    const status = "rate-limited"
    const data = await loadAccounts()
    const fromEmail = data.accounts[fromIndex]?.email ?? null
    // Quota: switch straight to the next enabled key. No key is ever recorded
    // as exhausted. Keys that just answered a free-usage limit are held in
    // memory (never persisted) so concurrent workers don't all land on the
    // same drained key. Dead/server failover still prefers keys with no cooldown.
    const quotaSkip = new Set<number>(tried)
    for (const idx of heldQuotaKeys()) quotaSkip.add(idx)
    let next: Awaited<ReturnType<typeof selectNextQuotaKey>> | null = null
    if (reason === "quota") {
      next = await selectNextQuotaKey(fromIndex, quotaSkip)
      // Every pending key is held: ignore holds but never retry a key this
      // request already saw limit, so one pass over the pool still happens.
      if (!next && quotaSkip.size > tried.size) {
        next = await selectNextQuotaKey(fromIndex, tried)
      }
    } else {
      next = await selectNextHealthy(fromIndex, cooldown, status)
    }
    if (next) {
      const sync = await syncActiveToCli(next.index)
      if (!sync.ok) console.error(`[RECOVERY] CLI sync failed: ${sync.error}`)
      setRecoveryState({
        state: "retrying",
        fromIndex,
        fromEmail,
        toIndex: next.index,
        toEmail: next.account.email ?? null,
      })
      console.log(`[RECOVERY] ${reason} limit: key ${fromIndex} (${fromEmail}) -> ${next.index} (${next.account.email})`)
      // Free-usage limits are per key and per WAN IP. After the one-step key
      // switch, opt-in Router Control reboots the ONT so the retry leaves on a
      // fresh key and a fresh IP. Only the boss path reaches this branch.
      if (cfg.routerRestartOnLimit && reason === "quota" && role === "boss") {
        const router = await triggerRouterControl(cfg, "boss free-usage limit after key switch", fromIndex)
        if (router.skipped) console.log(`[ROUTER-RECOVERY] skipped: ${router.skipped}`)
        return {
          nextIndex: router.activeIndex ?? next.index,
          networkReady: router.networkReady,
          routerRestarted: router.restarted,
          routerSkipped: router.skipped ?? null,
        }
      }
      return { nextIndex: next.index }
    }

    // Every usable key was tried once in this request: hand the client back
    // the upstream limit it already got, with nothing recorded.
    if (reason === "quota") return { nextIndex: null }

    // Rate limits clear quickly: give the pool one fresh pass, but never retry
    // the key that just failed.
    const retryIndex = await clearCooldowns(fromIndex, cfg.retryAfterMs)
    const retryData = await loadAccounts()
    const sync = await syncActiveToCli(retryIndex)
    if (!sync.ok) console.error(`[RECOVERY] CLI sync failed: ${sync.error}`)
    setRecoveryState({
      state: "retrying",
      fromIndex,
      fromEmail,
      toIndex: retryIndex,
      toEmail: retryData.accounts[retryIndex]?.email ?? null,
    })
    console.log(`[RECOVERY] rate pool exhausted; cleared cooldowns, retry key ${retryIndex}`)
    return { nextIndex: retryIndex }
  })
}

// ---------- Router-level boss recovery ----------

const ROUTER_STATE_FILE = process.env.ROUTER_STATE_FILE || join(CONFIG_DIR, "router-restart.json")

interface RouterRecoveryResult {
  restarted: boolean
  networkReady: boolean | null
  skipped?: string
  activeIndex?: number
}

let routerRecoveryPromise: Promise<RouterRecoveryResult> | null = null

async function readRouterStateFile(): Promise<{ lastRestartAt: string | null; lastError: string | null }> {
  try {
    const raw = (await readFile(ROUTER_STATE_FILE, "utf8")).replace(/^\uFEFF/, "")
    const parsed: any = JSON.parse(raw)
    return {
      lastRestartAt: typeof parsed?.lastRestartAt === "string" ? parsed.lastRestartAt : null,
      lastError: typeof parsed?.lastError === "string" ? parsed.lastError : null,
    }
  } catch {
    return { lastRestartAt: null, lastError: null }
  }
}

let routerStateQueue: Promise<unknown> = Promise.resolve()
let routerStateWriteSeq = 0

function persistRouterState(patch: { lastRestartAt?: string | null; lastError?: string | null }): Promise<void> {
  // Serialize writes: dispatch and completion can land in the same millisecond,
  // and a shared tmp name would make the second rename lose its source file.
  const run = routerStateQueue.then(async () => {
    try {
      const prev = await readRouterStateFile()
      const next = { ...prev, ...patch }
      routerStateWriteSeq += 1
      const tmp = `${ROUTER_STATE_FILE}.tmp-${process.pid}-${Date.now()}-${routerStateWriteSeq}`
      await writeFile(tmp, JSON.stringify(next, null, 2) + "\n", "utf8")
      await rename(tmp, ROUTER_STATE_FILE)
    } catch (e: any) {
      console.error("[ROUTER-STATE]", e?.message || e)
    }
  })
  routerStateQueue = run.catch(() => {})
  return run
}

async function lastRouterRestartMs(): Promise<number | null> {
  const values: number[] = []
  if (lastRouterRestartAt > 0) values.push(lastRouterRestartAt)
  if (recoveryState.routerRestartAt) {
    const t = Date.parse(recoveryState.routerRestartAt)
    if (Number.isFinite(t)) values.push(t)
  }
  const persisted = await readRouterStateFile()
  if (persisted.lastRestartAt) {
    const t = Date.parse(persisted.lastRestartAt)
    if (Number.isFinite(t)) values.push(t)
  }
  return values.length ? Math.max(...values) : null
}

async function probeUpstream(): Promise<boolean> {
  try {
    const res = await fetch(`${OPENCODE_UPSTREAM}/models`, {
      method: "GET",
      signal: AbortSignal.timeout(8_000),
    })
    return res.status > 0
  } catch {
    return false
  }
}

async function waitForUpstream(cfg: RecoveryConfig, deadline: number): Promise<boolean> {
  const interval = Math.max(250, cfg.reconnectProbeMs || cfg.networkProbeMs || 5_000)
  while (Date.now() < deadline) {
    if (await probeUpstream()) return true
    const remaining = deadline - Date.now()
    if (remaining <= 0) break
    await Bun.sleep(Math.min(interval, remaining))
  }
  return false
}

async function clearCooldownsAfterIpChange(): Promise<number> {
  const data = await loadAccounts()
  if (!data.accounts.length) return -1
  const activeIndex = await clearAllCooldowns()
  const sync = await syncActiveToCli(activeIndex)
  if (!sync.ok) console.error(`[RECOVERY] CLI sync failed: ${sync.error}`)
  console.log(`[ROUTER-RECOVERY] cleared key cooldowns after IP change; active index ${activeIndex}`)
  return activeIndex
}

async function triggerRouterControl(cfg: RecoveryConfig, reason: string, fromIndex = -1): Promise<RouterRecoveryResult> {
  if (routerRecoveryPromise) return routerRecoveryPromise
  routerRecoveryPromise = (async (): Promise<RouterRecoveryResult> => {
    if (routerRestartRunning) return { restarted: false, networkReady: null, skipped: "manual restart in progress" }
    const last = await lastRouterRestartMs()
    if (last !== null && Date.now() - last < cfg.routerRestartCooldownMs) {
      console.log(`[ROUTER-RECOVERY] skipped: cooldown until ${new Date(last + cfg.routerRestartCooldownMs).toISOString()}`)
      return { restarted: false, networkReady: null, skipped: "cooldown" }
    }

    const startedAt = Date.now()
    setRecoveryState({
      state: "router-restarting",
      reason,
      routerRestartAt: new Date(startedAt).toISOString(),
      routerAttempts: recoveryState.routerAttempts + 1,
      routerLastError: null,
      networkReady: false,
      lastError: `${reason}; restarting router`,
      nextRetryAt: startedAt + cfg.routerRestartEstimateMs,
    })
    console.log(`[ROUTER-RECOVERY] restarting router (${reason})`)

    try {
      await runRouterRestart(false)
      if (routerRestart.state !== "done") {
        const error = routerRestart.error || "router restart failed"
        setRecoveryState({
          state: "exhausted",
          routerLastError: error,
          networkReady: false,
          lastError: `router restart failed: ${error}`,
          nextRetryAt: Date.now() + cfg.routerRestartCooldownMs,
        })
        return { restarted: false, networkReady: false }
      }

      const activeIndex = await clearCooldownsAfterIpChange()
      setRecoveryState({
        state: "waiting-network",
        networkReady: false,
        networkCheckedAt: null,
        nextRetryAt: Date.now() + Math.max(250, cfg.reconnectProbeMs || cfg.networkProbeMs),
      })
      if (!cfg.holdForReconnect) {
        setRecoveryState({ state: "retrying", networkReady: null, nextRetryAt: null, lastError: null })
        return { restarted: true, networkReady: null, activeIndex }
      }

      // Keep the boss request under Bun's 255s idleTimeout. The restart is
      // awaited above, so cap the post-restart hold at 240s from the trigger.
      const holdDeadline = Math.min(Date.now() + cfg.reconnectHoldMs, startedAt + 240_000)
      const ready = await waitForUpstream(cfg, holdDeadline)
      if (ready) {
        setRecoveryState({
          state: "retrying",
          networkReady: true,
          networkCheckedAt: new Date().toISOString(),
          nextRetryAt: null,
          lastError: null,
        })
        console.log("[ROUTER-RECOVERY] network ready; retrying on the new key")
        return { restarted: true, networkReady: true, activeIndex }
      }

      setRecoveryState({
        state: "exhausted",
        networkReady: false,
        networkCheckedAt: new Date().toISOString(),
        lastError: "network not ready after router restart",
        nextRetryAt: Date.now() + cfg.rateLimitCooldownMs,
      })
      console.error("[ROUTER-RECOVERY] network still down after restart wait")
      return { restarted: true, networkReady: false, activeIndex }
    } catch (e: any) {
      const message = e?.message || String(e)
      console.error("[ROUTER-RECOVERY]", message)
      setRecoveryState({
        state: "exhausted",
        routerLastError: message,
        networkReady: false,
        lastError: `router recovery error: ${message}`,
        nextRetryAt: Date.now() + cfg.routerRestartCooldownMs,
      })
      return { restarted: false, networkReady: false }
    }
  })()
  try {
    return await routerRecoveryPromise
  } finally {
    routerRecoveryPromise = null
  }
}

async function proxyWithRecovery(req: Request, subPath: string, upstreamBase = OPENCODE_UPSTREAM): Promise<Response> {
  const cfg = await loadRecoveryConfig()
  // With hold-for-reconnect the client waits for the WAN instead of being
  // answered from the short fail-fast gate.
  if (!cfg.holdForReconnect) {
    const offline = upstreamOfflineResponse()
    if (offline) return offline
  }
  const body = req.method !== "GET" && req.method !== "HEAD" ? await req.clone().text() : null
  const gate = classifyRequest(req.headers, subPath, body, cfg)
  const boss = gate.role === "aux" ? false : cfg.bossOnly ? gate.role === "boss" : true
  setRecoveryState({ boss, gate: gate.reason, role: gate.role, persona: gate.persona, agent: gate.agent })
  if (process.env.RECOVERY_DEBUG === "1") {
    console.log(
      `[RECOVERY] /v1/${subPath} role=${gate.role} boss=${boss} gate=${gate.reason} ` +
      `persona=${gate.persona || "-"} agent=${gate.agent || "-"} ` +
      `session=${req.headers.get("x-opencode-session-id") ? "y" : "n"} ` +
      `parent=${req.headers.get("x-opencode-parent-session-id") ? "y" : "n"} enabled=${cfg.enabled}`,
    )
  }
  let data = await loadAccounts()
  let currentIdx = data.activeIndex
  let lastResponse: Response | null = null
  let lastError: string | null = null
  let retryAfterOverride: number | null = null
  // One pass over the pool even when the operator kept the old default: a
  // healthy key later in the list must still be reachable.
  const usableCount = data.accounts.filter((acc: any) => acc.enabled && acc.apiKey).length
  const maxAttempts = Math.max(1, Math.min(25, Math.max(cfg.maxAttempts, usableCount)))

  for (let attempt = 0; attempt < maxAttempts; attempt++) {
    const account = data.accounts[currentIdx]
    if (!account?.apiKey) break
    let upstreamRes: Response
    const upstreamInit: RequestInit = {
      method: req.method,
      headers: {
        ...upstreamHeaders(req),
        Authorization: `Bearer ${account.apiKey}`,
        "User-Agent": "opencode/1.18.31",
      },
      body,
    }
    // fetchUpstreamWithRetry owns the connect timeout and, on a transport
    // failure, holds the request while probing for the network to return.
    // The client's abort signal stops the hold when the TUI cancels.
    const firstTry = await fetchUpstreamWithRetry(`${upstreamBase}/${subPath}`, upstreamInit, {
      cfg,
      clientSignal: req.signal,
    })
    if (firstTry.res) {
      upstreamRes = firstTry.res
      clearUpstreamOffline()
    } else {
      lastError = firstTry.error || "transport error"
      // A transport failure can clear on its own; don't park the client for the
      // full rate-limit retry-after before it is allowed to try again.
      retryAfterOverride = Math.min(cfg.retryAfterMs, 3_000)
      console.error(`[RECOVERY] transport error after retries: ${lastError}`)
      if (firstTry.offline) {
        const fast = upstreamOfflineResponse()
        if (fast) return fast
      }
      break
    }

    if (upstreamRes.ok) {
      await touchAccount(currentIdx)
      releaseQuotaKey(currentIdx)
      const fresh = await loadAccounts()
      await writeActiveAccount(fresh)
      setRecoveryState({ state: "idle", attempt: 0, lastError: null })
      return cleanProxyResponse(upstreamRes)
    }

    const text = await readLimitText(upstreamRes)
    const kind = limitClass(upstreamRes.status, text)
    if (kind === "other") return cleanProxyResponse(upstreamRes)
    lastResponse = upstreamRes

    if (kind === "dead") {
      if (!failoverAllowed(gate.role, cfg.deadKeyFailover)) {
        return cleanProxyResponse(upstreamRes)
      }
      console.log(`[RECOVERY] key ${currentIdx} (${account.email}) dead: ${upstreamRes.status}`)
      const nextIdx = await withRecoveryLock(() => switchKey(currentIdx, cfg.deadCooldownMs, "dead"))
      if (nextIdx === null) break
      currentIdx = nextIdx
      data = await loadAccounts()
      continue
    }

    if (kind === "server") {
      if (!failoverAllowed(gate.role, cfg.transientKeyFailover)) {
        return cleanProxyResponse(upstreamRes)
      }
      console.log(`[RECOVERY] key ${currentIdx} (${account.email}) upstream ${upstreamRes.status} — switching key`)
      const nextIdx = await withRecoveryLock(() => switchKey(currentIdx, cfg.rateLimitCooldownMs, "server-error"))
      if (nextIdx === null) break
      currentIdx = nextIdx
      data = await loadAccounts()
      continue
    }

    const quota = /freeusagelimiterror|free usage limit|free usage exceeded|usage limit|quota/i.test(text)
    if (gate.role === "aux" || !cfg.enabled) {
      return cleanProxyResponse(upstreamRes)
    }
    // Automatic key switching is removed: a free-usage limit (or plain rate
    // limit) is passed straight back to the client for every role, boss and
    // workers included. The active key stays put.
    if (!quota) {
      return cleanProxyResponse(upstreamRes)
    }
    console.log(`[RECOVERY] ${gate.role} quota limit on key ${currentIdx} (${account.email}) — pass-through`)
    return cleanProxyResponse(upstreamRes)
  }

  // A walked pool is not an "exhausted" incident: return the upstream response
  // untouched and leave the recovery state idle instead of recording a reason.
  if (lastResponse && lastError === null) {
    setRecoveryState({ state: "idle", attempt: 0, lastError: null })
  }
  const retryAfterMs = retryAfterOverride ?? cfg.retryAfterMs
  const retryAfter = String(Math.max(1, Math.ceil(retryAfterMs / 1000)))
  if (lastResponse) {
    const cleaned = cleanProxyResponse(lastResponse)
    const headers = new Headers(cleaned.headers)
    headers.set("retry-after", retryAfter)
    return new Response(cleaned.body, {
      status: cleaned.status,
      statusText: cleaned.statusText,
      headers,
    })
  }
  const status = lastError ? 502 : 503
  return new Response(
    JSON.stringify({
      error: {
        type: lastError ? "recovery_transport_error" : "recovery_exhausted",
        message: lastError ?? "all keys limited",
        retry_after: Number(retryAfter),
      },
    }),
    { status, headers: { "content-type": "application/json", "retry-after": retryAfter } },
  )
}

// ---- Auto-loop supervisor (opencode rate-limit recovery) ----

const AUTOLOOP_DIR = process.env.AUTOLOOP_DIR || "C:\\xampp\\htdocs\\opencode-cli\\autoloop"

const AUTOLOOP_CONFIG = process.env.AUTOLOOP_CONFIG || join(AUTOLOOP_DIR, "config.json")

const AUTOLOOP_PID = join(AUTOLOOP_DIR, "autoloop.pid")


let autoLoop: { proc: any; pid: number; startedAt: number; configPath: string } | null = null


function pidAlive(pid: number): boolean {

  try { process.kill(pid, 0); return true } catch { return false }

}


async function getAutoLoop() {

  if (autoLoop && autoLoop.proc && autoLoop.proc.exitCode !== null) autoLoop = null

  if (!autoLoop) {

    try {

      const pid = parseInt((await readFile(AUTOLOOP_PID, "utf-8")).trim(), 10)

      if (Number.isFinite(pid) && pidAlive(pid)) autoLoop = { proc: null, pid, startedAt: 0, configPath: AUTOLOOP_CONFIG }

    } catch { /* no pid file */ }

  }

  return autoLoop

}



// ---------- PLDT router restart + Wi-Fi reconnect ----------

const ROUTER_BASE_URL = (process.env.ROUTER_BASE_URL || "https://192.168.1.1").replace(/\/+$/, "")

const ROUTER_USERNAME = process.env.ROUTER_USERNAME || "admin"

const ROUTER_CREDENTIALS_FILE =

  process.env.ROUTER_CREDENTIALS_FILE || join(CONFIG_DIR, "router-credentials.json")

async function loadRouterPassword(): Promise<string> {

  const fromEnv = process.env.ROUTER_PASSWORD?.trim()

  if (fromEnv) return fromEnv

  let raw: string

  try {

    raw = await readFile(ROUTER_CREDENTIALS_FILE, "utf8")

  } catch {

    throw new Error(

      `router password not configured: set ROUTER_PASSWORD or create ${ROUTER_CREDENTIALS_FILE}`,

    )

  }

  let parsed: unknown

  try {

    parsed = JSON.parse(raw)

  } catch {

    throw new Error(`router credentials file is not valid JSON: ${ROUTER_CREDENTIALS_FILE}`)

  }

  const password =

    parsed && typeof parsed === "object" && typeof (parsed as { password?: unknown }).password === "string"

      ? (parsed as { password: string }).password.trim()

      : ""

  if (!password) {

    throw new Error(`router credentials file has no password: ${ROUTER_CREDENTIALS_FILE}`)

  }

  return password

}

const ROUTER_WIFI_SSID = process.env.ROUTER_WIFI_SSID || ""

const ROUTER_WIFI_DISABLED = process.env.ROUTER_WIFI_DISABLE === "1"

const ROUTER_RESTART_COOLDOWN_MS = Number(process.env.ROUTER_RESTART_COOLDOWN_MS || 60_000)

const ROUTER_RESTART_BODY = z
  .object({
    confirm: z.literal(true),
    dryRun: z.boolean().optional(),
  })
  .strict()

type RouterPhase = "idle" | "login" | "restart-post" | "wifi-wait" | "wifi-connect" | "router-wait" | "done" | "failed"

interface RouterRestartState {
  state: "idle" | "running" | "done" | "failed"
  phase: RouterPhase
  startedAt: string | null
  finishedAt: string | null
  error: string | null
  dryRun: boolean
  ssid: string | null
  steps: string[]
}

let routerRestart: RouterRestartState = {
  state: "idle",
  phase: "idle",
  startedAt: null,
  finishedAt: null,
  error: null,
  dryRun: false,
  ssid: null,
  steps: [],
}

let routerRestartRunning = false

let lastRouterRestartAt = 0

async function routerFetch(path: string, init: RequestInit = {}, cookie?: string, timeoutMs = 15_000): Promise<Response> {
  const headers = new Headers(init.headers)
  headers.set(
    "user-agent",
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
  )
  if (!headers.has("referer")) headers.set("referer", ROUTER_BASE_URL + "/")
  if (cookie) headers.set("cookie", cookie)
  return fetch(ROUTER_BASE_URL + path, {
    ...init,
    headers,
    signal: AbortSignal.timeout(timeoutMs),
    ...(ROUTER_BASE_URL.startsWith("https://") ? { tls: { rejectUnauthorized: false } } : {}),
  } as any)
}

async function routerLogin(): Promise<string> {
  const rand = await routerFetch("/asp/GetRandCount.asp", { method: "POST" })
  const token = (await rand.text()).replace(/^\uFEFF/, "").trim()
  if (!rand.ok || !/^[0-9a-f]{16,}$/i.test(token)) {
    throw new Error(`router token endpoint failed (HTTP ${rand.status})`)
  }
  const password = await loadRouterPassword()
  const body = new URLSearchParams({
    UserName: ROUTER_USERNAME,
    PassWord: Buffer.from(password, "utf8").toString("base64"),
    Language: "english",
    "x.X_HW_Token": token,
  })
  const res = await routerFetch("/login.cgi", {
    method: "POST",
    headers: {
      "content-type": "application/x-www-form-urlencoded",
      cookie: "Cookie=body:Language:english:id=-1",
    },
    body,
  })
  const setCookie = res.headers.get("set-cookie") || ""
  const match = setCookie.match(/Cookie=(sid=[^;]+)/)
  if (!res.ok || !match) throw new Error(`router login failed (HTTP ${res.status})`)
  return `Cookie=${match[1]}`
}

async function routerResetToken(cookie: string): Promise<string> {
  const res = await routerFetch("/html/ssmp/reset/reset.asp", {}, cookie)
  const html = await res.text()
  if (!res.ok) throw new Error(`router restart page failed (HTTP ${res.status})`)
  const match = html.match(/name=["']onttoken["'][^>]*value=["']([^"']+)["']/i)
  if (!match) throw new Error("router restart token not found (session rejected)")
  return match[1]
}

async function routerSendRestart(cookie: string, token: string): Promise<void> {
  const body = new URLSearchParams({ "x.X_HW_Token": token })
  try {
    const res = await routerFetch(
      "/set.cgi?x=InternetGatewayDevice.X_HW_DEBUG.SMP.DM.ResetBoard&RequestFile=html/ssmp/reset/reset.asp",
      {
        method: "POST",
        headers: {
          "content-type": "application/x-www-form-urlencoded",
          referer: ROUTER_BASE_URL + "/html/ssmp/reset/reset.asp",
        },
        body,
      },
      cookie,
    )
    if (res.status >= 400) throw new Error(`router restart command failed (HTTP ${res.status})`)
  } catch (e: any) {
    // The router drops the connection while rebooting; that is the expected outcome.
    if (/abort|timeout|fetch failed|socket|connection|reset/i.test(String(e?.message || e))) return
    throw e
  }
}

async function runNetsh(args: string[]): Promise<{ code: number; out: string }> {
  const proc = Bun.spawn(["netsh", ...args], { stdout: "pipe", stderr: "pipe", windowsHide: true } as any)
  const out = await new Response(proc.stdout).text()
  const err = await new Response(proc.stderr).text()
  const code = await proc.exited
  return { code, out: (out + "\n" + err).trim() }
}

interface WifiInfo {
  ssid: string | null
  state: string | null
  profile: string | null
}

async function wifiInfo(): Promise<WifiInfo> {
  const { out } = await runNetsh(["wlan", "show", "interfaces"])
  return {
    ssid: (out.match(/^\s*SSID\s*:\s*(.+)$/m) || [])[1]?.trim() || null,
    state: (out.match(/^\s*State\s*:\s*(.+)$/m) || [])[1]?.trim() || null,
    profile: (out.match(/^\s*Profile\s*:\s*(.+)$/m) || [])[1]?.trim() || null,
  }
}

async function wifiProfileFor(ssid: string): Promise<string> {
  const { out } = await runNetsh(["wlan", "show", "profiles"])
  const names = [...out.matchAll(/All User Profile\s*:\s*(.+)$/gm)].map((m) => m[1].trim()).filter(Boolean)
  return (
    names.find((n) => n.toLowerCase() === ssid.toLowerCase()) ||
    names.find((n) => /pldt/i.test(n)) ||
    ssid
  )
}

async function routerReachable(timeoutMs = 3_000): Promise<boolean> {
  try {
    const res = await routerFetch("/", { method: "GET" }, undefined, timeoutMs)
    return res.ok
  } catch {
    return false
  }
}

async function waitForRebootSignal(ssid: string, timeoutMs: number): Promise<boolean> {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    const [reachable, info] = await Promise.all([
      routerReachable(1_500),
      wifiInfo().catch(() => null),
    ])
    const wifiGone =
      !info ||
      info.state?.toLowerCase() !== "connected" ||
      (!!ssid && info.ssid?.toLowerCase() !== ssid.toLowerCase())
    if (!reachable || wifiGone) return true
    await Bun.sleep(2_000)
  }
  return false
}

async function reconnectWifi(ssid: string, timeoutMs: number, log: (msg: string) => void): Promise<void> {
  const profile = await wifiProfileFor(ssid)
  await runNetsh(["wlan", "disconnect"])
  const deadline = Date.now() + timeoutMs
  let attempt = 0
  let last = ""
  while (Date.now() < deadline) {
    attempt += 1
    const res = await runNetsh(["wlan", "connect", `name=${profile}`, `ssid=${ssid}`])
    last = res.out.split(/\r?\n/).filter(Boolean).slice(0, 2).join(" ")
    log(`wifi connect attempt ${attempt}: ${last || "no output"}`)
    const checkUntil = Math.min(deadline, Date.now() + 10_000)
    while (Date.now() < checkUntil) {
      await Bun.sleep(2_000)
      const info = await wifiInfo()
      if (info.state?.toLowerCase() === "connected" && info.ssid?.toLowerCase() === ssid.toLowerCase()) {
        log(`wifi associated on attempt ${attempt}`)
        return
      }
    }
    await Bun.sleep(2_000)
  }
  throw new Error(`Wi-Fi reconnect to ${ssid} timed out after ${attempt} attempts (${last || "no response"})`)
}

async function waitForRouter(timeoutMs: number): Promise<void> {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    try {
      const res = await routerFetch("/", { method: "GET" }, undefined, 3_000)
      if (res.ok) return
    } catch {}
    await Bun.sleep(3_000)
  }
  throw new Error("router did not come back online")
}

async function runRouterRestart(dryRun: boolean): Promise<void> {
  routerRestartRunning = true
  routerRestart = {
    state: "running",
    phase: "login",
    startedAt: new Date().toISOString(),
    finishedAt: null,
    error: null,
    dryRun,
    ssid: null,
    steps: [],
  }
  const step = (msg: string) => {
    routerRestart.steps.push(`${new Date().toISOString()} ${msg}`)
    if (routerRestart.steps.length > 40) routerRestart.steps.shift()
  }
  try {
    let ssid = ""
    if (!ROUTER_WIFI_DISABLED) {
      const info = await wifiInfo().catch(() => ({ ssid: null, state: null, profile: null }))
      ssid = ROUTER_WIFI_SSID || info.ssid || ""
      routerRestart.ssid = ssid || null
      step(`wifi before: state=${info.state || "?"} ssid=${info.ssid || "?"}`)
    } else {
      step("wifi reconnect disabled")
    }
    const cookie = await routerLogin()
    step("router login ok")
    const token = await routerResetToken(cookie)
    step("restart token acquired")
    if (dryRun) {
      routerRestart.state = "done"
      routerRestart.phase = "done"
      routerRestart.finishedAt = new Date().toISOString()
      step("dry run: restart not sent")
      return
    }
    routerRestart.phase = "restart-post"
    await routerSendRestart(cookie, token)
    lastRouterRestartAt = Date.now()
    void persistRouterState({ lastRestartAt: new Date(lastRouterRestartAt).toISOString(), lastError: null })
    step("restart command sent")
    if (!ROUTER_WIFI_DISABLED) {
      routerRestart.phase = "wifi-wait"
      const rebootSeen = await waitForRebootSignal(ssid, 90_000)
      step(rebootSeen ? "reboot signal observed" : "no reboot signal within 90s")
      if (!rebootSeen) throw new Error("router did not reboot (no drop/unreachable signal)")
      if (ssid) {
        routerRestart.phase = "wifi-connect"
        step(`waiting for ${ssid} to return (up to 180s)`)
        await reconnectWifi(ssid, 180_000, step)
        step(`wifi reconnected to ${ssid}`)
      } else {
        step("no wifi ssid detected; reconnect skipped")
      }
    }
    routerRestart.phase = "router-wait"
    await waitForRouter(180_000)
    step("router back online")
    if (!ROUTER_WIFI_DISABLED && ssid) {
      const finalWifi = await wifiInfo().catch(() => null)
      if (finalWifi?.state?.toLowerCase() !== "connected" || finalWifi?.ssid?.toLowerCase() !== ssid.toLowerCase()) {
        throw new Error(`router is back but Wi-Fi is not connected to ${ssid}`)
      }
      await Bun.sleep(5_000)
      const stableWifi = await wifiInfo().catch(() => null)
      if (stableWifi?.state?.toLowerCase() !== "connected" || stableWifi?.ssid?.toLowerCase() !== ssid.toLowerCase()) {
        throw new Error(`Wi-Fi dropped right after reconnect (${ssid})`)
      }
      step(`wifi verified stable on ${ssid}`)
    }
    routerRestart.state = "done"
    routerRestart.phase = "done"
    routerRestart.finishedAt = new Date().toISOString()
    if (!dryRun && lastRouterRestartAt > 0) {
      void persistRouterState({ lastRestartAt: new Date(lastRouterRestartAt).toISOString(), lastError: null })
    }
  } catch (e: any) {
    routerRestart.state = "failed"
    routerRestart.phase = "failed"
    routerRestart.error = e?.message || String(e)
    routerRestart.finishedAt = new Date().toISOString()
    step(`failed: ${routerRestart.error}`)
    if (!dryRun) void persistRouterState({ lastError: routerRestart.error })
  } finally {
    routerRestartRunning = false
  }
}

const PORT = parseInt(process.env.DASHBOARD_PORT || "8099")



const server = Bun.serve({

  hostname: "127.0.0.1",

  port: PORT,

  // Key switching can take a few seconds; keep the reply alive through recovery.
  idleTimeout: 255,

  async fetch(req) {

    const url = new URL(req.url)

    const path = url.pathname

    const method = req.method

    if (method === "POST" || method === "PUT" || method === "PATCH" || method === "DELETE") {
      const origin = req.headers.get("origin")
      if (origin) {
        let originHost = ""
        try { originHost = new URL(origin).hostname } catch {}
        if (originHost !== "localhost" && originHost !== "127.0.0.1" && originHost !== "::1") {
          return jsonResponse({ ok: false, error: "cross-origin request rejected" }, 403)
        }
      }
    }



    // Serve dashboard HTML

    if (path === "/" || path === "/index.html") {

      const html = await readFile(join(import.meta.dir, "../public/index.html"), "utf-8")

      return new Response(html, {

        headers: { "Content-Type": "text/html; charset=utf-8" },

      })

    }



    // Browsers request /favicon.ico unprompted — answer 204 instead of 404

    // so the console stays clean. Real icon ships inline in index.html.

    if (path === "/favicon.ico") {

      return new Response(null, { status: 204 })

    }



    // API: Get active account (live)
    if (path === "/api/active" && method === "GET") {
      const data = await loadAccounts()
      const idx = data.activeIndex
      const acc = data.accounts?.[idx]
      return jsonResponse({
        ok: true,
        index: idx,
        email: acc?.email ?? null,
        maskedKey: acc?.apiKey ? maskKey(acc.apiKey) : null,
        updatedAt: new Date().toISOString(),
      })
    }

    // API: Boss auto-recovery status and configuration

    if (path === "/api/recovery/status" && method === "GET") {
      const cfg = await loadRecoveryConfig()
      return jsonResponse({
        ok: true,
        ...recoveryState,
        lastBoss: lastBossRecovery,
        lastRequest: lastRequestRecovery,
        config: {
          enabled: cfg.enabled,
          bossOnly: cfg.bossOnly,
          bossModels: cfg.bossModels,
          auxModels: cfg.auxModels,
          maxAttempts: cfg.maxAttempts,
          transientKeyFailover: cfg.transientKeyFailover,
          deadKeyFailover: cfg.deadKeyFailover,
          rateLimitCooldownMs: cfg.rateLimitCooldownMs,
          quotaCooldownMs: cfg.quotaCooldownMs,
          deadCooldownMs: cfg.deadCooldownMs,
          retryAfterMs: cfg.retryAfterMs,
          requestRecoveryBudgetMs: cfg.requestRecoveryBudgetMs,
          routerRestartOnLimit: cfg.routerRestartOnLimit,
          routerRestartCooldownMs: cfg.routerRestartCooldownMs,
          routerRestartEstimateMs: cfg.routerRestartEstimateMs,
          networkProbeMs: cfg.networkProbeMs,
          holdForReconnect: cfg.holdForReconnect,
          reconnectHoldMs: cfg.reconnectHoldMs,
          reconnectProbeMs: cfg.reconnectProbeMs,
        },
      })
    }

    if (path === "/api/recovery/config" && method === "POST") {
      const body: any = await req.json().catch(() => null)
      if (!body || typeof body !== "object") return jsonResponse({ ok: false, error: "invalid body" }, 400)
      const patch: Record<string, unknown> = {}
      for (const key of ["enabled", "bossOnly", "routerRestartOnLimit", "holdForReconnect"] as const) {
        if (typeof body[key] === "boolean") patch[key] = body[key]
      }
      for (const key of [
        "maxAttempts",
        "rateLimitCooldownMs",
        "quotaCooldownMs",
        "deadCooldownMs",
        "requestRecoveryBudgetMs",
        "retryAfterMs",
        "routerRestartCooldownMs",
        "routerRestartEstimateMs",
        "networkProbeMs",
        "reconnectHoldMs",
        "reconnectProbeMs",
      ] as const) {
        if (Number.isFinite(Number(body[key]))) patch[key] = Number(body[key])
      }
      for (const key of ["transientKeyFailover", "deadKeyFailover"] as const) {
        const value = String(body[key] || "").toLowerCase()
        if (value === "all" || value === "boss" || value === "off") patch[key] = value
      }
      if (Array.isArray(body.bossModels)) {
        patch.bossModels = body.bossModels.map((m: any) => String(m)).filter(Boolean)
      }
      if (Array.isArray(body.auxModels)) {
        patch.auxModels = body.auxModels.map((m: any) => String(m)).filter(Boolean)
      }
      const cfg = await saveRecoveryConfig(patch)
      return jsonResponse({ ok: true, config: cfg })
    }

    // Dry-run hook: exercise the boss router-recovery state machine without a
    // real quota. Requires RECOVERY_TEST_HOOKS=1; 404 otherwise.
    if (path === "/api/recovery/test-router" && method === "POST") {
      if (process.env.RECOVERY_TEST_HOOKS !== "1") {
        return jsonResponse({ ok: false, error: "test hooks disabled" }, 404)
      }
      const cfg = await loadRecoveryConfig()
      const result = await triggerRouterControl(cfg, "manual test hook")
      return jsonResponse({ ok: true, result, state: recoveryState })
    }

    // API: Get all accounts

    if (path === "/api/accounts" && method === "GET") {

      const data = await loadAccounts()

      const cliAuth = await loadCliAuth()

      const masked = {

        ...data,

        cliIndex: findCliKeyIndex(data.accounts, String(cliAuth?.opencode?.key || "")),

        accounts: data.accounts.map((a: any) => ({

          ...a,

          apiKey: maskKey(a.apiKey),

        })),

      }

      return jsonResponse(masked)

    }



    // --- REST CRUD over the key pool -------------------------------------

    // Stable id addressing: a delete no longer shifts every later account,

    // so concurrent edits cannot land on the wrong row.

    if (path === "/api/keys" || path.startsWith("/api/keys/")) {

      try {

        if (path === "/api/keys") {

          if (method === "GET") {

            const data = await loadAccounts()

            return jsonResponse({

              activeIndex: data.activeIndex,

              activeId: data.accounts[data.activeIndex]?.id ?? null,

              accounts: data.accounts.map(maskAccount),

            })

          }

          if (method === "POST") {

            const acc = await createAt(Number.MAX_SAFE_INTEGER, await req.json())

            return jsonResponse(maskAccount(acc), 201)

          }

          return jsonResponse({ error: `Method ${method} not allowed on /api/keys` }, 405)

        }



        const segments = path.slice("/api/keys/".length).split("/").filter(Boolean)

        const id = decodeURIComponent(segments[0])

        const action = segments[1]



        if (action) {

          if (method !== "POST") {

            return jsonResponse({ error: `Method ${method} not allowed on ${path}` }, 405)

          }

          if (action === "active") {

            const acc = await setActive(id)

            let v2: { activated: boolean; credentialID?: string; error?: string } | null = null

            try {

              const data = await loadAccounts()

              const idx = data.accounts.findIndex((a) => a.id === id)

              if (idx >= 0) {

                const sync = await syncActiveToCli(idx)

                v2 = sync.v2 ?? null

                if (!sync.ok) console.error("[AUTO-SYNC-CLI]", sync.error)

              }

            } catch (err: any) {

              console.error("[AUTO-SYNC-CLI]", err?.message)

            }

            return jsonResponse({ ...maskAccount(acc), v2 })

          }

          if (action === "toggle") return jsonResponse(maskAccount(await toggle(id)))

          return jsonResponse({ error: `Unknown action "${action}"` }, 404)

        }



        if (method === "GET") {

          const data = await loadAccounts()

          const acc = data.accounts.find((a) => a.id === id)

          if (!acc) return jsonResponse({ error: `No account with id ${id}` }, 404)

          return jsonResponse(maskAccount(acc))

        }

        if (method === "PUT" || method === "PATCH") {

          const patch = await req.json()

          const acc = await update(id, patch)

          // Editing the active account's key or email must reach the running
          // CLI (auth.json + v2 service credential) at once; otherwise the
          // next request keeps using the old key until a restart.

          let sync: Awaited<ReturnType<typeof syncActiveToCli>> | null = null

          if (patch && (patch.apiKey !== undefined || patch.email !== undefined)) {

            const data = await loadAccounts()

            const idx = data.accounts.findIndex((a) => a.id === id)

            if (idx >= 0 && idx === data.activeIndex) {

              try {

                sync = await syncActiveToCli(idx, { importPrevious: patch.apiKey === undefined })

                if (!sync.ok) console.error("[AUTO-SYNC-CLI]", sync.error)

              } catch (err: any) {

                console.error("[AUTO-SYNC-CLI]", err?.message)

                sync = { ok: false, error: err?.message || String(err) }

              }

            }

          }

          return jsonResponse({

            ...maskAccount(acc),

            cliSynced: sync ? sync.ok : false,

            syncError: sync && !sync.ok ? sync.error ?? "CLI sync failed" : null,

            v2: sync?.v2 ?? null,

          })

        }

        if (method === "DELETE") {

          await remove(id)

          return new Response(null, { status: 204 })

        }

        return jsonResponse({ error: `Method ${method} not allowed on ${path}` }, 405)

      } catch (e: any) {

        const status = e instanceof StoreError ? e.status : 500

        if (status === 500) console.error("[CRUD]", e)

        return jsonResponse({ error: e?.message || "Internal error" }, status)

      }

    }



    // API: Use pool key in the opencode CLI — writes it into auth.json.

    // Takes effect after restarting the CLI. Unknown previous CLI keys are

    // imported into the pool first so nothing is ever lost.

    const cliMatch = path.match(/^\/api\/use-in-cli\/(\d+)$/)

    if (cliMatch && method === "POST") {

      const index = parseInt(cliMatch[1])

      try {

        const result = await syncActiveToCli(index)

        if (!result.ok) {
          return jsonResponse({ ok: false, error: result.error || "CLI sync failed" }, 400)
        }

        return jsonResponse({ ok: true, email: result.email, imported: result.imported, restartRequired: !result.v2?.activated, v2: result.v2 ?? null })

      } catch (e: any) {

        return jsonResponse({ ok: false, error: e?.message || "CLI sync failed" }, 400)

      }

    }



    // Legacy index-addressed routes. Thin adapters over the locked store so the

    // existing UI keeps working without bypassing the write mutex.

    const selectMatch = path.match(/^\/api\/select\/(\d+)$/)

    if (selectMatch && method === "POST") {

      try {

        const index = parseInt(selectMatch[1])

        await setActiveAt(index)

        const sync = await syncActiveToCli(index)

        if (!sync.ok) console.error("[AUTO-SYNC-CLI]", sync.error)

        return jsonResponse({ ok: true, cliSynced: sync.ok, v2: sync.v2 ?? null })

      } catch (e: any) {

        return jsonResponse({ error: e?.message || "Invalid index" }, e instanceof StoreError ? e.status : 400)

      }

    }



    const toggleMatch = path.match(/^\/api\/toggle\/(\d+)$/)

    if (toggleMatch && method === "POST") {

      try {

        const acc = await toggleAt(parseInt(toggleMatch[1]))

        return jsonResponse({ ok: true, enabled: acc.enabled })

      } catch (e: any) {

        return jsonResponse({ error: e?.message || "Invalid index" }, e instanceof StoreError ? e.status : 400)

      }

    }



    const removeMatch = path.match(/^\/api\/remove\/(\d+)$/)

    if (removeMatch && method === "DELETE") {

      try {

        await removeAt(parseInt(removeMatch[1]))

        return jsonResponse({ ok: true })

      } catch (e: any) {

        return jsonResponse({ error: e?.message || "Invalid index" }, e instanceof StoreError ? e.status : 400)

      }

    }



    // API: Add key (legacy index-era entry point; delegates to the locked store)

    if (path === "/api/add" && method === "POST") {

      const { email, apiKey } = await req.json()

      try {

        await create({ email, apiKey })

        return jsonResponse({ ok: true })

      } catch (e: any) {

        return jsonResponse({ error: e?.message || "Add failed" }, e instanceof StoreError ? e.status : 400)

      }

    }



    // API: Test key

    const testMatch = path.match(/^\/api\/test\/(\d+)$/)

    if (testMatch && method === "POST") {

      const index = parseInt(testMatch[1])

      const data = await loadAccounts()

      if (index < 0 || index >= data.accounts.length) {

        return jsonResponse({ ok: false, error: "Invalid index" })

      }

      const account = data.accounts[index]

      const start = Date.now()

      try {

        const res = await fetch("https://opencode.ai/zen/v1/models", {

          headers: {

            Authorization: `Bearer ${account.apiKey}`,

            "User-Agent": "opencode/1.18.31",

          },

          signal: AbortSignal.timeout(10000),

        })

        const latency = Date.now() - start

        if (res.ok) {

          account.quota = {

            status: "online",

            latency,

            modelsCount: 74,

            lastChecked: Date.now(),

          }

          // A healthy probe clears any stale dead/cooldown marker from an
          // earlier failover so the tag matches the Test result.
          account.status = "active"

          account.cooldownUntil = 0

          await saveAccounts(data)

          return jsonResponse({ ok: true, latency })

        }

        return jsonResponse({ ok: false, error: `HTTP ${res.status}` })

      } catch (err: any) {

        return jsonResponse({ ok: false, error: err.message })

      }

    }



    // API: Get usage stats

    if (path === "/api/usage" && method === "GET") {

      const usage = await loadUsage()

      const data = await loadAccounts()

      

      const stats = data.accounts.map((_: any, i: number) => ({

        keyIndex: i,

        ...getUsageStats(i, usage),

      }))

      

      return jsonResponse({ stats, lastReset: usage.lastReset })

    }



    // API: Get Go usage (for Go subscribers)

    if (path === "/api/go-usage" && method === "GET") {

      const data = await loadAccounts()

      const activeKey = data.accounts[data.activeIndex]

      if (!activeKey) {

        return jsonResponse({ error: "No active key" }, 400)

      }

      const goUsage = await getGoUsage(activeKey.apiKey)

      return jsonResponse({ goUsage })

    }



    // API: Auto-loop supervisor

    if (path === "/api/autoloop/status" && method === "GET") {

      const st = await getAutoLoop()

      return jsonResponse({

        running: !!st,

        pid: st?.pid ?? null,

        startedAt: st?.startedAt || null,

        config: st?.configPath || AUTOLOOP_CONFIG,

      })

    }


    if (path === "/api/autoloop/start" && method === "POST") {

      const st = await getAutoLoop()

      if (st) return jsonResponse({ ok: false, error: "already running", pid: st.pid }, 409)

      const body: any = await req.json().catch(() => null)

      const requested = typeof body?.config === "string" ? body.config : ""

      const safeName = /^config[\w.-]*\.json$/.test(requested) ? requested : "config.json"

      const configPath = join(AUTOLOOP_DIR, safeName)

      try {

        const proc = Bun.spawn(["node", "supervisor.mjs", configPath], {

          cwd: AUTOLOOP_DIR,

          stdin: "ignore",

          stdout: "ignore",

          stderr: "ignore",

        })

        autoLoop = { proc, pid: proc.pid, startedAt: Date.now(), configPath }

        await writeFile(AUTOLOOP_PID, String(proc.pid)).catch(() => {})

        proc.exited.then(() => {

          if (autoLoop?.pid === proc.pid) autoLoop = null

          unlink(AUTOLOOP_PID).catch(() => {})

        })

        return jsonResponse({ ok: true, pid: proc.pid, startedAt: autoLoop.startedAt })

      } catch (err: any) {

        return jsonResponse({ ok: false, error: err?.message ?? String(err) }, 500)

      }

    }


    if (path === "/api/autoloop/stop" && method === "POST") {

      const st = await getAutoLoop()

      if (!st) return jsonResponse({ ok: true, running: false, note: "not running" })

      const pid = st.pid

      try {

        const killer = Bun.spawn(["taskkill", "/PID", String(pid), "/T", "/F"], { stdout: "ignore", stderr: "ignore" })

        await killer.exited

      } catch { /* fall through */ }

      try { st.proc?.kill?.() } catch { /* ignore */ }

      autoLoop = null

      unlink(AUTOLOOP_PID).catch(() => {})

      return jsonResponse({ ok: true, running: false, pid })

    }


    // API: Refresh all keys

    if (path === "/api/refresh" && method === "POST") {

      const data = await loadAccounts()

      await Promise.allSettled(

        data.accounts.map(async (account: any) => {

          const start = Date.now()

          try {

            const res = await fetch("https://opencode.ai/zen/v1/models", {

              headers: {

                Authorization: `Bearer ${account.apiKey}`,

                "User-Agent": "opencode/1.18.31",

              },

              signal: AbortSignal.timeout(10000),

            })

            const latency = Date.now() - start

            account.quota = {

              status: res.ok ? "online" : "error",

              latency,

              modelsCount: 74,

              lastChecked: Date.now(),

            }

          } catch {

            account.quota = {

              status: "offline",

              latency: 0,

              modelsCount: 0,

              lastChecked: Date.now(),

            }

          }

        }),

      )

      await saveAccounts(data)

      return jsonResponse({ ok: true })

    }



    // Failover Proxy: /v1/* → upstream with auto key rotation on 429/503

    // API: PLDT router status + restart/reconnect
    if (path === "/api/router/status" && method === "GET") {
      let reachable = false
      let latency = 0
      try {
        const start = Date.now()
        const res = await routerFetch("/", { method: "GET" }, undefined, 3_000)
        reachable = res.ok
        latency = Date.now() - start
      } catch {}
      const wifi = ROUTER_WIFI_DISABLED
        ? { ssid: null, state: "disabled", profile: null }
        : await wifiInfo().catch(() => ({ ssid: null, state: null, profile: null }))
      return jsonResponse({
        ok: true,
        baseUrl: ROUTER_BASE_URL,
        username: ROUTER_USERNAME,
        reachable,
        latency,
        wifi,
        restart: routerRestart,
        cooldownMs: ROUTER_RESTART_COOLDOWN_MS,
      })
    }

    if (path === "/api/router/restart" && method === "POST") {
      const raw: unknown = await req.json().catch(() => null)
      const parsed = ROUTER_RESTART_BODY.safeParse(raw)
      if (!parsed.success) {
        return jsonResponse({ ok: false, code: "VALIDATION_FAILED", error: "confirm must be true" }, 400)
      }
      if (routerRestartRunning) {
        return jsonResponse({ ok: false, code: "CONFLICT", error: "restart already in progress" }, 409)
      }
      const dryRun = parsed.data.dryRun === true
      if (!dryRun) {
        const since = Date.now() - lastRouterRestartAt
        if (lastRouterRestartAt > 0 && since < ROUTER_RESTART_COOLDOWN_MS) {
          return jsonResponse(
            {
              ok: false,
              code: "RATE_LIMITED",
              error: `cooldown active (${Math.ceil((ROUTER_RESTART_COOLDOWN_MS - since) / 1000)}s)`,
            },
            429,
          )
        }
        lastRouterRestartAt = Date.now()
      }
      void (async () => {
        await runRouterRestart(dryRun)
        if (!dryRun && routerRestart.state === "done") {
          await clearCooldownsAfterIpChange()
        }
      })()
      return jsonResponse({ ok: true, started: true, dryRun, restart: routerRestart }, 202)
    }

    if (path.startsWith("/v1/")) {

      const subPath = path.slice(4) // Remove leading /v1/

      return proxyWithRecovery(req, subPath, resolveUpstreamBase(subPath, OPENCODE_UPSTREAM, JEV_UPSTREAM))

    }



    return new Response("Not Found", { status: 404 })

  },

})



console.log(`OpenCode Dashboard: http://localhost:${PORT}`)

