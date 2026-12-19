// Exact TUI free-usage 429: the upstream returns the same body the TUI shows
// ("Free usage exceeded, subscribe to Go"). A boss hit must switch the key and
// restart the PLDT router once; a worker hit rotates to the next key without
// restarting the router and leaves the recorded last boss owner untouched
// while lastRequest reflects the worker.
// Mock router speaks the real HG8145X6 token/login/reset/set.cgi sequence, so
// the real router is never rebooted. Wi-Fi reconnect is disabled for the test.
import { mkdtemp, readFile, writeFile } from "fs/promises"
import { tmpdir } from "os"
import { join } from "path"

const KEYS = [
  "oc_test_aaaaaaaaaaaaaaaaaaaa",
  "oc_test_bbbbbbbbbbbbbbbbbbbb",
  "oc_test_cccccccccccccccccccc",
  "oc_test_dddddddddddddddddddd",
]
const BOSS_MODEL = "opencode/deepseek-v4.1-flash-free"
const WORKER_MODEL = "opencode/beam-free"
const MOCK_PORT = 18133
const ROUTER_PORT = 18134
const DASH_PORT = 18135
const RAND_TOKEN = "a".repeat(48)
const RESET_TOKEN = "b".repeat(48)
const ROUTER_PASSWORD = "test-router-password"
// Exact 429 body the TUI surfaces for a free-usage limit.
const TUI_429_BODY = JSON.stringify({
  error: { type: "FreeUsageLimitError", message: "Free usage exceeded, subscribe to Go" },
})

let failures = 0
function check(cond: unknown, label: string, detail?: unknown) {
  if (cond) {
    console.log(`PASS ${label}`)
  } else {
    failures += 1
    console.error(`FAIL ${label}`, detail ?? "")
  }
}

const dir = await mkdtemp(join(tmpdir(), "oc-freeusage-recovery-"))
const accountsFile = join(dir, "accounts.json")
const authFile = join(dir, "auth.json")
const configFile = join(dir, "opencode.jsonc")
const activeFile = join(dir, "active-account.json")
const usageFile = join(dir, "usage.json")
const recoveryFile = join(dir, "recovery.json")
const routerStateFile = join(dir, "router-restart.json")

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
    bossModels: [BOSS_MODEL],
    auxModels: ["opencode/jev-1.13-free"],
    maxAttempts: 4,
    quotaCooldownMs: 43_200_000,
    rateLimitCooldownMs: 900_000,
    deadCooldownMs: 86_400_000,
    requestRecoveryBudgetMs: 60_000,
    retryAfterMs: 1_000,
    transientKeyFailover: "boss",
    deadKeyFailover: "all",
    routerRestartOnLimit: true,
    routerRestartCooldownMs: 60_000,
    routerRestartEstimateMs: 10_000,
    networkProbeMs: 500,
    holdForReconnect: true,
    reconnectHoldMs: 10_000,
    reconnectProbeMs: 200,
  }),
)

type Mode = "ok" | "limit-a" | "limit-b" | "limit-c" | "limit-d"
let mode: Mode = "ok"

const mock = Bun.serve({
  port: MOCK_PORT,
  async fetch(req) {
    const url = new URL(req.url)
    if (url.pathname === "/__mode") {
      mode = (url.searchParams.get("mode") || "ok") as Mode
      return Response.json({ mode })
    }
    // Recovery probes /models for connectivity; it must answer even when every
    // chat key is limited.
    if (url.pathname.endsWith("/models")) return Response.json({ data: [] })
    const key = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "")
    await req.text()
    const letter = "abcd"[KEYS.indexOf(key)] || "?"
    if (mode === `limit-${letter}`) {
      // Exact TUI 429 body — this is what the operator sees in the terminal.
      return new Response(TUI_429_BODY, {
        status: 429,
        headers: { "content-type": "application/json" },
      })
    }
    return Response.json({ ok: true, servedBy: key })
  },
})

