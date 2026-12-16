#!/usr/bin/env bun

import { readFileSync, writeFileSync, existsSync } from "fs"
import { join } from "path"
import { applyCliSync } from './cli-sync'

const CONFIG_DIR = join(
  process.env.HOME || process.env.USERPROFILE || "",
  ".config",
  "opencode",
)
const ACCOUNTS_FILE = join(CONFIG_DIR, "opencode-accounts.json")

const CLI_AUTH_FILE = join(
  process.env.HOME || process.env.USERPROFILE || "",
  ".local",
  "share",
  "opencode",
  "auth.json",
)

interface Account {
  id: string
  email: string
  apiKey: string
  enabled: boolean
  quota?: { status: string; latency: number; modelsCount: number }
}

interface AccountsFile {
  version: number
  activeIndex: number
  accounts: Account[]
}

function loadAccounts(): AccountsFile {
  return JSON.parse(readFileSync(ACCOUNTS_FILE, "utf-8"))
}

function saveAccounts(data: AccountsFile) {
  writeFileSync(ACCOUNTS_FILE, JSON.stringify(data, null, 2))
}

function loadCliAuth(): Record<string, any> {
  try {
    return JSON.parse(readFileSync(CLI_AUTH_FILE, "utf-8"))
  } catch {
    return {}
  }
}

function saveCliAuth(data: Record<string, any>) {
  writeFileSync(CLI_AUTH_FILE, JSON.stringify(data, null, 2))
}

async function probeKey(account: Account): Promise<{ ok: boolean; latency: number }> {
  const start = Date.now()
  try {
    const res = await fetch("https://opencode.ai/zen/v1/models", {
      headers: {
        Authorization: `Bearer ${account.apiKey}`,
        "User-Agent": "opencode/1.18.31",
      },
      signal: AbortSignal.timeout(8000),
    })
    const latency = Date.now() - start
    return { ok: res.ok, latency }
  } catch {
    return { ok: false, latency: Date.now() - start }
  }
}

// Colors
const G = "\x1b[32m"
const Y = "\x1b[33m"
const R = "\x1b[31m"
const D = "\x1b[2m"
const B = "\x1b[1m"
const DIM = "\x1b[90m"
const RESET = "\x1b[0m"

function maskKey(key: string): string {
  return key.slice(0, 5) + "***" + key.slice(-4)
}

async function main() {
  const data = loadAccounts()
  const accounts = data.accounts

  // Probe all enabled keys in parallel
  const enabled = accounts
    .map((a, i) => ({ ...a, index: i }))
    .filter((a) => a.enabled)

  if (enabled.length === 0) {
    console.log(`${R}No enabled keys found.${RESET}`)
    process.exit(1)
  }

  process.stdout.write(`${DIM}Probing ${enabled.length} keys...${RESET}\r`)

  const results = await Promise.all(
    enabled.map(async (a) => {
      const result = await probeKey(a)
      return { ...a, ...result }
    }),
  )

  // Sort: working first (by latency), then failed
  const working = results.filter((r) => r.ok).sort((a, b) => a.latency - b.latency)
  const failed = results.filter((r) => !r.ok)

  // Clear the probing line
  process.stdout.write(" ".repeat(50) + "\r")

  // Print results
  console.log(`\n${B}${G}  OpenCode Key Selector${RESET}\n`)

  for (const [i, r] of working.entries()) {
    const isActive = r.index === data.activeIndex
    const latencyColor = r.latency < 500 ? G : r.latency < 1000 ? Y : R
    const marker = isActive ? `${G}${B}*${RESET}` : `${DIM} ${RESET}`
    console.log(
      `  ${marker} ${B}${i + 1}${RESET}  ${r.email.padEnd(28)} ${maskKey(r.apiKey).padEnd(20)} ${latencyColor}${String(r.latency).padStart(5)}ms${RESET} ${DIM}${r.quota?.modelsCount || 74} models${RESET}`,
    )
  }

  if (failed.length > 0) {
    console.log(`${DIM}  ---${RESET}`)
    for (const r of failed) {
      console.log(
        `    ${DIM}${r.email.padEnd(28)} ${maskKey(r.apiKey).padEnd(20)} ${R}FAIL${RESET}`,
      )
    }
  }

  console.log()

  // Auto-select the fastest working key if current is not working
  const currentAccount = accounts[data.activeIndex]
  const currentResult = results.find((r) => r.index === data.activeIndex)

  const allowSwitch = process.argv.includes("--switch") || process.env.AUTO_SELECT_SWITCH === "1"
  if (!allowSwitch) {
    console.log(`${DIM}  Key switching disabled: the dashboard selection is pinned (pass --switch to re-enable).${RESET}`)
    return
  }

  if (currentResult && !currentResult.ok && working.length > 0) {
    const best = working[0]
    data.activeIndex = best.index
    saveAccounts(data)
    // Sync to CLI auth.json so the running CLI picks up the new key
    const authData = loadCliAuth()
    const syncResult = applyCliSync(data.accounts as any, best.index, authData)
    saveCliAuth(syncResult.authData)
    if (syncResult.imported) saveAccounts(data)
    console.log(
      `${Y}  Current key (${currentAccount.email}) is down. Switched to ${best.email}${RESET}`,
    )
  } else if (working.length > 0) {
    const currentLatency = currentResult?.ok ? currentResult.latency : Infinity
    const bestLatency = working[0].latency
    if (bestLatency < currentLatency * 0.7 && working[0].index !== data.activeIndex) {
      const best = working[0]
      data.activeIndex = best.index
      saveAccounts(data)
      // Sync to CLI auth.json so the running CLI picks up the new key
      const authData = loadCliAuth()
      const syncResult = applyCliSync(data.accounts as any, best.index, authData)
      saveCliAuth(syncResult.authData)
      if (syncResult.imported) saveAccounts(data)
      console.log(
        `${G}  Auto-selected faster key: ${best.email} (${best.latency}ms)${RESET}`,
      )
    }
  }
}

main()
