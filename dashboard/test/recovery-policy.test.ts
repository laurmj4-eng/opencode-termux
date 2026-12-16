// Unit tests for the pure recovery role policy. No server, no network.
import { describe, expect, test } from "bun:test"
import {
  classifyRequest,
  failoverAllowed,
  normalizeModel,
  type RecoveryPolicyConfig,
} from "../src/recovery-policy"

const cfg: RecoveryPolicyConfig = {
  bossModels: ["opencode/deepseek-v4.1-flash-free"],
  auxModels: ["opencode/jev-1.13-free"],
}

function headers(values: Record<string, string> = {}): Headers {
  return new Headers(values)
}

function body(model: string): string {
  return JSON.stringify({ model, messages: [] })
}

describe("normalizeModel", () => {
  test("strips a provider prefix and lowercases", () => {
    expect(normalizeModel("OpenCode/DeepSeek-V4.1-Flash-Free")).toBe("deepseek-v4.1-flash-free")
  })
  test("leaves a bare model untouched", () => {
    expect(normalizeModel("jev-1.13-free")).toBe("jev-1.13-free")
  })
})

describe("classifyRequest", () => {
  test("aux endpoint wins over a session header", () => {
    const got = classifyRequest(
      headers({ "x-opencode-session-id": "ses_boss" }),
      "systemone",
      body("opencode/jev-1.13-free"),
      cfg,
    )
    expect(got.role).toBe("aux")
    expect(got.reason).toBe("aux-endpoint")
  })

  test("aux model is classified without a session header", () => {
    const got = classifyRequest(headers(), "chat/completions", body("opencode/jev-1.13-free"), cfg)
    expect(got.role).toBe("aux")
    expect(got.reason).toBe("aux-model")
  })

  test("parent header makes a boss-model request a worker", () => {
    const got = classifyRequest(
      headers({
        "x-opencode-session-id": "ses_child",
        "x-opencode-parent-session-id": "ses_parent",
      }),
      "chat/completions",
      body("opencode/deepseek-v4.1-flash-free"),
      cfg,
    )
    expect(got.role).toBe("worker")
    expect(got.reason).toBe("parent-header")
  })

  test("session header without a parent is boss", () => {
    const got = classifyRequest(
      headers({ "x-opencode-session-id": "ses_boss" }),
      "chat/completions",
      body("opencode/beam-free"),
      cfg,
    )
    expect(got.role).toBe("boss")
    expect(got.reason).toBe("session-header")
  })

  test("boss model allowlist classifies a headerless request", () => {
    const got = classifyRequest(headers(), "chat/completions", body("opencode/deepseek-v4.1-flash-free"), cfg)
    expect(got.role).toBe("boss")
    expect(got.reason).toBe("model-allowlist")
  })

  test("unknown stays unknown", () => {
    const got = classifyRequest(headers(), "chat/completions", body("vendor/mystery"), cfg)
    expect(got.role).toBe("unknown")
    expect(got.reason).toBe("unknown")
  })

  test("aux endpoint wins even over a boss role header", () => {
    const got = classifyRequest(
      headers({ "x-cyberstrike-role": "boss" }),
      "systemone",
      body("opencode/deepseek-v4.1-flash-free"),
      cfg,
    )
    expect(got.role).toBe("aux")
    expect(got.reason).toBe("aux-endpoint")
  })

  test("boss model overrides a stale worker header on the TUI path", () => {
    const got = classifyRequest(
      headers({
        "x-cyberstrike-role": "worker",
        "x-cyberstrike-persona": "default",
      }),
      "chat/completions",
      body("opencode/deepseek-v4.1-flash-free"),
      cfg,
    )
    expect(got.role).toBe("boss")
    expect(got.reason).toBe("boss-model-override")
    expect(got.persona).toBe("default")
  })

  test("parent session still forces a worker even on the boss model", () => {
    const got = classifyRequest(
      headers({
        "x-cyberstrike-role": "worker",
        "x-opencode-session-id": "ses_child",
        "x-opencode-parent-session-id": "ses_parent",
      }),
      "chat/completions",
      body("opencode/deepseek-v4.1-flash-free"),
      cfg,
    )
    expect(got.role).toBe("worker")
    expect(got.reason).toBe("role-header")
  })

  test("worker header on a non-boss model stays a worker", () => {
    const got = classifyRequest(
      headers({ "x-cyberstrike-role": "worker" }),
      "chat/completions",
      body("opencode/beam-free"),
      cfg,
    )
    expect(got.role).toBe("worker")
    expect(got.reason).toBe("role-header")
  })

  test("invalid role header is ignored", () => {
    const got = classifyRequest(
      headers({ "x-cyberstrike-role": "root" }),
      "chat/completions",
      body("opencode/jev-1.13-free"),
      cfg,
    )
    expect(got.role).toBe("aux")
  })

  test("malformed JSON does not throw", () => {
    const got = classifyRequest(headers(), "chat/completions", "{not json", cfg)
    expect(got.role).toBe("unknown")
  })
})

describe("failoverAllowed", () => {
  test("aux never fails over", () => {
    expect(failoverAllowed("aux", "all")).toBe(false)
    expect(failoverAllowed("aux", "boss")).toBe(false)
    expect(failoverAllowed("aux", "off")).toBe(false)
  })

  test("off disables every role", () => {
    for (const role of ["boss", "worker", "unknown"] as const) {
      expect(failoverAllowed(role, "off")).toBe(false)
    }
  })

  test("boss mode allows only boss", () => {
    expect(failoverAllowed("boss", "boss")).toBe(true)
    expect(failoverAllowed("worker", "boss")).toBe(false)
    expect(failoverAllowed("unknown", "boss")).toBe(false)
  })

  test("all mode allows boss, worker, and unknown", () => {
    expect(failoverAllowed("boss", "all")).toBe(true)
    expect(failoverAllowed("worker", "all")).toBe(true)
    expect(failoverAllowed("unknown", "all")).toBe(true)
  })
})
