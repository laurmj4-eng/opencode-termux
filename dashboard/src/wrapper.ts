#!/usr/bin/env bun

import { spawn } from "child_process"
import { join } from "path"
import { existsSync } from "fs"

const CONFIG_DIR = join(
  process.env.HOME || process.env.USERPROFILE || "",
  ".config",
  "opencode",
)
const ACCOUNTS_FILE = join(CONFIG_DIR, "opencode-accounts.json")
const PORT = parseInt(process.env.DASHBOARD_PORT || "8099")
const DASHBOARD_URL = `http://localhost:${PORT}`

type PoolAccount = {
  id?: string
  email?: string
  label?: string
  apiKey?: string
  key?: string
  enabled?: boolean
  disabled?: boolean
  status?: string
  latency?: number
  [k: string]: unknown
}

type AccountsResponse = {
  activeIndex: number
  cliIndex: number
  accounts: PoolAccount[]
}

function which(cmd: string): string | null {
  if (typeof Bun !== "undefined" && Bun.which) return Bun.which(cmd)
  return null
}

function openUrl(url: string) {
  if (process.platform === "win32") {
    spawn("cmd", ["/c", "start", "", url], { detached: true, stdio: "ignore" }).unref()
    return
  }
  if (process.platform === "darwin") {
    spawn("open", [url], { detached: true, stdio: "ignore" }).unref()
    return
  }
  const opener = which("termux-open-url") || which("termux-open") || which("xdg-open")
  if (!opener) {
    console.log(`Open ${url} in a browser.`)
    return
  }
  spawn(opener, [url], { detached: true, stdio: "ignore" }).unref()
}

function isDashboardRunning(): Promise<boolean> {
  return fetch(`${DASHBOARD_URL}/api/accounts`, { signal: AbortSignal.timeout(2000) })
    .then((res) => res.ok)
    .catch(() => false)
}

async function startDashboard() {
  if (await isDashboardRunning()) return
  console.log("Starting OpenCode Dashboard...")
  const runtime = process.execPath || "bun"
  const server = spawn(runtime, ["run", join(import.meta.dir, "server.ts")], {
    detached: true,
    stdio: "ignore",
    env: { ...process.env, DASHBOARD_PORT: String(PORT) },
  })
  server.unref()
  for (let i = 0; i < 30; i++) {
    await new Promise((r) => setTimeout(r, 500))
    if (await isDashboardRunning()) return
  }
  throw new Error(`dashboard did not start on ${DASHBOARD_URL}`)
}

async function fetchAccounts(): Promise<AccountsResponse> {
  const res = await fetch(`${DASHBOARD_URL}/api/accounts`, {
    signal: AbortSignal.timeout(5000),
  })
  if (!res.ok) throw new Error(`GET /api/accounts -> HTTP ${res.status}`)
  return (await res.json()) as AccountsResponse
}

async function post(path: string): Promise<any> {
  const res = await fetch(`${DASHBOARD_URL}${path}`, {
    method: "POST",
    signal: AbortSignal.timeout(15000),
  })
  return res.json().catch(() => ({}))
}

function keyOf(acc: PoolAccount): string {
  return String(acc.apiKey || acc.key || "")
}

function isEnabled(acc: PoolAccount): boolean {
  if (typeof acc.enabled === "boolean") return acc.enabled
  return !acc.disabled
}

function labelOf(acc: PoolAccount): string {
  return String(acc.label || acc.email || acc.id || "(unnamed)")
}

function pad(text: string, width: number): string {
  return text.length >= width ? text.slice(0, width) : text + " ".repeat(width - text.length)
}

function renderTable(data: AccountsResponse, cursor: number, status: string): string {
  const rows = data.accounts
  const widths = {
    idx: Math.max(1, String(rows.length).length),
    key: Math.max(15, ...rows.map((a) => keyOf(a).length)),
    label: Math.max(7, ...rows.map((a) => labelOf(a).length)),
  }
  const out: string[] = []
  out.push(`OpenCode accounts  ${DASHBOARD_URL}`)
  out.push("")
  out.push(
    `  ${pad("#", widths.idx)}  ${pad("", 1)} ${pad("ON", 2)}  ${pad("KEY", widths.key)}  ${pad("ACCOUNT", widths.label)}  CLI`,
  )
  rows.forEach((acc, i) => {
    const active = i === data.activeIndex
    const marker = active ? "\u001b[32m\u25cf\u001b[39m" : "\u001b[2m\u00b7\u001b[22m"
    const cursorMark = i === cursor ? "\u001b[36m>\u001b[39m" : " "
    out.push(
      `${cursorMark} ${pad(String(i + 1), widths.idx)}  ${marker} ${pad(isEnabled(acc) ? "on" : "off", 2)}  ` +
        `${pad(keyOf(acc), widths.key)}  ${pad(labelOf(acc), widths.label)}  ` +
        (i === data.cliIndex ? "sync" : ""),
    )
  })
  if (rows.length === 0) out.push("(no accounts yet - add keys in the dashboard)")
  out.push("")
  out.push(status)
  out.push("")
  out.push("up/down move   enter select   space toggle   r refresh   q quit")
  return out.join("\n")
}

