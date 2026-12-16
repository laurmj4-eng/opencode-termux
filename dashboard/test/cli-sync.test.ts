import { describe, expect, test } from "bun:test"
import { applyCliSync, buildCliAuthEntry, findCliKeyIndex, poolKey } from "../src/cli-sync"

const acc = (over: Record<string, unknown> = {}) => ({
  id: "opencode-1",
  email: "a@gmail.com",
  apiKey: "sk-aaaaaaaaaaaaaaaaaaaa",
  enabled: true,
  ...over,
})

describe("poolKey", () => {
  test("reads apiKey then key", () => {
    expect(poolKey(acc())).toBe("sk-aaaaaaaaaaaaaaaaaaaa")
    expect(poolKey({ key: "sk-bbbbbbbbbbbbbbbbbbbb" })).toBe("sk-bbbbbbbbbbbbbbbbbbbb")
    expect(poolKey({})).toBe("")
  })
})

describe("findCliKeyIndex", () => {
  test("finds exact key matches only", () => {
    const accounts = [acc(), acc({ email: "b@gmail.com", apiKey: "sk-bbbbbbbbbbbbbbbbbbbb" })]
    expect(findCliKeyIndex(accounts, "sk-bbbbbbbbbbbbbbbbbbbb")).toBe(1)
    expect(findCliKeyIndex(accounts, "sk-zzzzzzzzzzzzzzzzzzzz")).toBe(-1)
    expect(findCliKeyIndex(accounts, "")).toBe(-1)
  })
})

describe("buildCliAuthEntry", () => {
  test("builds the CLI shape", () => {
    expect(buildCliAuthEntry("sk-aaaaaaaaaaaaaaaaaaaa")).toEqual({ type: "api", key: "sk-aaaaaaaaaaaaaaaaaaaa" })
  })
})

describe("applyCliSync", () => {
  test("sets the pool key and preserves other auth entries", () => {
    const accounts = [acc(), acc({ email: "b@gmail.com", apiKey: "sk-bbbbbbbbbbbbbbbbbbbb" })]
    const auth = { opencode: { type: "api", key: "sk-aaaaaaaaaaaaaaaaaaaa" }, google: { type: "oauth" } }
    const r = applyCliSync(accounts, 1, auth)
    expect(r.authData.opencode).toEqual({ type: "api", key: "sk-bbbbbbbbbbbbbbbbbbbb" })
    expect(r.authData.google).toEqual({ type: "oauth" })
    expect(r.imported).toBe(false)
    expect(r.email).toBe("b@gmail.com")
  })

  test("imports an unknown previous CLI key into the pool", () => {
    const accounts = [acc()]
    const auth = { opencode: { type: "api", key: "sk-unknownnnnnnnnnnnnn" } }
    const r = applyCliSync(accounts, 0, auth)
    expect(r.imported).toBe(true)
    expect(r.accounts).toHaveLength(2)
    expect(r.accounts[1].apiKey).toBe("sk-unknownnnnnnnnnnnnn")
    expect(r.authData.opencode.key).toBe("sk-aaaaaaaaaaaaaaaaaaaa")
  })

  test("skips import when the previous key is already pooled", () => {
    const accounts = [acc(), acc({ email: "b@gmail.com", apiKey: "sk-bbbbbbbbbbbbbbbbbbbb" })]
    const r = applyCliSync(accounts, 1, { opencode: { type: "api", key: "sk-aaaaaaaaaaaaaaaaaaaa" } })
    expect(r.imported).toBe(false)
    expect(r.accounts).toHaveLength(2)
  })

  test("rejects invalid and disabled indices", () => {
    const accounts = [acc(), acc({ email: "b@gmail.com", apiKey: "", enabled: false })]
    expect(() => applyCliSync(accounts, 5, {})).toThrow("Invalid index")
    expect(() => applyCliSync(accounts, 1, {})).toThrow()
  })
})