let restartHits = 0
let rebootUntil = 0
const routerMock = Bun.serve({
  port: ROUTER_PORT,
  async fetch(req) {
    const url = new URL(req.url)
    if (url.pathname === "/__restarts") return Response.json({ restartHits })
    if (url.pathname === "/asp/GetRandCount.asp" && req.method === "POST") {
      return new Response(RAND_TOKEN)
    }
    if (url.pathname === "/login.cgi" && req.method === "POST") {
      const body = new URLSearchParams(await req.text())
      const valid =
        body.get("UserName") === "admin" &&
        body.get("PassWord") === Buffer.from(ROUTER_PASSWORD, "utf8").toString("base64") &&
        body.get("Language") === "english" &&
        body.get("x.X_HW_Token") === RAND_TOKEN
      if (!valid) return new Response("bad login", { status: 401 })
      return new Response("ok", {
        headers: { "set-cookie": "Cookie=sid=test123:Language=english:id=1;path=/;HttpOnly" },
      })
    }
    if (url.pathname === "/html/ssmp/reset/reset.asp") {
      return new Response(
        `<input type="hidden" name="onttoken" id="hwonttoken" value="${RESET_TOKEN}">`,
        { headers: { "content-type": "text/html" } },
      )
    }
    if (url.pathname === "/set.cgi" && req.method === "POST") {
      const body = new URLSearchParams(await req.text())
      if (body.get("x.X_HW_Token") !== RESET_TOKEN) return new Response("bad token", { status: 400 })
      restartHits += 1
      // Simulate the ONT dropping off the LAN for a moment. The dashboard must
      // keep the boss request open until this clears, not fail it.
      rebootUntil = Date.now() + 1_500
      return new Response("ok")
    }
    if (Date.now() < rebootUntil) return new Response("rebooting", { status: 503 })
    return new Response("mock router")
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
process.env.ROUTER_BASE_URL = `http://127.0.0.1:${ROUTER_PORT}`
process.env.ROUTER_USERNAME = "admin"
process.env.ROUTER_PASSWORD = ROUTER_PASSWORD
process.env.ROUTER_WIFI_DISABLE = "1"
process.env.ROUTER_STATE_FILE = routerStateFile
process.env.RECOVERY_TEST_HOOKS = "1"

await import("../src/server.ts")
await Bun.sleep(150)

const base = `http://127.0.0.1:${DASH_PORT}`
const bossHeaders = {
  "x-opencode-session-id": "ses_boss_default",
  "x-cyberstrike-persona": "default",
  "content-type": "application/json",
}
const workerHeaders = {
  "x-cyberstrike-role": "worker",
  "x-cyberstrike-persona": "hacker",
  "content-type": "application/json",
}

async function call(headers: Record<string, string>, model: string) {
  const res = await fetch(`${base}/v1/chat/completions`, {
    method: "POST",
    headers,
    body: JSON.stringify({ model, messages: [{ role: "user", content: "ping" }] }),
  })
  const text = await res.text()
  let json: any = null
  try {
    json = JSON.parse(text)
  } catch {}
  return { res, text, json }
}

async function setMode(next: Mode) {
  await fetch(`http://127.0.0.1:${MOCK_PORT}/__mode?mode=${next}`)
}

async function restartCount(): Promise<number> {
  const data: any = await (await fetch(`http://127.0.0.1:${ROUTER_PORT}/__restarts`)).json()
  return Number(data.restartHits || 0)
}

async function status(): Promise<any> {
  return await (await fetch(`${base}/api/recovery/status`)).json()
}

// 1. Boss free-usage limit with the exact TUI 429 body: key a -> b, one router
// restart, status records the boss owner.
await setMode("limit-a")
const b1 = await call(bossHeaders, BOSS_MODEL)
check(b1.res.status === 200, "boss recovered from exact TUI 429 body", b1.text)
check(b1.json?.servedBy === KEYS[1], "boss retried on key b", b1.json)
check((await restartCount()) === 1, "boss quota triggered one router restart", await restartCount())
const st1 = await status()
check(st1.routerAttempts === 1, "status routerAttempts=1", JSON.stringify(st1))
const bossOwner = st1.lastBoss
check(
  bossOwner?.role === "boss" || bossOwner?.boss === true,
  "status lastBoss is the boss owner",
  JSON.stringify(st1),
)

// 2. Status separation: a worker quota limit on key b rotates to key c without
// restarting the router; the status must keep lastBoss on the boss while
// lastRequest shows the worker.
await setMode("limit-b")
const w1 = await call(workerHeaders, WORKER_MODEL)
check(w1.res.status === 200, "worker quota limit recovered on next key", `${w1.res.status} ${w1.text}`)
check(w1.json?.servedBy === KEYS[2], "worker retried on key c", w1.json)
check((await restartCount()) === 1, "worker did not trigger a router restart", await restartCount())
const st2 = await status()
check(st2.routerAttempts === 1, "worker did not increment routerAttempts", JSON.stringify(st2))
check(
  st2.lastBoss?.role === "boss" || st2.lastBoss?.boss === true,
  "lastBoss stays boss after worker quota failover",
  JSON.stringify(st2),
)
check(st2.lastRequest?.role === "worker", "lastRequest records the worker", JSON.stringify(st2))

mock.stop(true)
routerMock.stop(true)
console.log(failures === 0 ? "RECOVERY FREEUSAGE ROUTER PASS" : `RECOVERY FREEUSAGE ROUTER FAIL (${failures})`)
process.exit(failures === 0 ? 0 : 1)
