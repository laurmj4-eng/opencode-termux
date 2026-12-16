/**
 * Unit test for plugin/v2/default-orchestrator/index.ts.
 *
 * Stages the adapter next to a copy of the V1 core, shims `@opencode/plugin`
 * with a minimal `Plugin.define`, and drives the V2 hooks with a mock context.
 * Does not touch a live OpenCode server.
 *
 * Run: node tools/test-default-orchestrator-v2.mjs
 */

import assert from "node:assert/strict"
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"

const ROOT = fileURLToPath(new URL("..", import.meta.url))
const stage = mkdtempSync(join(tmpdir(), "default-orch-v2-"))

function stageFiles() {
  mkdirSync(join(stage, "plugin"), { recursive: true })
  copyFileSync(
    join(ROOT, "plugin", "v2", "default-orchestrator", "index.ts"),
    join(stage, "plugin", "index.ts"),
  )
  copyFileSync(
    join(ROOT, "plugin", "default-orchestrator.js"),
    join(stage, "plugin", "core.js"),
  )
  const pkg = join(stage, "node_modules", "@opencode", "plugin")
  mkdirSync(pkg, { recursive: true })
  writeFileSync(
    join(pkg, "package.json"),
    JSON.stringify({ name: "@opencode/plugin", version: "0.0.0", type: "module", exports: "./index.mjs" }),
  )
  writeFileSync(join(pkg, "index.mjs"), "export const Plugin = { define: (definition) => definition }\n")
}

function makeEventStream() {
  const queue = []
  let wake = null
  const stream = async function* (signal) {
    while (!signal.aborted) {
      if (queue.length === 0) {
        await new Promise((resolve) => { wake = resolve })
        wake = null
      }
      while (queue.length > 0) yield queue.shift()
    }
  }
  return {
    stream,
    emit(event) {
      queue.push(event)
      if (wake) wake()
    },
  }
}

function makeContext(events) {
  const sessionHooks = { prompt: [], context: [] }
  const toolHooks = { "execute.before": [] }
  const sent = { synthetic: [], prompt: [] }
  const state = {
    agent: "web-lead",
    messages: [
      { id: "msg_user", role: "user", content: [{ type: "text", text: "start the task" }] },
      { id: "msg_assistant", role: "assistant", content: [{ type: "text", text: "working" }] },
    ],
  }

  const ctx = {
    app: { version: "2.3.2" },
    location: { directory: stage, project: { id: "test", directory: stage, canonical: stage } },
    session: {
      hook: async (name, callback) => {
        sessionHooks[name].push(callback)
        return { dispose: async () => {} }
      },
      get: async () => ({ agent: state.agent }),
      context: async () => state.messages,
      prompt: async (input) => { sent.prompt.push(input) },
      synthetic: async (input) => { sent.synthetic.push(input) },
    },
    tool: {
      hook: async (name, callback) => {
        toolHooks[name].push(callback)
        return { dispose: async () => {} }
      },
    },
    event: { subscribe: (options) => events.stream(options.signal) },
  }

  return { ctx, sessionHooks, toolHooks, sent, state }
}

function contextEvent(sessionID, systemText = "base instructions") {
  return {
    sessionID,
    agent: "web-lead",
    model: { providerID: "opencode", id: "deepseek-v4.1-flash-free" },
    system: [{ type: "text", text: systemText }],
    messages: [],
    tools: {},
    options: {},
  }
}

const result = { pass: 0, fail: 0 }
function check(name, condition) {
  if (condition) {
    result.pass += 1
    console.log(`PASS ${name}`)
  } else {
    result.fail += 1
    console.log(`FAIL ${name}`)
  }
}

async function main() {
  process.env.CYBERSTRIKE_PERSONA = "default"
  delete process.env.CYBERSTRIKE_CONTINUE

  stageFiles()
  const definition = (await import(pathToFileURL(join(stage, "plugin", "index.ts")).href)).default
  check("exports a V2 definition with id", definition?.id === "cyberstrike.default-orchestrator")
  check("exports setup()", typeof definition?.setup === "function")

  const events = makeEventStream()
  const { ctx, sessionHooks, toolHooks, sent } = makeContext(events)
  const cleanup = await definition.setup(ctx)
  check("setup returns cleanup()", typeof cleanup === "function")
  check("registers prompt and context hooks", sessionHooks.prompt.length === 1 && sessionHooks.context.length === 1)
  check("registers tool execute.before", toolHooks["execute.before"].length === 1)

  // Genuine user prompt: resets the per-turn counter.
  await sessionHooks.prompt[0]({
    sessionID: "s1",
    agent: "web-lead",
    prompt: { text: "start the task" },
  })

  // First model request: gate + boss reminder are injected once.
  const first = contextEvent("s1")
  await sessionHooks.context[0](first)
  const firstText = first.system.map((part) => part.text).join("\n")
  check("injects the skill+jev gate", firstText.includes("[SKILL+JEV-GATE]"))
  check("injects the web-lead reminder", firstText.includes("[WEB-LEAD-ORCHESTRATION]"))

  // Second model request: no duplicate gate/reminder parts.
  const second = contextEvent("s1")
  await sessionHooks.context[0](second)
  const gateCount = second.system.filter((part) => String(part.text).includes("[SKILL+JEV-GATE]")).length
  const bossCount = second.system.filter((part) => String(part.text).includes("[WEB-LEAD-ORCHESTRATION]")).length
  check("dedupes gate injection", gateCount === 1)
  check("dedupes boss reminder", bossCount === 1)

  // task() dispatch gets the gate prefix injected into its prompt.
  const taskInput = { prompt: "probe the target" }
  await toolHooks["execute.before"][0]({
    tool: "task",
    sessionID: "s1",
    agent: "web-lead",
    input: taskInput,
  })
  check("prefixes task prompt with SKILL-GATE", taskInput.prompt.includes("SKILL-GATE:"))
  check("prefixes task prompt with JEV-GATE", taskInput.prompt.includes("JEV-GATE:"))
  check("prefixes task prompt with REPORT-GATE", taskInput.prompt.includes("REPORT-GATE:"))

  // deepseek tier is 15 model requests per turn; drive past the cap and
  // confirm the step-cap nudge is attached to the context request.
  let sawStepCap = false
  for (let i = 0; i < 16; i += 1) {
    const event = contextEvent("s1")
    await sessionHooks.context[0](event)
    if (event.system.some((part) => String(part.text).includes("[STEP-CAP]"))) sawStepCap = true
  }
  check("emits step-cap nudge at the tier limit", sawStepCap)

  // The pending continuation must go out as a synthetic message.
  events.emit({ id: "evt_1", type: "session.execution.succeeded", data: { sessionID: "s1" } })
  await new Promise((resolve) => setTimeout(resolve, 100))
  check("sends one synthetic continuation", sent.synthetic.length === 1)
  check("continuation carries the auto-continue marker", String(sent.synthetic[0]?.text ?? "").includes("[AUTO-CONTINUE]"))
  check("does not use the user prompt path for continuations", sent.prompt.length === 0)

  cleanup()
  console.log(`RESULT ${result.fail === 0 ? "PASS" : "FAIL"} pass=${result.pass} fail=${result.fail}`)
}

try {
  await main()
} finally {
  rmSync(stage, { recursive: true, force: true })
}

process.exit(result.fail === 0 ? 0 : 1)
