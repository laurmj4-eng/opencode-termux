// Regression: when the network returns during the hold, the SAME request must
// complete successfully. That is the TUI staying in "working" until Wi-Fi
// reconnects instead of surfacing `getaddrinfo ENOTFOUND opencode.ai`.
import { mkdtemp, writeFile } from "fs/promises"
import { tmpdir } from "os"
import { join } from "path"

const KEY = "oc_test_reconnect_aaaaaaaaaaaaaa"
const BOSS_MODEL = "opencode/deepseek-v4.1-flash-free"
const DASH_PORT = 18126
const UPSTREAM_PORT = 18127
const HOLD_MS = 8_000
const PROBE_MS = 250
const RECONNECT_AT_MS = 1_200

let failures = 0
function check(cond: unknown, label: string, detail?: unknown) {
  if (cond) {
    console.log(`PASS ${label}`)
  } else {
    failures += 1
    console.error(`FAIL ${label}`, detail ?? "")
  }
}

let upstreamHits = 0
function startUpstream() {
  return Bun.serve({
    port: UPSTREAM_PORT,
    async fetch(req) {
      upstreamHits += 1
      await req.text().catch(() => "")
      return Response.json({ ok: true, afterHold: true })
    },
  })
}

const dir = await mkdtemp(join(tmpdir(), "oc-hold-reconnect-"))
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
        id: "acct-reconnect",
        email: "reconnect@test",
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
await writeFile(configFile, JSON.stringify({ username: "reconnect@test" }))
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
// Nothing is listening yet: the first probes fail with ECONNREFUSED, which is
// the same transport class as a dropped Wi-Fi link.
process.env.OPENCODE_UPSTREAM = `http://127.0.0.1:${UPSTREAM_PORT}`
process.env.ACCOUNTS_FILE = accountsFile
process.env.ACTIVE_ACCOUNT_FILE = activeFile
process.env.CLI_AUTH_FILE = authFile
process.env.OPENCODE_CONFIG_FILE = configFile
process.env.USAGE_FILE = usageFile
process.env.RECOVERY_CONFIG = recoveryFile

await import("../src/server.ts")
await Bun.sleep(150)

const base = `http://127.0.0.1:${DASH_PORT}`

const started = performance.now()
const pending = (async () => {
  const res = await fetch(`${base}/v1/chat/completions`, {
    method: "POST",
    headers: {
      "x-opencode-session-id": "ses_hold_reconnect",
      "content-type": "application/json",
    },
    body: JSON.stringify({ model: BOSS_MODEL, messages: [{ role: "user", content: "ping" }] }),
  })
  const text = await res.text()
  return { status: res.status, text, ms: performance.now() - started }
})()

// Bring the "Wi-Fi" back while the proxy is holding the request.
await Bun.sleep(RECONNECT_AT_MS)
const mock = startUpstream()

const result = await pending
const elapsed = performance.now() - started

check(result.status === 200, "held request completes after reconnect", `${result.status} ${result.text}`)
check(/afterHold/.test(result.text), "response comes from the reconnected upstream", result.text)
check(elapsed >= RECONNECT_AT_MS - 150, `request really waited for reconnect (${elapsed.toFixed(0)}ms)`, elapsed)
check(upstreamHits === 1, "upstream received exactly one request after coming online", upstreamHits)

mock.stop(true)
console.log(failures === 0 ? "OFFLINE-HOLD-RECONNECT PASS" : `OFFLINE-HOLD-RECONNECT FAIL (${failures})`)
process.exit(failures === 0 ? 0 : 1)
