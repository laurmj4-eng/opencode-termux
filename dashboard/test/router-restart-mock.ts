// Isolated e2e for the PLDT router restart flow. A local mock router speaks the
// same token/login/reset/set.cgi sequence as the HG8145X6, so the real router is
// never rebooted. Wi-Fi reconnect is disabled with ROUTER_WIFI_DISABLE=1.
import { mkdtemp, writeFile } from "fs/promises"
import { tmpdir } from "os"
import { join } from "path"

const ROUTER_PORT = 18120
const DASH_PORT = 18119
const RAND_TOKEN = "a".repeat(48)
const RESET_TOKEN = "b".repeat(48)
const PASSWORD_B64 = Buffer.from("test-router-password", "utf8").toString("base64")

let failures = 0
function check(cond: unknown, label: string, detail?: unknown) {
  if (cond) {
    console.log(`PASS ${label}`)
  } else {
    failures += 1
    console.error(`FAIL ${label}`, detail ?? "")
  }
}

let loginOk = true
let restartHits = 0
const mock = Bun.serve({
  port: ROUTER_PORT,
  async fetch(req) {
    const url = new URL(req.url)
    if (url.pathname === "/__mode") {
      loginOk = url.searchParams.get("login") !== "bad"
      restartHits = 0
      return Response.json({ loginOk })
    }
    if (url.pathname === "/asp/GetRandCount.asp" && req.method === "POST") {
      return new Response(RAND_TOKEN)
    }
    if (url.pathname === "/login.cgi" && req.method === "POST") {
      const body = new URLSearchParams(await req.text())
      const valid =
        loginOk &&
        body.get("UserName") === "admin" &&
        body.get("PassWord") === PASSWORD_B64 &&
        body.get("Language") === "english" &&
        body.get("x.X_HW_Token") === RAND_TOKEN &&
        (req.headers.get("cookie") || "").includes("Cookie=body:Language:english:id=-1")
      if (!valid) return new Response("<script>var pageName='login.asp';</script>")
      return new Response("<script>var pageName='index.asp';</script>", {
        headers: { "set-cookie": "Cookie=sid=test123:Language:english:id=1;path=/;HttpOnly" },
      })
    }
    if (url.pathname === "/html/ssmp/reset/reset.asp") {
      if (!(req.headers.get("cookie") || "").includes("Cookie=sid=test123")) {
        return new Response("forbidden", { status: 403 })
      }
      return new Response(
        `<input type="hidden" name="onttoken" id="hwonttoken" value="${RESET_TOKEN}">`,
        { headers: { "content-type": "text/html" } },
      )
    }
    if (url.pathname === "/set.cgi" && req.method === "POST") {
      if (!(req.headers.get("cookie") || "").includes("Cookie=sid=test123")) {
        return new Response("forbidden", { status: 403 })
      }
      const body = new URLSearchParams(await req.text())
      if (!url.searchParams.get("x")?.includes("ResetBoard")) {
        return new Response("bad target", { status: 400 })
      }
      if (body.get("x.X_HW_Token") !== RESET_TOKEN) {
        return new Response("bad token", { status: 400 })
      }
      restartHits += 1
      return new Response("ok")
    }
    return new Response("mock router")
  },
})

const dir = await mkdtemp(join(tmpdir(), "oc-router-"))
const accountsFile = join(dir, "accounts.json")
const authFile = join(dir, "auth.json")
const configFile = join(dir, "opencode.jsonc")
const activeFile = join(dir, "active-account.json")
const usageFile = join(dir, "usage.json")
const recoveryFile = join(dir, "recovery.json")
await writeFile(accountsFile, JSON.stringify({ version: 1, activeIndex: 0, accounts: [] }))
await writeFile(authFile, JSON.stringify({}))
await writeFile(configFile, JSON.stringify({}))
await writeFile(usageFile, JSON.stringify({ version: 1, stats: [] }))
await writeFile(recoveryFile, JSON.stringify({}))

process.env.DASHBOARD_PORT = String(DASH_PORT)
process.env.ACCOUNTS_FILE = accountsFile
process.env.ACTIVE_ACCOUNT_FILE = activeFile
process.env.CLI_AUTH_FILE = authFile
process.env.OPENCODE_CONFIG_FILE = configFile
process.env.USAGE_FILE = usageFile
process.env.RECOVERY_CONFIG = recoveryFile
process.env.ROUTER_BASE_URL = `http://127.0.0.1:${ROUTER_PORT}`
process.env.ROUTER_USERNAME = "admin"
process.env.ROUTER_PASSWORD = "test-router-password"
process.env.ROUTER_WIFI_DISABLE = "1"
process.env.ROUTER_RESTART_COOLDOWN_MS = "0"
process.env.ROUTER_STATE_FILE = join(dir, "router-restart.json")

await import("../src/server.ts")
await Bun.sleep(150)

const base = `http://127.0.0.1:${DASH_PORT}`
const post = (body: unknown) =>
  fetch(`${base}/api/router/restart`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  })

async function waitForRestart(timeoutMs = 20000) {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    const data: any = await (await fetch(`${base}/api/router/status`)).json()
    if (data.restart?.state !== "running") return data.restart
    await Bun.sleep(200)
  }
  throw new Error("restart did not finish")
}

// 1. Status is exposed and Wi-Fi is disabled for the test.
const status = (await (await fetch(`${base}/api/router/status`)).json()) as any
check(status.ok === true, "status ok", status)
check(status.baseUrl === `http://127.0.0.1:${ROUTER_PORT}`, "status baseUrl", status.baseUrl)
check(status.wifi?.state === "disabled", "wifi reconnect disabled in test", status.wifi)
check(status.restart?.state === "idle", "restart starts idle", status.restart)

// 2. Validation rejects a missing confirm flag.
const invalid = await post({})
check(invalid.status === 400, "missing confirm -> 400", invalid.status)

// 3. Dry run logs in and reads the restart token without posting set.cgi.
const dry = await post({ confirm: true, dryRun: true })
check(dry.status === 202, "dry run -> 202", dry.status)
const dryDone = await waitForRestart()
check(dryDone.state === "done" && dryDone.dryRun === true, "dry run completes", dryDone)
check(restartHits === 0, "dry run never posts restart", restartHits)

// 4. Bad credentials fail before the restart command.
await fetch(`http://127.0.0.1:${ROUTER_PORT}/__mode?login=bad`)
const bad = await post({ confirm: true })
check(bad.status === 202, "bad login attempt accepted async", bad.status)
const badDone = await waitForRestart()
check(badDone.state === "failed", "bad credentials fail", badDone)
check(/login failed/.test(String(badDone.error)), "failure names login", badDone.error)
check(restartHits === 0, "bad credentials never post restart", restartHits)

// 5. Full flow: login -> token -> set.cgi -> router online.
await fetch(`http://127.0.0.1:${ROUTER_PORT}/__mode?login=ok`)
const run = await post({ confirm: true })
check(run.status === 202, "restart -> 202", run.status)
const dup = await post({ confirm: true })
check(dup.status === 409, "second restart while running -> 409", dup.status)
const done = await waitForRestart()
check(done.state === "done", "restart completes", done)
check(restartHits === 1, "restart posted exactly once", restartHits)
check(done.steps?.some((s: string) => s.includes("router login ok")), "login step recorded", done.steps)
check(done.steps?.some((s: string) => s.includes("restart command sent")), "restart step recorded", done.steps)

mock.stop(true)
console.log(failures === 0 ? "ROUTER E2E PASS" : `ROUTER E2E FAIL (${failures})`)
process.exit(failures === 0 ? 0 : 1)
