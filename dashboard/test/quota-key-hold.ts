// Production-mode quota hold steering: a key that just answered a free-usage
// limit is held in memory (never written to the accounts file) so a rotation
// that wraps the pool skips it, while a fully held pool still gets one pass
// over the pool. QUOTA_KEY_HOLD_MS is left at its long default here; the other
// recovery tests set it to 0 for deterministic step-by-step expectations.
import { mkdtemp, readFile, writeFile } from "fs/promises"
import { tmpdir } from "os"
import { join } from "path"

const KEYS = [
  "oc_test_aaaaaaaaaaaaaaaaaaaa",
  "oc_test_bbbbbbbbbbbbbbbbbbbb",
  "oc_test_cccccccccccccccccccc",
  "oc_test_dddddddddddddddddddd",
]
const MODE_PORT = 18146
const DASH_PORT = 18147

let failures = 0
function check(cond: unknown, label: string, detail?: unknown) {
  if (cond) {
    console.log(`PASS ${label}`)
  } else {
    failures += 1
    console.error(`FAIL ${label}`, detail ?? "")
  }
}

const dir = await mkdtemp(join(tmpdir(), "oc-quota-hold-"))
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
    requestRecoveryBudgetMs: 60_000,
    retryAfterMs: 1_000,
    transientKeyFailover: "off",
    deadKeyFailover: "off",
  }),
)

type Mode = "limit-a" | "limit-b" | "limit-c" | "limit-d" | "ok"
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
    const idx = KEYS.indexOf(key)
    const letter = "abcd"[idx] || "?"
    const raw = await req.text()
    console.log(`[MOCK] key=${key.slice(0, 16)} mode=${mode}`)
    if (mode === `limit-${letter}`) {
      return new Response(
        JSON.stringify({
          type: "error",
          error: { type: "FreeUsageLimitError", message: "Free usage limit reached." },
        }),
        { status: 429, headers: { "content-type": "application/json" } },
      )
    }
    return Response.json({ ok: true, servedBy: key, body: raw ? JSON.parse(raw) : null })
  },
})

process.env.DASHBOARD_PORT = String(DASH_PORT)
process.env.OPENCODE_UPSTREAM = `http://127.0.0.1:${MODE_PORT}`
process.env.QUOTA_KEY_HOLD_MS = "60000"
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
const bossHeaders = { "x-opencode-session-id": "ses_boss_hold" }
const workerHeaders = {
  "x-opencode-session-id": "ses_child_hold",
  "x-opencode-parent-session-id": "ses_parent_hold",
}

async function setMode(next: Mode) {
  await fetch(`http://127.0.0.1:${MODE_PORT}/__mode?mode=${next}`)
}
async function readJson(path: string) {
  return JSON.parse(await readFile(path, "utf8"))
}
async function resetActive(activeIndex: number) {
  const data = await readJson(accountsFile)
  data.activeIndex = activeIndex
  for (const acc of data.accounts) {
    acc.status = "active"
    acc.cooldownUntil = 0
  }
  await writeFile(accountsFile, JSON.stringify(data, null, 2))
}
async function call(headers: Record<string, string>) {
  const res = await fetch(`${base}/v1/chat/completions`, {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: JSON.stringify({ model: "opencode/deepseek-v4.1-flash-free", messages: [] }),
  })
  const text = await res.text()
  let json: any = null
  try {
    json = JSON.parse(text)
  } catch {}
  return { res, text, json }
}

// 1. a limited -> rotates to b; a is held.
await setMode("limit-a")
const r1 = await call(bossHeaders)
check(r1.res.status === 200 && r1.json?.servedBy === KEYS[1], "a limited rotates to b", r1.json)

// 2. b limited -> rotates to c; a and b are held.
await setMode("limit-b")
const r2 = await call(workerHeaders)
check(r2.res.status === 200 && r2.json?.servedBy === KEYS[2], "worker b limited rotates to c", r2.json)

// 3. Wrap-around skips held a/b: active d limited -> must land on c, not a.
await resetActive(3)
await setMode("limit-d")
const r3 = await call(bossHeaders)
check(r3.res.status === 200, "d limited recovers", r3.text)
check(r3.json?.servedBy === KEYS[2], "wrap-around skipped held a/b and served on c", r3.json)
check((await readJson(accountsFile)).activeIndex === 2, "activeIndex moved d -> c")

// 4. All four keys held: fallback ignores holds but still skips the key this
// request already saw limit (c) and completes on the next key (d) instead of
// returning 429.
await setMode("limit-c")
const r4 = await call(bossHeaders)
check(r4.res.status === 200, "all-held pool still recovers via fallback", r4.text)
check(r4.json?.servedBy === KEYS[3], "fallback skipped tried c and served on d", r4.json)
check((await readJson(accountsFile)).activeIndex === 3, "activeIndex moved c -> d")

// 5. No hold state was persisted as status badges or cooldowns.
const final = await readJson(accountsFile)
check(
  final.accounts.every((a: any) => a.enabled && a.status === "active" && a.cooldownUntil === 0),
  "accounts file keeps every key active with no cooldown",
  final.accounts.map((a: any) => [a.email, a.status, a.cooldownUntil]),
)

mock.stop(true)
console.log(failures === 0 ? "QUOTA KEY HOLD PASS" : `QUOTA KEY HOLD FAIL (${failures})`)
process.exit(failures === 0 ? 0 : 1)
