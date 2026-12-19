import { readFile, writeFile, rename, mkdir } from "fs/promises"
import { dirname, join } from "path"

const CONFIG_DIR = join(
  process.env.HOME || process.env.USERPROFILE || "",
  ".config",
  "opencode",
)
export const ACCOUNTS_FILE = process.env.ACCOUNTS_FILE || join(CONFIG_DIR, "opencode-accounts.json")

export interface AccountQuota {
  status: string
  latency: number
  modelsCount: number
  lastChecked: number
}

type KeyField = "apiKey"
type KeyHolder = { [K in KeyField]: string }

export interface Account extends KeyHolder {
  [k: string]: unknown
  id: string
  email: string
  enabled: boolean
  addedAt: number
  lastUsed: number
  status: string
  quota?: AccountQuota
  cooldownUntil: number
}

export interface AccountsFile {
  version: number
  activeIndex: number
  accounts: Account[]
}

/** Fields a client may write. `id`, `addedAt` and computed fields are server-owned. */
export type AccountPatch = Partial<
  Pick<Account, "email" | "apiKey" | "enabled" | "status" | "cooldownUntil" | "lastUsed" | "quota">
>

export class StoreError extends Error {
  status: number
  constructor(message: string, status = 400) {
    super(message)
    this.name = "StoreError"
    this.status = status
  }
}

// Serialize every read-modify-write through one queue. Two concurrent
// /api/keys PATCHes would otherwise both read the same snapshot and the
// second save would silently clobber the first.
let queue: Promise<unknown> = Promise.resolve()

function withLock<T>(fn: () => Promise<T>): Promise<T> {
  const run = queue.then(fn, fn)
  // Keep the chain alive even when a mutation rejects.
  queue = run.then(
    () => undefined,
    () => undefined,
  )
  return run
}

let counter = 0
export function generateId(): string {
  counter += 1
  return `opencode-${Date.now().toString(36)}-${counter.toString(36)}`
}

export function maskKey(key: string): string {
  if (!key) return ""
  return key.slice(0, 8) + "..." + key.slice(-4)
}

// Reject a masked placeholder if the UI (or an API client) sends one back on
// create/update. Storing it corrupts the pool and later produces the CLI's
// "Invalid credential" error.
export function isMaskedKey(key: string): boolean {
  return key.includes("...") || key.includes("*")
}

export type MaskedAccount = Omit<Account, KeyField> & {
  apiKey: string
  apiKeyMasked: string
}

// Overwrites the stored key rather than adding a masked sibling: a masked
// copy alongside the original would still serialize the real secret.
export function maskAccount(acc: Account): MaskedAccount {
  const masked = maskKey(acc.apiKey)
  return { ...acc, apiKey: masked, apiKeyMasked: masked }
}

// Atomic write: a concurrent reader (including the opencode CLI) never sees
// half-written JSON. Matches the tmp+rename pattern already used for auth.json.
export async function saveAccounts(data: AccountsFile): Promise<void> {
  await mkdir(dirname(ACCOUNTS_FILE), { recursive: true })
  const tmp = `${ACCOUNTS_FILE}.tmp-${process.pid}-${Date.now()}`
  await writeFile(tmp, JSON.stringify(data, null, 2))
  await rename(tmp, ACCOUNTS_FILE)
}

function normalize(raw: any): AccountsFile {
  const accounts: Account[] = Array.isArray(raw?.accounts) ? raw.accounts : []
  for (const acc of accounts) {
    if (!acc.id) acc.id = generateId()
    if (typeof acc.enabled !== "boolean") acc.enabled = true
    if (typeof acc.addedAt !== "number") acc.addedAt = Date.now()
    if (typeof acc.lastUsed !== "number") acc.lastUsed = 0
    if (typeof acc.cooldownUntil !== "number") acc.cooldownUntil = 0
    if (typeof acc.status !== "string") acc.status = "active"
  }
  const activeIndex =
    Number.isInteger(raw?.activeIndex) && raw.activeIndex >= 0 && raw.activeIndex < accounts.length
      ? raw.activeIndex
      : 0
  return { version: Number(raw?.version) || 1, activeIndex, accounts }
}

export async function loadAccounts(): Promise<AccountsFile> {
  try {
    const raw = await readFile(ACCOUNTS_FILE, "utf-8")
    return normalize(JSON.parse(raw.replace(/^\uFEFF/, "")))
  } catch (err: any) {
    if (err?.code === "ENOENT") return { version: 1, activeIndex: 0, accounts: [] }
    if (err instanceof SyntaxError) {
      throw new StoreError(`accounts file is not valid JSON: ${ACCOUNTS_FILE}`, 500)
    }
    throw err
  }
}

export function indexOfId(data: AccountsFile, id: string): number {
  return data.accounts.findIndex((a) => a.id === id)
}

export function activeId(data: AccountsFile): string | null {
  return data.accounts[data.activeIndex]?.id ?? null
}

