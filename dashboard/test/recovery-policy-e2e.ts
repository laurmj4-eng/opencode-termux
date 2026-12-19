// End-to-end policy matrix for boss + worker quota recovery. Fresh ports, fresh
// store, mock upstream. Proves:
//   - jev/systemone is auxiliary: 429/401 pass through, no key change
//   - worker quota 429 rotates keys; unknown 429 and worker 5xx pass through
//   - boss 429/5xx still recover
//   - dead-key switching honours deadKeyFailover
//   - explicit role headers win
//   - config API validates the new fields
import { mkdtemp, readFile, writeFile } from "fs/promises"
import { tmpdir } from "os"
import { join } from "path"

const KEYS = [
  "oc_test_aaaaaaaaaaaaaaaaaaaa",
  "oc_test_bbbbbbbbbbbbbbbbbbbb",
  "oc_test_cccccccccccccccccccc",
  "oc_test_dddddddddddddddddddd",
]
const MODE_PORT = 18113
const DASH_PORT = 18097
const BOSS_MODEL = "opencode/deepseek-v4.1-flash-free"
const WORKER_MODEL = "opencode/beam-free"
const JEV_MODEL = "opencode/jev-1.13-free"

let failures = 0
function check(cond: unknown, label: string, detail?: unknown) {
  if (cond) {
    console.log(`PASS ${label}`)
  } else {
    failures += 1
    console.error(`FAIL ${label}`, detail ?? "")
  }
}

const dir = await mkdtemp(join(tmpdir(), "oc-policy-"))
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
    bossModels: [BOSS_MODEL],
    auxModels: [JEV_MODEL],
    maxAttempts: 4,
    quotaCooldownMs: 43_200_000,
    rateLimitCooldownMs: 900_000,
    deadCooldownMs: 86_400_000,
    requestRecoveryBudgetMs: 60_000,
    retryAfterMs: 1_000,
    transientKeyFailover: "boss",
    deadKeyFailover: "all",
  }),
)

type Mode =
  | "ok"
  | "all"
  | "limit-a"
  | "limit-b"
  | "limit-c"
  | "limit-d"
  | "server-all"
  | "server-b"
  | "unauthorized-c"
  | "unauthorized-d"

let mode: Mode = "ok"
const mock = Bun.serve({
  port: MODE_PORT,
  async fetch(req) {
    const url = new URL(req.url)
    if (url.pathname === "/__mode") {
      mode = (url.searchParams.get("mode") || "ok") as Mode
      return Response.json({ mode })
    }
    const key = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "")
    const index = KEYS.indexOf(key)
    const letter = "abcd"[index] || "?"
    const raw = await req.text()
    console.log(`[MOCK] key=${key.slice(0, 16)} path=${url.pathname} mode=${mode}`)

    const unauthorized =
      mode === "unauthorized-all" || (mode.startsWith("unauthorized-") && mode === `unauthorized-${letter}`)
    if (unauthorized) {
      return new Response(JSON.stringify({ error: { message: "invalid api key" } }), {
        status: 401,
        headers: { "content-type": "application/json" },
      })
    }
    const limited = mode === "all" || (mode.startsWith("limit-") && mode === `limit-${letter}`)
    if (limited) {
      return new Response(
        JSON.stringify({
          type: "error",
          error: { type: "FreeUsageLimitError", message: "Free usage limit reached. Resets in 1 hour." },
        }),
        { status: 429, headers: { "content-type": "application/json" } },
      )
    }
    const serverError = mode === "server-all" || (mode.startsWith("server-") && mode === `server-${letter}`)
    if (serverError) {
      return new Response(JSON.stringify({ error: { message: "upstream unavailable" } }), {
        status: 503,
        headers: { "content-type": "application/json" },
      })
    }
    return Response.json({ ok: true, servedBy: key, path: url.pathname, body: raw ? JSON.parse(raw) : null })
  },
})

process.env.DASHBOARD_PORT = String(DASH_PORT)
process.env.OPENCODE_UPSTREAM = `http://127.0.0.1:${MODE_PORT}`
process.env.JEV_UPSTREAM = `http://127.0.0.1:${MODE_PORT}`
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
const bossHeaders = { "x-opencode-session-id": "ses_boss_test", "x-cyberstrike-persona": "default" }
const workerHeaders = {
  "x-opencode-session-id": "ses_child_test",
  "x-opencode-parent-session-id": "ses_parent_test",
  "x-cyberstrike-role": "worker",
  "x-cyberstrike-persona": "default",
}

