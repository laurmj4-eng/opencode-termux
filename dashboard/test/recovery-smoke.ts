// Isolated smoke test for quota auto-recovery. Starts a mock upstream and the
// dashboard on throwaway ports, with every file path redirected to a temp
// directory so the real pool/auth/config are never touched. Both boss and
// worker free-usage limits rotate to the next key.
import { mkdtemp, readFile, writeFile } from "fs/promises"
import { tmpdir } from "os"
import { join } from "path"

const KEYS = [
  "oc_test_aaaaaaaaaaaaaaaaaaaa",
  "oc_test_bbbbbbbbbbbbbbbbbbbb",
  "oc_test_cccccccccccccccccccc",
]
const MODE_PORT = 18111
const DASH_PORT = 18098

let failures = 0
function check(cond: unknown, label: string, detail?: unknown) {
  if (cond) {
    console.log(`PASS ${label}`)
  } else {
    failures += 1
    console.error(`FAIL ${label}`, detail ?? "")
  }
}

const dir = await mkdtemp(join(tmpdir(), "oc-recovery-"))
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

let mode: "limit-a" | "limit-b" | "limit-c" | "all" | "ok" = "limit-a"
const mock = Bun.serve({
  port: MODE_PORT,
  async fetch(req) {
    const url = new URL(req.url)
    if (url.pathname === "/__mode") {
      mode = (url.searchParams.get("mode") || "ok") as typeof mode
      return Response.json({ mode })
    }
    const key = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "")
    const raw = await req.text()
    console.log(`[MOCK] key=${key.slice(0, 16)} path=${url.pathname} mode=${mode}`)
    const limited =
      mode === "all" ||
      (mode === "limit-a" && key === KEYS[0]) ||
      (mode === "limit-b" && key === KEYS[1]) ||
      (mode === "limit-c" && key === KEYS[2])
    if (limited) {
      return new Response(
        JSON.stringify({
          type: "error",
          error: { type: "FreeUsageLimitError", message: "Free usage limit reached. Resets in 1 hour." },
        }),
        { status: 429, headers: { "content-type": "application/json" } },
      )
    }
    return Response.json({ ok: true, servedBy: key, path: url.pathname, body: raw ? JSON.parse(raw) : null })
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
const bossHeaders = { "x-opencode-session-id": "ses_boss_test" }
const body = JSON.stringify({ model: "opencode/deepseek-v4.1-flash-free", messages: [] })

async function call(headers: Record<string, string> = {}, payload = body) {
  const res = await fetch(`${base}/v1/chat/completions`, {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: payload,
  })
  const text = await res.text()
  let json: any = null
  try {
    json = JSON.parse(text)
  } catch {}
  return { res, text, json }
}

async function readJson(path: string) {
  return JSON.parse(await readFile(path, "utf8"))
}

// 1. Boss 429 on the active key -> switch to the next key, retry transparently.
const r1 = await call(bossHeaders)
check(r1.res.status === 200, "boss request succeeds after recovery", r1.text)
check(r1.json?.servedBy === KEYS[1], "retried request used key b", r1.json)
const acc1 = await readJson(accountsFile)
check(acc1.activeIndex === 1, "activeIndex moved to key b", acc1.activeIndex)
check(
  acc1.accounts[0].status === "active" && !acc1.accounts[0].cooldownUntil,
  "failed key is not recorded as exhausted",
  acc1.accounts[0],
)
const auth1 = await readJson(authFile)
check(auth1.opencode?.key === KEYS[1], "CLI auth.json synced to key b", auth1.opencode)
const active1 = await readJson(activeFile)
check(active1.email === "b@test", "active-account feed shows key b", active1)
const status1 = (await (await fetch(`${base}/api/recovery/status`)).json()) as any
check(status1.state === "idle", "recovery state idle after success", status1.state)
check(status1.fromIndex === 0 && status1.toIndex === 1, "recovery recorded a -> b", status1)
check(status1.boss === true && status1.gate === "session-header", "boss gate identified by session header", status1)

// 2. Subagent (parent session header, worker role) 429 rotates to next key.
await fetch(`http://127.0.0.1:${MODE_PORT}/__mode?mode=limit-b`)
const sub = await call({
  "x-opencode-session-id": "ses_child_test",
  "x-opencode-parent-session-id": "ses_parent_test",
})
check(sub.res.status === 200, "subagent 429 recovered on next key", sub.text)
check(sub.json?.servedBy === KEYS[2], "subagent retried on key c", sub.json)
const acc2 = await readJson(accountsFile)
check(acc2.activeIndex === 2, "subagent moved activeIndex to key c", acc2.activeIndex)
const auth2 = await readJson(authFile)
check(auth2.opencode?.key === KEYS[2], "subagent synced CLI auth to key c", auth2.opencode)
const status2 = (await (await fetch(`${base}/api/recovery/status`)).json()) as any
check(status2.role === "worker" && status2.boss === false, "status role=worker boss=false", status2)

// 3. Boss hits a free-usage limit on key c and recovers onto key a.
await fetch(`http://127.0.0.1:${MODE_PORT}/__mode?mode=limit-c`)
const r2 = await call(bossHeaders)
check(r2.res.status === 200, "boss recovers after worker rotation", r2.text)
check(r2.json?.servedBy === KEYS[0], "boss retried on key a", r2.json)
const acc3 = await readJson(accountsFile)
check(acc3.activeIndex === 0, "activeIndex wrapped to key a", acc3.activeIndex)

// 4. All keys limited -> bounded 429 with retry-after, state exhausted.
await fetch(`http://127.0.0.1:${MODE_PORT}/__mode?mode=all`)
const r3 = await call(bossHeaders)
check(r3.res.status === 429, "all-limited returns 429", r3.res.status)
check(Number(r3.res.headers.get("retry-after")) <= 60, "client gets the normal retry-after", r3.res.headers.get("retry-after"))
const status3 = (await (await fetch(`${base}/api/recovery/status`)).json()) as any
check(status3.state !== "exhausted", "no exhausted state is recorded", status3.state)

// 5. Disabling recovery stops boss switching.
const toggle = await fetch(`${base}/api/recovery/config`, {
  method: "POST",
  headers: { "content-type": "application/json" },
  body: JSON.stringify({ enabled: false }),
})
const toggleJson = (await toggle.json()) as any
check(toggle.status === 200 && toggleJson.config?.enabled === false, "config toggle disables recovery", toggleJson)
const beforeIdx = (await readJson(accountsFile)).activeIndex
const r4 = await call(bossHeaders)
check(r4.res.status === 429, "disabled recovery returns 429", r4.res.status)
const afterIdx = (await readJson(accountsFile)).activeIndex
check(afterIdx === beforeIdx, "disabled recovery does not switch keys", { beforeIdx, afterIdx })

mock.stop(true)
console.log(failures === 0 ? "SMOKE PASS" : `SMOKE FAIL (${failures})`)
process.exit(failures === 0 ? 0 : 1)