// Mutate helper: loads, runs fn, saves, returns fn's result. Whole cycle is
// inside the lock so concurrent requests cannot interleave.
function mutate<T>(fn: (data: AccountsFile) => T | Promise<T>): Promise<T> {
  return withLock(async () => {
    const data = await loadAccounts()
    const result = await fn(data)
    await saveAccounts(data)
    return result
  })
}

export function getAccount(data: AccountsFile, id: string): Account {
  const acc = data.accounts[indexOfId(data, id)]
  if (!acc) throw new StoreError(`No account with id ${id}`, 404)
  return acc
}

export interface CreateInput {
  email: string
  apiKey: string
  enabled?: boolean
}

export function createAccount(data: AccountsFile, input: CreateInput): Account {
  const email = String(input.email ?? "").trim()
  const apiKey = String(input.apiKey ?? "").trim()
  if (!email) throw new StoreError("Missing email")
  if (!apiKey) throw new StoreError("Missing apiKey")
  if (isMaskedKey(apiKey)) throw new StoreError("apiKey looks masked — paste the full key")
  const dupe = data.accounts.findIndex((a) => a.apiKey === apiKey)
  if (dupe >= 0) {
    throw new StoreError("Key already exists", 409)
  }
  const acc: Account = {
    id: generateId(),
    email,
    apiKey,
    enabled: input.enabled !== false,
    addedAt: Date.now(),
    lastUsed: 0,
    status: "active",
    cooldownUntil: 0,
  }
  data.accounts.push(acc)
  return acc
}

const EDITABLE: ReadonlyArray<keyof AccountPatch> = [
  "email",
  "apiKey",
  "enabled",
  "status",
  "cooldownUntil",
  "lastUsed",
  "quota",
]

export function updateAccount(
  data: AccountsFile,
  id: string,
  patch: AccountPatch,
): Account {
  const idx = indexOfId(data, id)
  if (idx < 0) throw new StoreError(`No account with id ${id}`, 404)
  const acc = data.accounts[idx]

  for (const field of EDITABLE) {
    const value = patch[field]
    if (value === undefined) continue
    switch (field) {
      case "email": {
        const email = String(value).trim()
        if (!email) throw new StoreError("email cannot be empty")
        acc.email = email
        break
      }
      case "apiKey": {
        const apiKey = String(value).trim()
        if (!apiKey) throw new StoreError("apiKey cannot be empty")
        if (isMaskedKey(apiKey)) throw new StoreError("apiKey looks masked — paste the full key")
        if (apiKey !== acc.apiKey) {
          const dupe = data.accounts.findIndex(
            (a, i) => i !== idx && a.apiKey === apiKey,
          )
          if (dupe >= 0) throw new StoreError("Key already exists", 409)
        }
        acc.apiKey = apiKey
        break
      }
      case "enabled":
        acc.enabled = Boolean(value)
        break
      case "status":
        acc.status = String(value)
        break
      case "cooldownUntil":
        acc.cooldownUntil = Number(value) || 0
        break
      case "lastUsed":
        acc.lastUsed = Number(value) || 0
        break
      case "quota":
        acc.quota = value as AccountQuota
        break
    }
  }
  return acc
}

export function removeAccount(data: AccountsFile, id: string): Account {
  const idx = indexOfId(data, id)
  if (idx < 0) throw new StoreError(`No account with id ${id}`, 404)
  if (idx === data.activeIndex) {
    throw new StoreError("Cannot remove active key")
  }
  const [removed] = data.accounts.splice(idx, 1)
  // Deleting before the active slot shifts every later account down by one.
  if (idx < data.activeIndex) data.activeIndex -= 1
  return removed
}

export function setActiveById(data: AccountsFile, id: string): Account {
  const idx = indexOfId(data, id)
  if (idx < 0) throw new StoreError(`No account with id ${id}`, 404)
  data.activeIndex = idx
  return data.accounts[idx]
}

// --- Locked public API (what the HTTP routes call) -------------------------

export const create = (input: CreateInput) => mutate((d) => createAccount(d, input))
export const update = (id: string, patch: AccountPatch) =>
  mutate((d) => updateAccount(d, id, patch))
export const remove = (id: string) => mutate((d) => removeAccount(d, id))
export const setActive = (id: string) => mutate((d) => setActiveById(d, id))
export function toggleAccount(data: AccountsFile, id: string): Account {
  const acc = getAccount(data, id)
  return updateAccount(data, id, { enabled: !acc.enabled })
}

export const toggle = (id: string) => mutate((d) => toggleAccount(d, id))

/**
 * Legacy index-addressed entry points. The dashboard UI and the failover proxy
 * both predate the id-based API; these keep them working while the REST routes
 * become the supported surface.
 */
export const createAt = (index: number, input: CreateInput) =>
  mutate((d) => {
    const acc = createAccount(d, input)
    const at = Number.isInteger(index) ? Math.max(0, Math.min(index, d.accounts.length - 1)) : 0
    d.accounts.splice(at, 0, acc)
    d.accounts.pop()
    if (at <= d.activeIndex) d.activeIndex += 1
    return acc
  })

