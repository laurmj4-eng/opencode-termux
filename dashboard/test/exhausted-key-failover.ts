// Regression for the boss free-usage workflow: when the active key hits the
// free-usage limit, the proxy must switch to the *next* key even when that key
// is already marked quota-limited (exhausted) by an earlier request. A limit is
// per key and per WAN IP, so the recorded cooldown must not make the key
// unselectable. Only a full pass over the pool ends the rotation.
import { mkdtemp, readFile, writeFile } from "fs/promises"
import { tmpdir } from "os"
import { join } from "path"

const KEYS = [
  "oc_test_aaaaaaaaaaaaaaaaaaaa",
  "oc_test_bbbbbbbbbbbbbbbbbbbb",
  "oc_test_cccccccccccccccccccc",
]
const BOSS_MODEL = "opencode/deepseek-v4.1-flash-free"
const MOCK_PORT = 18136
const DASH_PORT = 18137
const TWELVE_HOURS = 43_200_000

let failures = 0
function check(cond: unknown, label: string, detail?: unknown) {
  if (cond) {
    console.log(`PASS ${label}`)
  } else {
    failures += 1
    console.error(`FAIL ${label}`, detail ?? "")
  }
}

const dir = await mkdtemp(join(tmpdir(), "oc-exhausted-failover-"))
const accountsFile = join(dir, "accounts.json")
const authFile = join(dir, "auth.json")
const configFile = join(dir, "opencode.jsonc")
const activeFile = join(dir, "active-account.json")
const usageFile = join(dir, "usage.json")
const recoveryFile = join(dir, "recovery.json")

// Key b is "exhausted" from an earlier free-usage limit: it carries a
// quota-limited status and a reset time still 12 hours away.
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
      status: i === 1 ? "quota-limited" : "active",
      cooldownUntil: i === 1 ? Date.now() + TWELVE_HOURS : 0,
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
    bossModels: [BOSS_MODEL],
    maxAttempts: 4,
    quotaCooldownMs: TWELVE_HOURS,
    rateLimitCooldownMs: 900_000,
    deadCooldownMs: 86_400_000,
    requestRecoveryBudgetMs: 60_000,
    retryAfterMs: 1_000,
    // Keep this test on the key-switch path; the router restart flow has its
    // own e2e (recovery-freeusage-router.ts).
    routerRestartOnLimit: false,
  }),
)

let servedKeys: string[] = []
const mock = Bun.serve({
  port: MOCK_PORT,
  async fetch(req) {
    const url = new URL(req.url)
    if (url.pathname === "/__served") return Response.json({ servedKeys })
    if (url.pathname.endsWith("/models")) return Response.json({ data: [] })
    const key = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "")
    await req.text()
    servedKeys.push(key)
    if (key === KEYS[0]) {
      return new Response(
        JSON.stringify({
          error: { type: "FreeUsageLimitError", message: "Free usage exceeded, subscribe to Go" },
        }),
        { status: 429, headers: { "content-type": "application/json" } },
      )
    }
    return Response.json({ ok: true, servedBy: key })
  },
})

process.env.DASHBOARD_PORT = String(DASH_PORT)
process.env.OPENCODE_UPSTREAM = `http://127.0.0.1:${MOCK_PORT}`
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
  "x-opencode-session-id": "ses_boss_exhausted",
  "content-type": "application/json",
}

const res = await fetch(`${base}/v1/chat/completions`, {
  method: "POST",
  headers: bossHeaders,
  body: JSON.stringify({ model: BOSS_MODEL, messages: [{ role: "user", content: "ping" }] }),
})
const text = await res.text()
let json: any = null
try {
  json = JSON.parse(text)
} catch {}

check(res.status === 200, "boss recovered after the free-usage limit", `${res.status} ${text}`)
check(json?.servedBy === KEYS[1], "switch landed on the exhausted key b, not key c", json)
check(servedKeys.join(",") === [KEYS[0], KEYS[1]].join(","), "only key a then key b were tried", servedKeys)

const accounts = JSON.parse(await readFile(accountsFile, "utf8"))
check(accounts.activeIndex === 1, "activeIndex moved to key b", accounts.activeIndex)
check(
  accounts.accounts[0].status === "active" && accounts.accounts[0].cooldownUntil === 0,
  "key a is not recorded as exhausted",
  accounts.accounts[0],
)
check(accounts.accounts[1].status === "active", "key b is active again", accounts.accounts[1])

const auth = JSON.parse(await readFile(authFile, "utf8"))
check(auth.opencode?.key === KEYS[1], "CLI auth.json synced to key b", auth.opencode)

const status: any = await (await fetch(`${base}/api/recovery/status`)).json()
check(status.state === "idle", "recovery state idle after the successful switch", status.state)
check(status.fromIndex === 0 && status.toIndex === 1, "recovery recorded a -> b", status)

mock.stop(true)
console.log(failures === 0 ? "EXHAUSTED KEY FAILOVER PASS" : `EXHAUSTED KEY FAILOVER FAIL (${failures})`)
process.exit(failures === 0 ? 0 : 1)
