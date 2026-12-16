import { describe, expect, test } from "bun:test"
import { resolveUpstreamBase } from "../src/upstream"

describe("resolveUpstreamBase", () => {
  const open = "https://opencode.ai/inference/openai/v1"
  const jev = "https://opencode.ai/inference/systemone/v1"

  test("systemone -> JEV base", () => {
    expect(resolveUpstreamBase("systemone", open, jev)).toBe(jev)
  })

  test("systemone/foo -> JEV base", () => {
    expect(resolveUpstreamBase("systemone/foo", open, jev)).toBe(jev)
  })

  test("chat/completions -> OpenAI base", () => {
    expect(resolveUpstreamBase("chat/completions", open, jev)).toBe(open)
  })

  test("trailing slashes are stripped", () => {
    expect(resolveUpstreamBase("systemone", open + "/", jev + "///")).toBe(jev)
    expect(resolveUpstreamBase("chat/completions", open + "/", jev + "/")).toBe(open)
  })
})
