// Resilience test for boss auto-recovery:
//   1. a transient upstream transport error (DNS/socket) is retried on the same
//      key instead of aborting recovery with state=exhausted
//   2. quota exhaustion walks each key once, records no exhaustion, and does
//      NOT retry the key that just failed
import { mkdtemp, readFile, writeFile } from "fs/promises"
import { tmpdir } from "os"
import { join } from "path"

const KEYS = [
  "oc_test_aaaaaaaaaaaaaaaaaaaa",
  "oc_test_bbbbbbbbbbbbbbbbbbbb",
  "oc_test_cccccccccccccccccccc",
]
const BOSS_MODEL = "opencode/deepseek-v4.1-flash-free"
const MODE_PORT = 18117
const DASH_PORT = 18116

let failures = 0
function check(cond: unknown, label: string, detail?: unknown) {
  if (cond) {
    console.log(`PASS ${label}`)
  } else {
    failures += 1
    console.error(`FAIL ${label}`, detail ?? "")
  }
}

const dir = await mkdtemp(join(tmpdir(), "oc-resilience-"))
const accountsFile = join(dir, "accounts.json")
const authFile = join(dir, "auth.json")
const configFile = join(dir, "opencode.jsonc")
const activeFile = join(dir, "active-account.json")
const usageFile = join(dir, "usage.json")
const recoveryFile = join(dir, "recovery.json")

await writeFile(
  accountsFile,
  JSON.stringify({
    version: 1,
    activeIndex: 0,
    accounts: KEYS.map((apiKey, i) => ({
      id: `acct-${i}`,
      email: `${String.fromCharCode(97 + i)}@test`,
      apiKey,
      enabled: true,
      addedAt: Date.now(),
      lastUsed: 0,
      status: "active",
      cooldownUntil: 0,
    })),
  }),
)
await writeFile(authFile, JSON.stringify({ opencode: { type: "api", key: KEYS[0] } }))
await writeFile(configFile, JSON.stringify({ username: "old@test" }))
await writeFile(
  recoveryFile,
  JSON.stringify({
    enabled: true,
    bossOnly: true,
    maxAttempts: 4,
    quotaCooldownMs: 43_200_000,
    rateLimitCooldownMs: 900_000,
    deadCooldownMs: 86_400_000,
    requestRecoveryBudgetMs: 60_000,
    retryAfterMs: 1_000,
  }),
)
await writeFile(usageFile, JSON.stringify({ accounts: {} }))

type Mode = "ok" | "flaky-once" | "all-quota"
let mode: Mode = "ok"
let flakyServed = 0
let quotaHits = 0
const quotaKeys: string[] = []

const mock = Bun.serve({
  port: MODE_PORT,
  async fetch(req) {
    const url = new URL(req.url)
    if (url.pathname === "/__mode") {
      mode = (url.searchParams.get("mode") || "ok") as Mode
      flakyServed = 0
      quotaHits = 0
      quotaKeys.length = 0
      return Response.json({ mode })
    }
    const key = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "")
    await req.text()
    if (mode === "flaky-once" && req.method === "POST") {
      if (flakyServed === 0) {
        flakyServed += 1
        // fetch() follows the redirect to a closed port -> ECONNREFUSED /
        // "Unable to connect", the exact failure seen in dashboard-err.log.
        return Response.redirect("http://127.0.0.1:1/void", 302)
      }
      return Response.json({ ok: true, servedBy: key, retriedAfterTransportError: true })
    }
    if (mode === "all-quota") {
      quotaHits += 1
      quotaKeys.push(key)
      return new Response(
        JSON.stringify({
          type: "error",
          error: { type: "FreeUsageLimitError", message: "Free usage limit reached. Resets in 12 hours." },
        }),
        { status: 429, headers: { "content-type": "application/json" } },
      )
    }
    return Response.json({ ok: true, servedBy: key })
  },
})

process.env.DASHBOARD_PORT = String(DASH_PORT)
process.env.OPENCODE_UPSTREAM = `http://127.0.0.1:${MODE_PORT}`
process.env.QUOTA_KEY_HOLD_MS = "0"
process.env.RECOVERY_DEBUG = "1"
process.env.ACCOUNTS_FILE = accountsFile
process.env.ACTIVE_ACCOUNT_FILE = activeFile
process.env.CLI_AUTH_FILE = authFile
process.env.OPENCODE_CONFIG_FILE = configFile
process.env.USAGE_FILE = usageFile
process.env.RECOVERY_CONFIG = recoveryFile

await import("../src/server.ts")
await Bun.sleep(150)

const base = `http://127.0.0.1:${DASH_PORT}`
const bossHeaders = {
  "x-opencode-session-id": "ses_boss_resilience",
  "content-type": "application/json",
}

async function call(headers: Record<string, string>, prompt = "ping") {
  const res = await fetch(`${base}/v1/chat/completions`, {
    method: "POST",
    headers,
    body: JSON.stringify({ model: BOSS_MODEL, messages: [{ role: "user", content: prompt }] }),
  })
  let json: any = null
  const text = await res.text()
  try { json = JSON.parse(text) } catch { /* plain text */ }
  return { res, text, json }
}

async function readJson(path: string) {
  return JSON.parse(await readFile(path, "utf8"))
}

// 1. Transient transport failure -> retry -> success on the SAME key.
await fetch(`http://127.0.0.1:${MODE_PORT}/__mode?mode=flaky-once`)
const r1 = await call(bossHeaders)
check(r1.res.status === 200, "transport error is retried and succeeds", r1.text)
check(r1.json?.servedBy === KEYS[0], "retry stayed on the same healthy key", r1.json)
const acc1 = await readJson(accountsFile)
check(acc1.activeIndex === 0, "transport retry did not burn a key switch", acc1.activeIndex)
const status1 = (await (await fetch(`${base}/api/recovery/status`)).json()) as any
check(status1.state === "idle", "recovery state is idle after transport retry", status1)

// 2. All keys quota-limited -> earliest reset reported, failed key not retried.
await fetch(`http://127.0.0.1:${MODE_PORT}/__mode?mode=all-quota`)
const r2 = await call(bossHeaders)
check(r2.res.status === 429, "all-quota returns 429", r2.res.status)
check(Number(r2.res.headers.get("retry-after")) <= 60, "client gets the normal retry-after", r2.res.headers.get("retry-after"))
const status2 = (await (await fetch(`${base}/api/recovery/status`)).json()) as any
check(status2.state !== "exhausted", "no exhausted state is recorded", status2.state)
const acc2 = await readJson(accountsFile)
check(
  acc2.accounts.every((a: any) => a.status === "active" && !a.cooldownUntil),
  "no key is recorded as exhausted",
  acc2.accounts.map((a: any) => `${a.email}:${a.status}:${a.cooldownUntil}`),
)
check(quotaHits === KEYS.length, "each key attempted once, no same-key retry", { quotaHits, quotaKeys })
check(new Set(quotaKeys).size === KEYS.length, "failed keys are distinct", quotaKeys)

mock.stop(true)
console.log(failures === 0 ? "RESILIENCE PASS" : `RESILIENCE FAIL (${failures})`)
process.exit(failures === 0 ? 0 : 1)
