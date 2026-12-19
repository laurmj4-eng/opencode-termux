// End-to-end boss auto-recovery: a boss free-usage limit switches the key and
// triggers the PLDT router restart. Worker quota limits rotate keys but never
// restart the router; aux limits never move the key. A mock
// router speaks the real HG8145X6 token/login/reset/set.cgi sequence, so the
// real router is never rebooted. Wi-Fi reconnect is disabled for the test.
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
const MOCK_PORT = 18123
const ROUTER_PORT = 18124
const DASH_PORT = 18125
const RAND_TOKEN = "a".repeat(48)
const RESET_TOKEN = "b".repeat(48)
const ROUTER_PASSWORD = "test-router-password"

let failures = 0
function check(cond: unknown, label: string, detail?: unknown) {
  if (cond) {
    console.log(`PASS ${label}`)
  } else {
    failures += 1
    console.error(`FAIL ${label}`, detail ?? "")
  }
}

const dir = await mkdtemp(join(tmpdir(), "oc-router-recovery-"))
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
      return new Response(
        JSON.stringify({
          type: "error",
          error: { type: "FreeUsageLimitError", message: "Free usage limit reached. Resets in 1 hour." },
        }),
        { status: 429, headers: { "content-type": "application/json" } },
      )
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
const hackerBossHeaders = {
  "x-cyberstrike-role": "boss",
  "x-cyberstrike-persona": "hacker",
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

async function config(patch: unknown) {
  const res = await fetch(`${base}/api/recovery/config`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(patch),
  })
  return { res, json: (await res.json()) as any }
}

async function resetPool(activeIndex: number) {
  const data = JSON.parse(await readFile(accountsFile, "utf8"))
  data.activeIndex = activeIndex
  for (const acc of data.accounts) {
    acc.cooldownUntil = 0
    acc.status = "active"
  }
  await writeFile(accountsFile, JSON.stringify(data, null, 2))
}

// 1. Default persona boss quota: key a -> b and one router restart. The mock
// router drops for 1.5s; the boss request must stay open across that window and
// only resolve after the retry succeeds.
await setMode("limit-a")
const t0 = Date.now()
const b1 = await call(bossHeaders, BOSS_MODEL)
const heldMs = Date.now() - t0
console.log(`[TEST] boss request held ${heldMs}ms through the simulated reboot`)
check(heldMs >= 1_500, "boss request stayed open through the reboot", heldMs)
check(b1.res.status === 200, "boss quota recovered", b1.text)
check(b1.json?.servedBy === KEYS[1], "boss retried on key b", b1.json)
check((await restartCount()) === 1, "boss quota triggered one router restart", await restartCount())
let st1 = await status()
check(st1.routerAttempts === 1, "status routerAttempts=1", st1)
check(st1.networkReady === true, "status networkReady=true", st1)
check(Boolean(st1.routerRestartAt), "status routerRestartAt set", st1)
check(st1.config?.routerRestartOnLimit === true, "status exposes routerRestartOnLimit", st1.config)
// Regression: after the IP change no key keeps a recorded limit.
const afterRouter = JSON.parse(await readFile(accountsFile, "utf8"))
const recorded = afterRouter.accounts.filter(
  (a: any) => Number(a.cooldownUntil) > Date.now() || a.status !== "active",
)
check(recorded.length === 0, "router restart cleared every recorded key limit", recorded.map((a: any) => a.email))

// 2. Worker quota limit: rotates to the next key, never triggers the router.
await setMode("limit-b")
const w1 = await call(workerHeaders, WORKER_MODEL)
check(w1.res.status === 200, "worker quota limit recovered on next key", `${w1.res.status} ${w1.text}`)
check(w1.json?.servedBy === KEYS[2], "worker retried on key c", w1.json)
check((await restartCount()) === 1, "worker did not trigger a router restart", await restartCount())
check((await status()).routerAttempts === 1, "worker did not increment routerAttempts")

