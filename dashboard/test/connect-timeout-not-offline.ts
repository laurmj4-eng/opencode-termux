// Regression: a slow upstream must not be treated as an offline network.
//
// The proxy used to abort the upstream fetch after 30s and trip the offline
// circuit breaker on that same timeout. Every request then failed fast with
// 503 upstream_offline for the cooldown, so the TUI stopped mid-response and
// retried in waves. A connect timeout now only fails that one request.
import { mkdtemp, writeFile } from "fs/promises"
import { tmpdir } from "os"
import { join } from "path"

const KEY = "oc_test_slow_aaaaaaaaaaaaaaaaaa"
const BOSS_MODEL = "opencode/deepseek-v4.1-flash-free"
const UPSTREAM_PORT = 18122
const DASH_PORT = 18123
const CONNECT_TIMEOUT_MS = 1_000

let failures = 0
function check(cond: unknown, label: string, detail?: unknown) {
  if (cond) {
    console.log(`PASS ${label}`)
  } else {
    failures += 1
    console.error(`FAIL ${label}`, detail ?? "")
  }
}

let slow = true
let upstreamHits = 0

const mock = Bun.serve({
  port: UPSTREAM_PORT,
  async fetch(req) {
    upstreamHits += 1
    await req.text().catch(() => "")
    if (slow) await Bun.sleep(CONNECT_TIMEOUT_MS + 800)
    return Response.json({ ok: true, slow })
  },
})

const dir = await mkdtemp(join(tmpdir(), "oc-slow-upstream-"))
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
    accounts: [
      {
        id: "acct-slow",
        email: "slow@test",
        apiKey: KEY,
        enabled: true,
        addedAt: Date.now(),
        lastUsed: 0,
        status: "active",
        cooldownUntil: 0,
      },
    ],
  }),
)
await writeFile(authFile, JSON.stringify({ opencode: { type: "api", key: KEY } }))
await writeFile(configFile, JSON.stringify({ username: "slow@test" }))
await writeFile(usageFile, JSON.stringify({ accounts: {} }))
await writeFile(
  recoveryFile,
  JSON.stringify({
    enabled: true,
    bossOnly: true,
    maxAttempts: 2,
    requestRecoveryBudgetMs: 60_000,
    retryAfterMs: 15_000,
  }),
)

process.env.DASHBOARD_PORT = String(DASH_PORT)
process.env.OPENCODE_UPSTREAM = `http://127.0.0.1:${UPSTREAM_PORT}`
process.env.UPSTREAM_CONNECT_TIMEOUT_MS = String(CONNECT_TIMEOUT_MS)
// A long cooldown makes a stray gate trip unmistakable in the second call.
process.env.UPSTREAM_OFFLINE_COOLDOWN_MS = "60000"
process.env.ACCOUNTS_FILE = accountsFile
process.env.ACTIVE_ACCOUNT_FILE = activeFile
process.env.CLI_AUTH_FILE = authFile
process.env.OPENCODE_CONFIG_FILE = configFile
process.env.USAGE_FILE = usageFile
process.env.RECOVERY_CONFIG = recoveryFile

await import("../src/server.ts")
await Bun.sleep(150)

const base = `http://127.0.0.1:${DASH_PORT}`

async function call() {
  const started = performance.now()
  const res = await fetch(`${base}/v1/chat/completions`, {
    method: "POST",
    headers: {
      "x-opencode-session-id": "ses_slow_upstream",
      "content-type": "application/json",
    },
    body: JSON.stringify({ model: BOSS_MODEL, messages: [{ role: "user", content: "ping" }] }),
  })
  const text = await res.text()
  return { status: res.status, text, retryAfter: res.headers.get("retry-after"), ms: performance.now() - started }
}

// 1. Slow headers: the request fails once, at the connect timeout, typed as a
//    transport problem — never as an offline network.
const first = await call()
check(first.status !== 503, "slow upstream is not reported as offline", `${first.status} ${first.text}`)
check(!/upstream_offline/.test(first.text), "no upstream_offline envelope for a slow upstream", first.text)
check(first.ms >= CONNECT_TIMEOUT_MS - 100, `request waited for the connect timeout (${first.ms.toFixed(0)}ms)`, first.ms)
check(first.ms < CONNECT_TIMEOUT_MS + 5_000, `request gave up at the connect timeout (${first.ms.toFixed(0)}ms)`, first.ms)

// 2. The very next request must reach the now-healthy upstream; if the timeout
//    had tripped the circuit breaker this would be an instant 503.
const hitsBefore = upstreamHits
slow = false
const second = await call()
check(second.status === 200, "next request reaches the live upstream", `${second.status} ${second.text}`)
check(upstreamHits === hitsBefore + 1, "offline gate did not swallow the retry", { hitsBefore, upstreamHits })
check(second.ms < 2_000, `retry is not delayed by a cooldown (${second.ms.toFixed(0)}ms)`, second.ms)

mock.stop(true)
console.log(failures === 0 ? "CONNECT-TIMEOUT-NOT-OFFLINE PASS" : `CONNECT-TIMEOUT-NOT-OFFLINE FAIL (${failures})`)
process.exit(failures === 0 ? 0 : 1)