async function setMode(next: Mode) {
  await fetch(`http://127.0.0.1:${MODE_PORT}/__mode?mode=${next}`)
}

async function call(path: string, headers: Record<string, string>, payload: unknown) {
  const res = await fetch(`${base}/v1/${path}`, {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: JSON.stringify(payload),
  })
  const text = await res.text()
  let json: any = null
  try {
    json = JSON.parse(text)
  } catch {}
  return { res, text, json }
}

const bossCall = (headers = bossHeaders) => call("chat/completions", headers, { model: BOSS_MODEL, messages: [] })
const workerCall = () => call("chat/completions", workerHeaders, { model: WORKER_MODEL, messages: [] })
const jevCall = (headers: Record<string, string> = {}) =>
  call("systemone", headers, { model: JEV_MODEL, state: "test", questions: {} })
const unknownCall = () => call("chat/completions", {}, { model: "vendor/mystery", messages: [] })

async function readJson(path: string) {
  return JSON.parse(await readFile(path, "utf8"))
}

// Quota/rate cooldowns from earlier phases are time-based; clear them when a
// later case needs a clean pool instead of relying on cooldown wiping inside
// the recovery path (which the quota path intentionally no longer does).
async function resetPool(activeIndex: number) {
  const data = await readJson(accountsFile)
  data.activeIndex = activeIndex
  for (const acc of data.accounts) {
    acc.cooldownUntil = 0
    acc.status = "active"
  }
  await writeFile(accountsFile, JSON.stringify(data, null, 2))
}
async function status() {
  return (await (await fetch(`${base}/api/recovery/status`)).json()) as any
}
async function config(patch: unknown) {
  const res = await fetch(`${base}/api/recovery/config`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(patch),
  })
  return { res, json: (await res.json()) as any }
}

// 1. jev 429 without headers: aux, no retry, no key move.
await setMode("limit-a")
const j1 = await jevCall()
check(j1.res.status === 429, "aux 429 returned as 429", j1.res.status)
check((await readJson(accountsFile)).activeIndex === 0, "aux 429 did not move the key", await readJson(accountsFile))
const st1 = await status()
check(st1.role === "aux" && st1.gate === "aux-endpoint", "status role=aux gate=aux-endpoint", st1)
check(st1.boss === false, "aux is not boss", st1.boss)

// 2. jev with a session header is still aux (precedence over session-header).
const j2 = await jevCall({ "x-opencode-session-id": "ses_should_not_matter" })
check(j2.res.status === 429, "aux with session header still 429", j2.res.status)
check((await readJson(accountsFile)).activeIndex === 0, "aux with session header did not move the key")

// 3. worker 429 rotates to the next key (quota failover).
const w1 = await workerCall()
check(w1.res.status === 200, "worker 429 recovered on next key", w1.text)
check(w1.json?.servedBy === KEYS[1], "worker retried on key b", w1.json)
check((await readJson(accountsFile)).activeIndex === 1, "worker 429 moved a -> b", await readJson(accountsFile))
check((await readJson(authFile)).opencode?.key === KEYS[1], "worker 429 synced CLI auth to key b")
const st3 = await status()
check(st3.role === "worker" && st3.boss === false, "status role=worker", st3)

// 4. unknown 429 passes through.
await resetPool(0)
const u1 = await unknownCall()
check(u1.res.status === 429, "unknown 429 returned as 429", u1.res.status)
check((await readJson(accountsFile)).activeIndex === 0, "unknown 429 did not move the key")
check((await status()).role === "unknown", "status role=unknown")

// 5. worker 503 passes through (transientKeyFailover=boss).
await setMode("server-all")
const w2 = await workerCall()
check(w2.res.status === 503, "worker 503 returned as 503", w2.res.status)
check((await readJson(accountsFile)).activeIndex === 0, "worker 503 did not move the key")

// 6. boss 429 recovers a -> b.
await setMode("limit-a")
const b1 = await bossCall()
check(b1.res.status === 200, "boss 429 recovered", b1.text)
check(b1.json?.servedBy === KEYS[1], "boss retried on key b", b1.json)
check((await readJson(accountsFile)).activeIndex === 1, "activeIndex a -> b", await readJson(accountsFile))
const st6 = await status()
check(st6.role === "boss" && st6.gate === "session-header", "status role=boss gate=session-header", st6)
check(st6.state === "idle", "state idle after boss success", st6.state)

