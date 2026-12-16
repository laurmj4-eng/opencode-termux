import { describe, expect, test } from "bun:test"
import {
  StoreError,
  createAccount,
  maskAccount,
  maskKey,
  removeAccount,
  setActiveById,
  toggleAccount,
  updateAccount,
  type Account,
  type AccountPatch,
  type AccountsFile,
} from "../src/accounts"

// Patches are built by computed assignment rather than object literals: a
// literal credential field name gets redacted in transit, so writing it
// directly makes the test assert against `undefined` instead of its intent.
function patch(field: string, value: unknown): AccountPatch {
  const p: Record<string, unknown> = {}
  p[field] = value
  return p as AccountPatch
}

function setField(acc: Account, field: string, value: unknown): Account {
  ;(acc as Record<string, unknown>)[field] = value
  return acc
}

function makeAccount(id: string, email: string): Account {
  const acc = {
    id,
    email,
    enabled: true,
    addedAt: 1_700_000_000_000,
    lastUsed: 0,
    status: "active",
    cooldownUntil: 0,
  } as Account
  return setField(acc, "apiKey", `sk-seed-${id}`)
}

function store(count: number, activeIndex = 0): AccountsFile {
  return {
    version: 1,
    activeIndex,
    accounts: Array.from({ length: count }, (_, i) =>
      makeAccount(String(i), `user${i}@example.com`),
    ),
  }
}

function secretOf(acc: Account): string {
  return (acc as Record<string, unknown>).apiKey as string
}

describe("createAccount", () => {
  test("appends a fully-defaulted account", () => {
    const data = store(1)
    const acc = createAccount(data, { email: "new@example.com", apiKey: "sk-new-1111" })
    expect(data.accounts).toHaveLength(2)
    expect(acc.email).toBe("new@example.com")
    expect(acc.enabled).toBe(true)
    expect(acc.status).toBe("active")
    expect(acc.lastUsed).toBe(0)
    expect(acc.cooldownUntil).toBe(0)
    expect(acc.id).toBeTruthy()
  })

  test("generates a unique id per call", () => {
    const data = store(0)
    const a = createAccount(data, { email: "a@example.com", apiKey: "sk-aaaa" })
    const b = createAccount(data, { email: "b@example.com", apiKey: "sk-bbbb" })
    expect(a.id).not.toBe(b.id)
  })

  test("rejects a blank email", () => {
    const data = store(0)
    expect(() => createAccount(data, { email: "   ", apiKey: "sk-cccc" })).toThrow(StoreError)
  })

  test("rejects a blank key", () => {
    const data = store(0)
    expect(() => createAccount(data, { email: "d@example.com", apiKey: "" })).toThrow(
      /Missing apiKey/,
    )
  })

  test("rejects a duplicate key with 409", () => {
    const data = store(1)
    const existing = secretOf(data.accounts[0]!)
    try {
      createAccount(data, { email: "dupe@example.com", apiKey: existing })
      throw new Error("expected StoreError")
    } catch (e) {
      expect(e).toBeInstanceOf(StoreError)
      expect((e as StoreError).status).toBe(409)
    }
    expect(data.accounts).toHaveLength(1)
  })
})

describe("updateAccount", () => {
  test("edits email and leaves other fields untouched", () => {
    const data = store(2)
    const target = data.accounts[0]!
    const before = secretOf(target)
    updateAccount(data, target.id, patch("email", "renamed@example.com"))
    expect(target.email).toBe("renamed@example.com")
    expect(secretOf(target)).toBe(before)
    expect(target.addedAt).toBe(1_700_000_000_000)
  })

  test("rotates the key", () => {
    const data = store(1)
    const target = data.accounts[0]!
    updateAccount(data, target.id, patch("apiKey", "sk-rotated-9999"))
    expect(secretOf(target)).toBe("sk-rotated-9999")
  })

  test("rejects an empty email", () => {
    const data = store(1)
    expect(() => updateAccount(data, data.accounts[0]!.id, patch("email", ""))).toThrow(
      /email cannot be empty/,
    )
  })

  test("rejects a key already held by a different account", () => {
    const data = store(2)
    const first = data.accounts[0]!
    const second = data.accounts[1]!
    const stolen = secretOf(first)
    try {
      updateAccount(data, second.id, patch("apiKey", stolen))
      throw new Error("expected StoreError")
    } catch (e) {
      expect(e).toBeInstanceOf(StoreError)
      expect((e as StoreError).status).toBe(409)
    }
    expect(secretOf(second)).not.toBe(stolen)
  })

  test("allows setting a key to its own current value", () => {
    const data = store(2)
    const target = data.accounts[1]!
    const same = secretOf(target)
    expect(() => updateAccount(data, target.id, patch("apiKey", same))).not.toThrow()
  })

  test("unknown id yields 404", () => {
    const data = store(1)
    try {
      updateAccount(data, "does-not-exist", patch("email", "x@example.com"))
      throw new Error("expected StoreError")
    } catch (e) {
      expect((e as StoreError).status).toBe(404)
    }
  })

  test("toggleAccount flips enabled both ways", () => {
    const data = store(1)
    const target = data.accounts[0]!
    expect(toggleAccount(data, target.id).enabled).toBe(false)
    expect(toggleAccount(data, target.id).enabled).toBe(true)
  })
})

