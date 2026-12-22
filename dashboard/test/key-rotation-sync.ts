// Key rotation / activation must reach the live credential stores:
// - PATCH /api/keys/:id on the active account rewrites auth.json and switches
//   the running v2 service credential (previously the pool changed only and
//   the next request kept using the old key).
// - The outgoing key is NOT re-imported as a new pool account.
// - An unchanged username does not rewrite opencode.jsonc (that rewrite made
//   the service reload the config and every plugin on each key change).
import { mkdir, mkdtemp, readFile, stat, writeFile } from "fs/promises"
import { tmpdir } from "os"
import { join } from "path"
import { createHash } from "crypto"

const KEY_A = "oc_test_aaaaaaaaaaaaaaaaaaaa"
const KEY_B = "oc_test_bbbbbbbbbbbbbbbbbbbb"
const KEY_A2 = "oc_test_a2a2a2a2a2a2a2a2a2a2"
const KEY_A3 = "oc_test_a3a3a3a3a3a3a3a3a3a3"
const KEY_B2 = "oc_test_b2b2b2b2b2b2b2b2b2b2"
const SERVICE_PORT = 18166
const DASH_PORT = 18167

let failures = 0
function check(cond: unknown, label: string, detail?: unknown) {
  if (cond) {
    console.log(`PASS ${label}`)
  } else {
    failures += 1
    console.error(`FAIL ${label}`, detail ?? "")
  }
}

const credID = (key: string) =>
  `cyberstrike-${createHash("sha256").update(key).digest("hex").slice(0, 16)}`

const dir = await mkdtemp(join(tmpdir(), "oc-key-rotation-"))
const configDir = join(dir, ".config", "opencode")
await mkdir(configDir, { recursive: true })
const accountsFile = join(dir, "accounts.json")
const authFile = join(dir, "auth.json")
const configFile = join(dir, "opencode.jsonc")
const activeFile = join(dir, "active-account.json")
const usageFile = join(dir, "usage.json")
const recoveryFile = join(dir, "recovery.json")

await writeFile(join(configDir, "service.json"), JSON.stringify({ password: "test-pass" }))

await writeFile(
  accountsFile,
  JSON.stringify({
    version: 1,
    activeIndex: 0,
    accounts: [
      {
        id: "acct-0",
        email: "a@test",
        apiKey: KEY_A,
        enabled: true,
        addedAt: Date.now(),
        lastUsed: 0,
        status: "active",
        cooldownUntil: 0,
      },
      {
        id: "acct-1",
        email: "b@test",
        apiKey: KEY_B,
        enabled: true,
        addedAt: Date.now(),
        lastUsed: 0,
        status: "active",
        cooldownUntil: 0,
      },
    ],
  }),
)
await writeFile(authFile, JSON.stringify({ opencode: { type: "api", key: KEY_A } }))
const initialConfig = `// config head\n{\n  "$schema": "https://opencode.ai/config.json",\n  "username": "old@test",\n  "snapshot": false\n}\n`
await writeFile(configFile, initialConfig)
await writeFile(
  recoveryFile,
  JSON.stringify({
    enabled: false,
    bossOnly: true,
    maxAttempts: 1,
    requestRecoveryBudgetMs: 1_000,
    retryAfterMs: 1_000,
    transientKeyFailover: "off",
    deadKeyFailover: "off",
  }),
)

// Mock v2 credential service.
type Cred = { id: string; integrationID: string; label: string; active: boolean; value: any }
const creds: Cred[] = [
  {
    id: credID(KEY_A),
    integrationID: "opencode",
    label: "a@test",
    active: true,
    value: { type: "key", key: KEY_A },
  },
]
const calls: { method: string; path: string; body?: any }[] = []

const mock = Bun.serve({
  port: SERVICE_PORT,
  async fetch(req) {
    const url = new URL(req.url)
    const method = req.method
    const body = method === "POST" ? await req.json().catch(() => null) : undefined
    calls.push({ method, path: url.pathname, body })

    if (method === "GET" && url.pathname === "/api/credential") {
      return Response.json({
        data: creds.map((c) => ({
          id: c.id,
          integrationID: c.integrationID,
          label: c.label,
          active: c.active,
          value: { type: c.value?.type, key: c.value?.key },
        })),
      })
    }
    if (method === "POST" && url.pathname === "/api/credential") {
      const b = body || {}
      creds.push({
        id: b.id,
        integrationID: b.integrationID,
        label: b.label,
        active: Boolean(b.activate),
        value: b.value,
      })
      return Response.json({ ok: true })
    }
    const m = url.pathname.match(/^\/api\/credential\/([^/]+)\/activate$/)
    if (method === "POST" && m) {
      const id = decodeURIComponent(m[1])
      const hit = creds.find((c) => c.id === id)
      if (!hit) return Response.json({ error: "not found" }, { status: 404 })
      for (const c of creds) c.active = c.id === id
      return Response.json({ ok: true, active: id })
    }
    return Response.json({ error: `unexpected ${method} ${url.pathname}` }, { status: 404 })
  },
})