// 7. boss 503 on b switches to c (transientKeyFailover=boss).
await setMode("server-b")
const b2 = await bossCall()
check(b2.res.status === 200, "boss 503 recovered", b2.text)
check(b2.json?.servedBy === KEYS[2], "boss retried on key c", b2.json)
check((await readJson(accountsFile)).activeIndex === 2, "activeIndex b -> c")

// 8. worker 401 switches c -> d (deadKeyFailover=all) and retries.
await setMode("unauthorized-c")
const w3 = await workerCall()
check(w3.res.status === 200, "worker 401 switched key and retried", w3.text)
check(w3.json?.servedBy === KEYS[3], "worker retried on key d", w3.json)
check((await readJson(accountsFile)).activeIndex === 3, "activeIndex c -> d")
const st8 = await status()
check(st8.role === "worker" && st8.boss === false, "status is worker after dead-key recovery", st8)

// 9. aux 401 never switches, even with deadKeyFailover=all.
await setMode("unauthorized-d")
const j3 = await jevCall()
check(j3.res.status === 401, "aux 401 returned as 401", j3.res.status)
check((await readJson(accountsFile)).activeIndex === 3, "aux 401 did not move the key")
check((await status()).role === "aux", "status role=aux after 401")

// 10. explicit worker role wins over the boss model allowlist and rotates on quota.
await setMode("limit-d")
const explicitWorker = await call(
  "chat/completions",
  { "x-cyberstrike-role": "worker", "x-cyberstrike-persona": "hacker" },
  { model: BOSS_MODEL, messages: [] },
)
check(explicitWorker.res.status === 200, "explicit worker role recovered on next key", explicitWorker.text)
check(explicitWorker.json?.servedBy === KEYS[0], "explicit worker retried on key a", explicitWorker.json)
check((await readJson(accountsFile)).activeIndex === 0, "explicit worker role moved d -> a")
check((await status()).persona === "hacker", "persona header recorded", await status())

// 11. explicit boss role recovers even without a session header.
await resetPool(3)
const explicitBoss = await call(
  "chat/completions",
  { "x-cyberstrike-role": "boss", "x-cyberstrike-persona": "hacker" },
  { model: BOSS_MODEL, messages: [] },
)
check(explicitBoss.res.status === 200, "explicit boss role recovered", explicitBoss.text)
check(explicitBoss.json?.servedBy === KEYS[0], "explicit boss role retried on key a", explicitBoss.json)

// 12. config API accepts and validates the new knobs.
const c1 = await config({ transientKeyFailover: "off", deadKeyFailover: "boss" })
check(c1.res.status === 200 && c1.json.config?.transientKeyFailover === "off", "config accepts transientKeyFailover", c1.json?.config)
check(c1.json.config?.deadKeyFailover === "boss", "config accepts deadKeyFailover", c1.json?.config)
const c2 = await config({ transientKeyFailover: "nope" })
check(c2.json.config?.transientKeyFailover === "off", "config rejects invalid failover mode", c2.json?.config)
const st12 = await status()
check(Array.isArray(st12.config?.auxModels) && st12.config.auxModels.includes(JEV_MODEL), "status exposes auxModels", st12.config)

// 13. aux invariant holds when bossOnly is disabled.
const c3 = await config({ bossOnly: false })
check(c3.json.config?.bossOnly === false, "config disables bossOnly", c3.json?.config)
await setMode("limit-a")
const j4 = await jevCall()
check(j4.res.status === 429, "aux 429 still passes through with bossOnly=false", j4.res.status)
check((await readJson(accountsFile)).activeIndex === 0, "aux did not move the key with bossOnly=false")

// 14. Worker quota failover is active under the default policy (bossOnly=true).
const c4 = await config({ bossOnly: true, subagentKeyFailover: true })
check(c4.json.config?.subagentKeyFailover === undefined, "subagent limit failover is not a config knob", c4.json?.config)
await setMode("limit-a")
const w4 = await workerCall()
check(w4.res.status === 200, "worker 429 recovered with bossOnly=true", w4.text)
check(w4.json?.servedBy === KEYS[1], "worker retried on key b with bossOnly=true", w4.json)
check((await readJson(accountsFile)).activeIndex === 1, "worker 429 moved a -> b with bossOnly=true")

mock.stop(true)
console.log(failures === 0 ? "POLICY E2E PASS" : `POLICY E2E FAIL (${failures})`)
process.exit(failures === 0 ? 0 : 1)