async function runTable() {
  await startDashboard()
  let data = await fetchAccounts()
  const interactive = Boolean(process.stdin.isTTY && process.stdout.isTTY)

  if (!interactive) {
    console.log(renderTable(data, -1, ""))
    return
  }

  let cursor = data.accounts.length
    ? Math.min(Math.max(data.activeIndex, 0), data.accounts.length - 1)
    : 0
  let status = ""
  let busy = false

  process.stdout.write("\u001b[?1049h\u001b[?25l")
  const draw = () => {
    process.stdout.write("\u001b[H\u001b[2J" + renderTable(data, cursor, status))
  }
  const cleanup = () => {
    process.stdout.write("\u001b[?1049l\u001b[?25h")
    process.stdin.setRawMode?.(false)
    process.stdin.pause()
  }
  const refresh = async () => {
    data = await fetchAccounts()
    if (cursor >= data.accounts.length) cursor = Math.max(0, data.accounts.length - 1)
  }

  process.stdin.setRawMode?.(true)
  process.stdin.resume()
  draw()

  process.stdin.on("data", async (buf: Buffer) => {
    const key = buf.toString()
    if (key === "\u0003" || key === "q" || key === "Q") {
      cleanup()
      process.exit(0)
    }
    if (busy) return
    if (key === "\u001b[A" || key === "\u001bOA" || key === "k") {
      cursor = Math.max(0, cursor - 1)
      draw()
      return
    }
    if (key === "\u001b[B" || key === "\u001bOB" || key === "j") {
      cursor = Math.min(Math.max(0, data.accounts.length - 1), cursor + 1)
      draw()
      return
    }
    if (key === "r" || key === "R") {
      busy = true
      status = "refreshing..."
      draw()
      try {
        await refresh()
        status = ""
      } catch (e: any) {
        status = `refresh failed: ${e?.message || e}`
      }
      busy = false
      draw()
      return
    }
    if (data.accounts.length === 0) return
    if (key === "\r" || key === "\n" || key === "s" || key === "S") {
      busy = true
      status = `selecting #${cursor + 1}...`
      draw()
      try {
        const result = await post(`/api/select/${cursor}`)
        if (result?.error) throw new Error(result.error)
        await refresh()
        status = `active -> #${data.activeIndex + 1}${result.cliSynced ? " (CLI auth synced - restart opencode to apply)" : " (CLI sync failed - see dashboard)"}`
      } catch (e: any) {
        status = `select failed: ${e?.message || e}`
      }
      busy = false
      draw()
      return
    }
    if (key === " " || key === "t" || key === "T") {
      busy = true
      status = `toggling #${cursor + 1}...`
      draw()
      try {
        const result = await post(`/api/toggle/${cursor}`)
        if (result?.error) throw new Error(result.error)
        await refresh()
        status = `#${cursor + 1} ${result.enabled ? "enabled" : "disabled"}`
      } catch (e: any) {
        status = `toggle failed: ${e?.message || e}`
      }
      busy = false
      draw()
      return
    }
  })
}

function usage() {
  console.log(`oc - OpenCode dashboard / account table

  oc                 start the dashboard, open it in a browser, run opencode
  oc accounts        terminal multi-account table (alias: table, tui)
  oc --help          this help

The table reads and switches the same pool the dashboard serves
(${ACCOUNTS_FILE}). Selecting an account also syncs the CLI auth file.`)
}

async function main() {
  const args = process.argv.slice(2)
  const cmd = args[0]

  if (cmd === "--help" || cmd === "-h" || cmd === "help") {
    usage()
    return
  }

  if (cmd === "accounts" || cmd === "table" || cmd === "tui") {
    await runTable()
    return
  }

  await startDashboard()
  console.log(`Dashboard: ${DASHBOARD_URL}`)
  openUrl(DASHBOARD_URL)

  if (process.platform === "win32") {
    const child = spawn(
      "powershell.exe",
      [
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        "C:\\Users\\emili\\AppData\\Roaming\\npm\\opencode.ps1",
        ...args,
      ],
      { stdio: "inherit" },
    )
    child.on("exit", (code) => process.exit(code ?? 0))
    return
  }

  const opener = which("opencode")
  if (!opener) {
    console.error("opencode not found on PATH; run it yourself.")
    return
  }
  const child = spawn(opener, args, { stdio: "inherit" })
  child.on("exit", (code) => process.exit(code ?? 0))
}

main().catch((e) => {
  console.error(`oc: ${e?.message || e}`)
  process.exit(1)
})