process.env.HOME = dir
process.env.DASHBOARD_PORT = String(DASH_PORT)
process.env.OPENCODE_SERVICE_URL = `http://127.0.0.1:${SERVICE_PORT}`
process.env.ACCOUNTS_FILE = accountsFile
process.env.ACTIVE_ACCOUNT_FILE = activeFile
process.env.CLI_AUTH_FILE = authFile
process.env.OPENCODE_CONFIG_FILE = configFile
process.env.USAGE_FILE = usageFile
process.env.RECOVERY_CONFIG = recoveryFile

await import("../src/server.ts")
await Bun.sleep(200)

const base = `http://127.0.0.1:${DASH_PORT}`
const readJson = async (p: string) => JSON.parse(await readFile(p, "utf8"))

async function patchKey(id: string, patch: Record<string, unknown>) {
  const res = await fetch(`${base}/api/keys/${encodeURIComponent(id)}`, {
    method: "PATCH",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(patch),
  })
  return { status: res.status, json: await res.json().catch(() => null) }
}

// 1. Rotate the active account's key: pool, auth.json, and v2 service follow.
calls.length = 0
const r1 = await patchKey("acct-0", { apiKey: KEY_A2 })
check(r1.status === 200, "PATCH active key returns 200", r1)
check(r1.json?.cliSynced === true && r1.json?.v2?.activated === true, "PATCH reports live sync", r1.json)
const auth1 = await readJson(authFile)
check(auth1?.opencode?.key === KEY_A2, "auth.json switched to the rotated key", auth1)
const accs1 = await readJson(accountsFile)
check(accs1.accounts.length === 2, "old key not re-imported into the pool", accs1.accounts.map((a: any) => a.email))
check(
  accs1.accounts[0].apiKey === KEY_A2 && accs1.activeIndex === 0,
  "pool holds the rotated key on the active account",
)
check(
  creds.some((c) => c.value?.key === KEY_A2 && c.active),
  "v2 service has the rotated key active",
  creds.map((c) => [c.id, c.active]),
)
check(
  calls.some((c) => c.method === "POST" && c.path === "/api/credential") &&
    calls.some((c) => c.method === "POST" && c.path === `/api/credential/${credID(KEY_A2)}/activate`),
  "v2 create + activate called for the new key",
  calls.map((c) => `${c.method} ${c.path}`),
)
const cfg1 = await readFile(configFile, "utf8")
check(cfg1.includes(`"username": "a@test"`), "config username synced to the active account email", cfg1.slice(0, 120))

// 2. Same email on the next rotation: config file must not be rewritten
//    (no mtime bump -> no reload of config/plugins).
const before = await stat(configFile)
await Bun.sleep(30)
const r2 = await patchKey("acct-0", { apiKey: KEY_A3 })
check(r2.status === 200 && r2.json?.cliSynced === true && r2.json?.v2?.activated === true, "second rotation synced", r2.json)
const after = await stat(configFile)
check(
  before.mtimeMs === after.mtimeMs && before.ino === after.ino,
  "unchanged username leaves opencode.jsonc untouched",
  { before: before.mtimeMs, after: after.mtimeMs },
)
const auth2 = await readJson(authFile)
check(auth2?.opencode?.key === KEY_A3, "auth.json switched to the second rotated key", auth2)
check(
  creds.some((c) => c.value?.key === KEY_A3 && c.active),
  "v2 service active credential is the second rotated key",
)

// 3. Editing the non-active account must not touch auth.json / v2.
calls.length = 0
const r3 = await patchKey("acct-1", { apiKey: KEY_B2 })
check(r3.status === 200 && r3.json?.cliSynced === false && r3.json?.v2 === null, "non-active edit does not sync", r3.json)
const auth3 = await readJson(authFile)
check(auth3?.opencode?.key === KEY_A3, "auth.json untouched by non-active edit", auth3)
check(calls.length === 0, "no v2 calls for non-active edit", calls)

// 4. POST /api/keys/:id/active switches auth.json AND the v2 service.
calls.length = 0
const r4 = await fetch(`${base}/api/keys/acct-1/active`, { method: "POST" })
const j4 = await r4.json().catch(() => null)
check(r4.status === 200 && j4?.v2?.activated === true, "active switch syncs v2", j4)
const auth4 = await readJson(authFile)
check(auth4?.opencode?.key === KEY_B2, "active switch wrote auth.json", auth4)
check(
  creds.some((c) => c.value?.key === KEY_B2 && c.active),
  "active switch activated the v2 credential",
  creds.map((c) => [c.id, c.active]),
)
check((await readJson(accountsFile)).activeIndex === 1, "activeIndex moved to acct-1")

// 5. Email edit on the active account updates the config username.
const r5 = await patchKey("acct-1", { email: "b2@test" })
check(r5.status === 200 && r5.json?.cliSynced === true, "email edit on active account syncs", r5.json)
const cfg5 = await readFile(configFile, "utf8")
check(cfg5.includes(`"username": "b2@test"`), "config username updated by email edit", cfg5.slice(0, 120))

mock.stop(true)
console.log(failures === 0 ? "KEY ROTATION SYNC PASS" : `KEY ROTATION SYNC FAIL (${failures})`)
process.exit(failures === 0 ? 0 : 1)
