// Regression: a DNS failure must HOLD the TUI request while the WAN is down.
//
// The proxy used to fail fast with 503 upstream_offline after two transport
// attempts. That is what printed `getaddrinfo ENOTFOUND opencode.ai` in the
// TUI. The proxy now holds the request up to reconnectHoldMs, probing every
// reconnectProbeMs, and only answers once that bounded window expires.
import { mkdtemp, writeFile } from "fs/promises"
import { tmpdir } from "os"
import { join } from "path"

const KEY = "oc_test_hold_aaaaaaaaaaaaaaaaaa"
const BOSS_MODEL = "opencode/deepseek-v4.1-flash-free"
const DASH_PORT = 18124
const HOLD_MS = 1_500
const PROBE_MS = 200

let failures = 0
function check(cond: unknown, label: string, detail?: unknown) {
  if (cond) {
    console.log(`PASS ${label}`)
  } else {
    failures += 1
    console.error(`FAIL ${label}`, detail ?? "")
  }
}

const dir = await mkdtemp(join(tmpdir(), "oc-hold-deadline-"))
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
        id: "acct-hold",
        email: "hold@test",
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
await writeFile(configFile, JSON.stringify({ username: "hold@test" }))
await writeFile(usageFile, JSON.stringify({ accounts: {} }))
await writeFile(
  recoveryFile,
  JSON.stringify({
    enabled: true,
    bossOnly: true,
    maxAttempts: 2,
    requestRecoveryBudgetMs: 60_000,
    retryAfterMs: 15_000,
    holdForReconnect: true,
    reconnectHoldMs: HOLD_MS,
    reconnectProbeMs: PROBE_MS,
  }),
)

process.env.DASHBOARD_PORT = String(DASH_PORT)
// RFC 2606 reserved TLD: guaranteed NXDOMAIN, i.e. getaddrinfo ENOTFOUND.
process.env.OPENCODE_UPSTREAM = "http://offline.invalid"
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
      "x-opencode-session-id": "ses_hold_regression",
      "content-type": "application/json",
    },
    body: JSON.stringify({ model: BOSS_MODEL, messages: [{ role: "user", content: "ping" }] }),
  })
  const text = await res.text()
  return { status: res.status, text, retryAfter: res.headers.get("retry-after"), ms: performance.now() - started }
}

// The first request must wait out the hold window instead of returning at the
// first ENOTFOUND (which resolves in milliseconds).
const first = await call()
check(first.ms >= HOLD_MS - 250, `offline request held for the reconnect window (${first.ms.toFixed(0)}ms)`, first.ms)
check(first.status === 503, "after the hold it returns typed 503", `${first.status} ${first.text}`)
check(/upstream_offline/.test(first.text), "offline error stays typed upstream_offline", first.text)
check(Number(first.retryAfter) >= 1, "offline response carries retry-after", first.retryAfter)

// A request during the short offline gate must also hold, not fail fast.
const second = await call()
check(second.ms >= HOLD_MS - 250, `second offline request also holds (${second.ms.toFixed(0)}ms)`, second.ms)
check(second.status === 503, "second held request still returns 503", `${second.status} ${second.text}`)

console.log(failures === 0 ? "OFFLINE-HOLD-DEADLINE PASS" : `OFFLINE-HOLD-DEADLINE FAIL (${failures})`)
process.exit(failures === 0 ? 0 : 1)