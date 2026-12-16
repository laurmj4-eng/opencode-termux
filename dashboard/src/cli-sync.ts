// Sync a pool key into the opencode CLI's own credential file.
// The CLI reads ~/.local/share/opencode/auth.json (`opencode` entry) at
// startup — the dashboard pool (opencode-accounts.json) is a separate store,
// so selecting a pool key never reached the CLI until this sync writes it
// over. Pure functions below (testable); file IO stays in server.ts.

export type PoolAccount = {
  id?: string
  email?: string
  label?: string
  apiKey?: string
  key?: string
  enabled?: boolean
  [k: string]: unknown
}

export function poolKey(acc: PoolAccount): string {
  return String(acc.apiKey || acc.key || "")
}

// The dashboard serves masked keys to the UI (e.g. "oc_sk_ab...cd12"). If one
// of those is ever echoed back, writing it to auth.json makes every request
// fail as "Invalid credential". Only a full-length, unmasked key is usable.
export function isUsableKey(key: string): boolean {
  return key.length >= 20 && !key.includes("...") && !key.includes("*")
}

// Index of the pool account holding this exact key, or -1.
export function findCliKeyIndex(accounts: PoolAccount[], cliKey: string): number {
  if (!cliKey) return -1
  return accounts.findIndex((a) => poolKey(a) !== "" && poolKey(a) === cliKey)
}

export function buildCliAuthEntry(apiKey: string): { type: string; key: string } {
  return { type: "api", key: apiKey }
}

// Returns the next auth.json object plus whether the previous CLI key was
// preserved as a new pool account. Throws on invalid/disabled index.
// Never drops other auth entries (google, etc.) — only `opencode` is set.
export function applyCliSync(
  accounts: PoolAccount[],
  index: number,
  authData: Record<string, any>,
): { authData: Record<string, any>; accounts: PoolAccount[]; imported: boolean; email: string } {
  if (!Number.isInteger(index) || index < 0 || index >= accounts.length) {
    throw new Error("Invalid index")
  }
  const acc = accounts[index]
  const key = poolKey(acc)
  if (!key) throw new Error("No API key stored on that account")
  if (!isUsableKey(key)) {
    throw new Error("That account holds a masked or truncated key — paste the full key first")
  }
  if (acc.enabled === false) throw new Error("That key is disabled in the pool — enable it first")

  const prev = typeof authData?.opencode?.key === "string" ? authData.opencode.key : ""
  let imported = false
  if (prev !== "" && prev !== key && findCliKeyIndex(accounts, prev) < 0) {
    accounts.push({
      id: `opencode-cli-${Date.now()}`,
      email: `cli-key-${prev.slice(0, 6)} (imported)`,
      apiKey: prev,
      enabled: true,
      addedAt: Date.now(),
      lastUsed: 0,
      status: "unknown",
      cooldownUntil: 0,
    })
    imported = true
  }
  return {
    authData: { ...authData, opencode: buildCliAuthEntry(key) },
    accounts,
    imported,
    email: acc.email || acc.label || `key ${index + 1}`,
  }
}