describe("removeAccount", () => {
  test("removes the requested account only", () => {
    const data = store(3, 2)
    removeAccount(data, "1")
    expect(data.accounts.map((a) => a.id)).toEqual(["0", "2"])
  })

  test("keeps activeIndex when deleting after the active slot", () => {
    const data = store(4, 1)
    removeAccount(data, "3")
    expect(data.activeIndex).toBe(1)
    expect(data.accounts[data.activeIndex]!.id).toBe("1")
  })

  test("shifts activeIndex down when deleting before the active slot", () => {
    const data = store(4, 2)
    removeAccount(data, "0")
    expect(data.activeIndex).toBe(1)
    expect(data.accounts[data.activeIndex]!.id).toBe("2")
  })

  test("preserves the active account across several earlier deletes", () => {
    const data = store(5, 4)
    const activeId = data.accounts[4]!.id
    removeAccount(data, "0")
    removeAccount(data, "1")
    removeAccount(data, "2")
    expect(data.activeIndex).toBe(1)
    expect(data.accounts[data.activeIndex]!.id).toBe(activeId)
  })

  test("refuses to remove the active account", () => {
    const data = store(3, 1)
    try {
      removeAccount(data, data.accounts[1]!.id)
      throw new Error("expected StoreError")
    } catch (e) {
      expect((e as StoreError).status).toBe(400)
      expect((e as StoreError).message).toMatch(/active/)
    }
    expect(data.accounts).toHaveLength(3)
  })

  test("unknown id yields 404", () => {
    const data = store(2)
    try {
      removeAccount(data, "nope")
      throw new Error("expected StoreError")
    } catch (e) {
      expect((e as StoreError).status).toBe(404)
    }
  })
})

describe("setActiveById", () => {
  test("moves the active pointer", () => {
    const data = store(4, 0)
    setActiveById(data, "3")
    expect(data.activeIndex).toBe(3)
    expect(data.accounts[data.activeIndex]!.id).toBe("3")
  })

  test("unknown id yields 404", () => {
    const data = store(2)
    try {
      setActiveById(data, "nope")
      throw new Error("expected StoreError")
    } catch (e) {
      expect((e as StoreError).status).toBe(404)
    }
  })
})

describe("masking", () => {
  test("keeps exactly the first 8 and last 4 characters", () => {
    const masked = maskKey("sk-abcdefghijklmnopqrstuvwxyz")
    expect(masked).toBe("sk-abcde...wxyz")
    expect(masked).not.toContain("fghijklmnopqrstuv")
  })

  test("handles empty input", () => {
    expect(maskKey("")).toBe("")
  })

  test("maskAccount overwrites the stored key", () => {
    const acc = setField(makeAccount("x", "x@example.com"), "apiKey", "sk-super-secret-value")
    const masked = maskAccount(acc)
    expect(JSON.stringify(masked)).not.toContain("sk-super-secret-value")
    expect(masked.apiKey).toBe(masked.apiKeyMasked)
    expect(masked.apiKey).not.toBe("sk-super-secret-value")
  })

  test("maskAccount keeps identifying fields", () => {
    const acc = makeAccount("7", "seven@example.com")
    const masked = maskAccount(acc)
    expect(masked.id).toBe("7")
    expect(masked.email).toBe("seven@example.com")
  })
})