export const removeAt = (index: number) =>
  mutate((d) => {
    const acc = d.accounts[index]
    if (!acc) throw new StoreError("Invalid index", 400)
    return removeAccount(d, acc.id)
  })

export const updateAt = (index: number, patch: AccountPatch) =>
  mutate((d) => {
    const acc = d.accounts[index]
    if (!acc) throw new StoreError("Invalid index", 400)
    return updateAccount(d, acc.id, patch)
  })

export const toggleAt = (index: number) =>
  mutate((d) => {
    const acc = d.accounts[index]
    if (!acc) throw new StoreError("Invalid index", 400)
    return updateAccount(d, acc.id, { enabled: !acc.enabled })
  })

export const setActiveAt = (index: number) =>
  mutate((d) => {
    const acc = d.accounts[index]
    if (!acc) throw new StoreError("Invalid index", 400)
    return setActiveById(d, acc.id)
  })

/**
 * Mark the current key cooled and promote the next enabled key that holds a
 * usable credential. Whole cycle runs inside the store lock, so a manual
 * Select cannot interleave with proxy recovery.
 */
export const selectNextHealthy = (fromIndex: number, cooldownMs: number, status = "cooldown") =>
  mutate((d) => {
    const now = Date.now()
    const from = d.accounts[fromIndex]
    if (from) {
      from.cooldownUntil = now + Math.max(0, cooldownMs)
      from.status = status
    }
    for (let offset = 1; offset <= d.accounts.length; offset++) {
      const idx = (fromIndex + offset) % d.accounts.length
      const acc = d.accounts[idx]
      if (acc.enabled && acc.apiKey && (!acc.cooldownUntil || acc.cooldownUntil < now)) {
        d.activeIndex = idx
        return { index: idx, account: acc }
      }
    }
    return null
  })

/**
 * Boss free-usage rotation. Nothing is recorded: the failed key is left as it
 * is and the next enabled key is chosen, because the limit is per key *and* per
 * WAN IP and a key that limited earlier can serve again. `tried` keeps the walk
 * to one pass over the pool per request.
 */
export const selectNextQuotaKey = (fromIndex: number, tried: ReadonlySet<number> = new Set()) =>
  mutate((d) => {
    for (let offset = 1; offset <= d.accounts.length; offset++) {
      const idx = (fromIndex + offset) % d.accounts.length
      if (tried.has(idx)) continue
      const acc = d.accounts[idx]
      if (!acc.enabled || !acc.apiKey) continue
      // Clear any exhaustion record left behind by an earlier build.
      acc.status = "active"
      acc.cooldownUntil = 0
      d.activeIndex = idx
      return { index: idx, account: acc }
    }
    return null
  })

export const touchAccount = (index: number) =>
  mutate((d) => {
    const acc = d.accounts[index]
    if (acc) {
      acc.lastUsed = Date.now()
      // A 2xx from upstream proves the key serves again; clear any stale
      // dead/cooldown marker so the dashboard reflects live health.
      acc.status = "active"
      acc.cooldownUntil = 0
    }
    return acc
  })

export const markCooldown = (index: number, cooldownMs: number, status = "cooldown") =>
  mutate((d) => {
    const acc = d.accounts[index]
    if (!acc) return null
    acc.cooldownUntil = Date.now() + Math.max(0, cooldownMs)
    acc.status = status
    return acc
  })

/** Last resort after an IP rotation: give every key one fresh chance.
 *  The key that just failed is skipped and kept cooling for `exceptCooldownMs`
 *  so the retry never lands on the same key. Returns the next enabled index. */
/** Clear every runtime limit marker, e.g. after a router restart changed the
 *  WAN IP. The active key pointer is left untouched. */
export const clearAllCooldowns = () =>
  mutate((d) => {
    for (const acc of d.accounts) {
      acc.cooldownUntil = 0
      acc.status = "active"
    }
    return d.activeIndex
  })

export const clearCooldowns = (exceptIndex = -1, exceptCooldownMs = 0) =>
  mutate((d) => {
    const now = Date.now()
    const holdMs = Math.max(0, exceptCooldownMs)
    for (let i = 0; i < d.accounts.length; i++) {
      const acc = d.accounts[i]
      if (i === exceptIndex) {
        acc.cooldownUntil = now + holdMs
        if (acc.status === "active") acc.status = "cooldown"
        continue
      }
      acc.cooldownUntil = 0
      if (acc.status === "quota-limited" || acc.status === "rate-limited" || acc.status === "dead") acc.status = "active"
    }
    const start = exceptIndex >= 0 ? exceptIndex : d.activeIndex
    for (let offset = 1; offset <= d.accounts.length; offset++) {
      const idx = (start + offset) % d.accounts.length
      if (idx === exceptIndex) continue
      const acc = d.accounts[idx]
      if (acc.enabled !== false && acc.apiKey) {
        d.activeIndex = idx
        return idx
      }
    }
    return d.activeIndex
  })
