// V2 credential bridge.
//
// OpenCode 2 (v2.3.2) keeps provider credentials in its own background-service
// store, not in ~/.local/share/opencode/auth.json. The service exposes a local
// HTTP API:
//
//   GET  /api/credential                        -> list credentials (with keys)
//   POST /api/credential                        -> create one (activate cursor)
//   POST /api/credential/{credentialID}/activate-> switch the active credential
//
// Activating is live: the running TUI service switches the credential for the
// next model request and emits a credential.switched event. No restart.
//
// Auth to the local service is HTTP Basic with username "opencode" and the
// per-service password stored in ~/.config/opencode/service.json.
//
// This module is best-effort: if the service is down or the API shape changes,
// the caller still keeps the legacy auth.json sync and reports the error.

import { execFile } from "node:child_process"
import { createHash } from "node:crypto"
import { readFile } from "node:fs/promises"
import { join } from "node:path"
import { promisify } from "node:util"

const execFileAsync = promisify(execFile)

const CONFIG_DIR = join(
  process.env.HOME || process.env.USERPROFILE || "",
  ".config",
  "opencode",
)

export interface V2SyncResult {
  activated: boolean
  credentialID?: string
  error?: string
}

interface ServiceTarget {
  base: string
  password: string
  at: number
}

let cachedTarget: ServiceTarget | null = null
const TARGET_TTL_MS = 30_000

async function readServicePassword(): Promise<string> {
  try {
    const raw = await readFile(join(CONFIG_DIR, "service.json"), "utf8")
    const parsed = JSON.parse(raw)
    return typeof parsed?.password === "string" ? parsed.password : ""
  } catch {
    return ""
  }
}

async function resolveServiceTarget(force = false): Promise<ServiceTarget> {
  const now = Date.now()
  if (!force && cachedTarget && now - cachedTarget.at < TARGET_TTL_MS) return cachedTarget

  const password = await readServicePassword()
  if (!password) throw new Error("service.json password missing")

  let base = (process.env.OPENCODE_SERVICE_URL || "").trim()
  if (!base) {
    const bin = process.env.OPENCODE_SERVICE_BIN || "opencode-1"
    const { stdout } = await execFileAsync(bin, ["service", "status"], {
      timeout: 10_000,
    })
    const match = String(stdout).match(/https?:\/\/[^\s]+/)
    if (!match) throw new Error(`service status did not print a URL: ${String(stdout).slice(0, 120)}`)
    base = match[0]
  }

  base = base.replace(/\/+$/, "")
  const target: ServiceTarget = { base, password, at: now }
  cachedTarget = target
  return target
}

function basicAuth(password: string): string {
  return `Basic ${Buffer.from(`opencode:${password}`).toString("base64")}`
}

async function apiFetch(
  path: string,
  init: RequestInit = {},
  retry = true,
): Promise<Response> {
  const target = await resolveServiceTarget()
  let res: Response
  try {
    res = await fetch(`${target.base}${path}`, {
      ...init,
      headers: {
        authorization: basicAuth(target.password),
        "content-type": "application/json",
        ...(init.headers || {}),
      },
    })
  } catch (e) {
    if (!retry) throw e
    // The background service may have restarted on a new port. Resolve again.
    cachedTarget = null
    const fresh = await resolveServiceTarget(true)
    res = await fetch(`${fresh.base}${path}`, {
      ...init,
      headers: {
        authorization: basicAuth(fresh.password),
        "content-type": "application/json",
        ...(init.headers || {}),
      },
    })
  }
  return res
}

interface CredentialEntry {
  id: string
  integrationID: string
  label: string
  active: boolean
  value?: { type?: string; key?: string }
}

async function listCredentials(): Promise<CredentialEntry[]> {
  const res = await apiFetch("/api/credential")
  if (!res.ok) throw new Error(`credential list -> ${res.status} ${(await res.text()).slice(0, 160)}`)
  const body = (await res.json()) as { data?: CredentialEntry[] }
  return Array.isArray(body?.data) ? body.data : []
}

function credentialIDForKey(key: string): string {
  return `cyberstrike-${createHash("sha256").update(key).digest("hex").slice(0, 16)}`
}

// Make the dashboard account's key the active credential of the running
// OpenCode service. Reuses an existing credential when the same key is already
// stored so the service's own labels (e.g. "OpenCode Console") are preserved.
export async function syncActiveToV2(email: string, apiKey: string): Promise<V2SyncResult> {
  try {
    if (!apiKey) return { activated: false, error: "no api key" }

    const entries = await listCredentials()
    const matches = entries.filter(
      (c) =>
        c.integrationID === "opencode" &&
        c.value?.type === "key" &&
        c.value?.key === apiKey,
    )
    const existing = matches[0]

    let credentialID = existing?.id
    if (!credentialID) {
      credentialID = credentialIDForKey(apiKey)
      if (entries.some((c) => c.id === credentialID)) {
        credentialID = `${credentialID}-${Date.now().toString(36)}`
      }
      const createRes = await apiFetch("/api/credential", {
        method: "POST",
        body: JSON.stringify({
          id: credentialID,
          integrationID: "opencode",
          label: email || "CyberStrike account",
          value: { type: "key", key: apiKey },
          activate: false,
        }),
      })
      if (!createRes.ok) {
        throw new Error(`credential create -> ${createRes.status} ${(await createRes.text()).slice(0, 160)}`)
      }
    }

    const activateRes = await apiFetch(
      `/api/credential/${encodeURIComponent(credentialID)}/activate`,
      { method: "POST" },
    )
    if (!activateRes.ok) {
      throw new Error(`credential activate -> ${activateRes.status} ${(await activateRes.text()).slice(0, 160)}`)
    }
    return { activated: true, credentialID }
  } catch (e: any) {
    return { activated: false, error: e?.message || String(e) }
  }
}

export async function activeV2Credential(): Promise<CredentialEntry | null> {
  try {
    const entries = await listCredentials()
    return entries.find((c) => c.active) || null
  } catch {
    return null
  }
}