// 3. Hacker boss quota with cooldown active: key switch, no second restart.
await setMode("limit-b")
const b2 = await call(hackerBossHeaders, BOSS_MODEL)
check(b2.res.status === 200, "hacker boss quota recovered", b2.text)
check(b2.json?.servedBy === KEYS[2], "hacker boss retried on key c", b2.json)
check((await restartCount()) === 1, "cooldown suppressed the second restart", await restartCount())
check((await status()).routerAttempts === 1, "cooldown kept routerAttempts at 1")

// 4. Cooldown disabled: hacker boss quota triggers a second restart.
const c0 = await config({ routerRestartCooldownMs: 0 })
check(c0.res.status === 200 && c0.json.config?.routerRestartCooldownMs === 0, "config accepts cooldown 0", c0.json)
await setMode("limit-c")
const b3 = await call(hackerBossHeaders, BOSS_MODEL)
check(b3.res.status === 200, "hacker boss quota recovered after cooldown", b3.text)
check(b3.json?.servedBy === KEYS[3], "hacker boss retried on key d", b3.json)
check((await restartCount()) === 2, "hacker boss triggered the second restart", await restartCount())
check((await status()).routerAttempts === 2, "routerAttempts=2")

// 5. Cooldown re-enabled: the next boss quota switches the key but does not reboot.
const c1 = await config({ routerRestartCooldownMs: 60_000 })
check(c1.res.status === 200, "config re-enables cooldown", c1.json)
await resetPool(0)
await setMode("limit-a")
const b4 = await call(bossHeaders, BOSS_MODEL)
check(b4.res.status === 200, "boss recovered with cooldown active", b4.text)
check(b4.json?.servedBy === KEYS[1], "boss retried on key b after reset", b4.json)
check((await restartCount()) === 2, "cooldown suppressed the third restart", await restartCount())
check((await status()).routerAttempts === 2, "cooldown kept routerAttempts at 2")

// 6. Router recovery stays boss-only even when the legacy bossOnly=false key
// recovery path treats a worker as the recovery owner.
await config({ bossOnly: false })
await resetPool(0)
await setMode("limit-a")
const w2 = await call(workerHeaders, WORKER_MODEL)
check(w2.res.status === 200, "worker key recovery with bossOnly=false", w2.text)
check((await restartCount()) === 2, "worker never triggers the router restart", await restartCount())
check((await status()).routerAttempts === 2, "worker never increments routerAttempts")
await config({ bossOnly: true })

// 7. Config API exposes and validates the router knobs.
const c2 = await config({
  routerRestartOnLimit: true,
  holdForReconnect: true,
  reconnectProbeMs: 250,
  reconnectHoldMs: 5_000,
  routerRestartEstimateMs: 5_000,
})
check(c2.res.status === 200, "config accepts router knobs", c2.json)
check(c2.json.config?.reconnectProbeMs === 250, "config echoes reconnectProbeMs", c2.json.config)
check(c2.json.config?.reconnectHoldMs === 5_000, "config echoes reconnectHoldMs", c2.json.config)
const c3 = await config({ routerRestartOnLimit: "yes" })
check(c3.json.config?.routerRestartOnLimit === true, "non-boolean routerRestartOnLimit ignored", c3.json.config)
const st7 = await status()
check(st7.config?.requestRecoveryBudgetMs === 60_000, "status exposes requestRecoveryBudgetMs", st7.config)
check(st7.config?.holdForReconnect === true, "status exposes holdForReconnect", st7.config)
check(typeof st7.routerAttempts === "number", "status exposes routerAttempts", st7)

mock.stop(true)
routerMock.stop(true)
console.log(failures === 0 ? "RECOVERY ROUTER E2E PASS" : `RECOVERY ROUTER E2E FAIL (${failures})`)
process.exit(failures === 0 ? 0 : 1)
