/**
 * Unit test for plugin/v2/vpn-orchestrator/index.ts.
 *
 * Stages the adapter next to a copy of the V1 core, shims `@opencode/plugin`
 * with a minimal `Plugin.define`, and drives the V2 hooks with a mock context.
 * Does not touch a live OpenCode server.
 *
 * Run: node tools/test-vpn-orchestrator-v2.mjs
 */

import assert from "node:assert/strict"
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"

const ROOT = fileURLToPath(new URL("..", import.meta.url))
const stage = mkdtempSync(join(tmpdir(), "vpn-orch-v2-"))
const testLogDir = mkdtempSync(join(tmpdir(), "vpn-orch-v2-log-"))
const testStateDir = mkdtempSync(join(tmpdir(), "vpn-orch-v2-state-"))

function stageFiles() {
  mkdirSync(join(stage, "plugin"), { recursive: true })
  copyFileSync(
    join(ROOT, "plugin", "v2", "vpn-orchestrator", "index.ts"),
    join(stage, "plugin", "index.ts"),
  )
  copyFileSync(
    join(ROOT, "plugin", "vpn-orchestrator.js"),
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
  const state = { closed: false }
  // OpenCode 2.3.2 forwards only {types} to the host event stream and drops
  // the `signal` option. The mock reproduces that: the generator ignores
  // options.signal so only the adapter's own cleanup can stop consumption.
  const stream = async function* () {
    try {
      while (true) {
        if (queue.length === 0) {
          await new Promise((resolve) => { wake = resolve })
          wake = null
        }
        while (queue.length > 0) yield queue.shift()
      }
    } finally {
      state.closed = true
    }
  }
  return {
    stream,
    state,
    emit(event) {
      queue.push(event)
      if (wake) wake()
    },
  }
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

function makeContext(events) {
  const sessionHooks = { prompt: [], context: [] }
  const toolHooks = { "execute.before": [] }
  const sent = { synthetic: [], prompt: [] }
  const state = {
    agent: "vpn-lead",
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
    event: { subscribe: () => events.stream() },
  }

  return { ctx, sessionHooks, toolHooks, sent, state }
}

function contextEvent(sessionID, systemText = "base instructions") {
  return {
    sessionID,
    agent: "vpn-lead",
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
  process.env.CYBERSTRIKE_PERSONA = "vpn"
  delete process.env.CYBERSTRIKE_DISPATCH_GATE
  process.env.CYBERSTRIKE_GATE_LOG_DIR = testLogDir
  process.env.CYBERSTRIKE_GATE_STATE_DIR = testStateDir

  stageFiles()
  const definition = (await import(pathToFileURL(join(stage, "plugin", "index.ts")).href)).default
  check("exports a V2 definition with id", definition?.id === "cyberstrike.vpn-orchestrator")
  check("exports setup()", typeof definition?.setup === "function")

  const events = makeEventStream()
  const { ctx, sessionHooks, toolHooks, sent, state } = makeContext(events)
  const cleanup = await definition.setup(ctx)
  check("setup returns cleanup()", typeof cleanup === "function")
  check("registers prompt and context hooks", sessionHooks.prompt.length === 1 && sessionHooks.context.length === 1)
  check("registers tool execute.before", toolHooks["execute.before"].length === 1)

  // Genuine user prompt is classified (engagement) by the V1 core.
  await sessionHooks.prompt[0]({
    sessionID: "s1",
    agent: "vpn-lead",
    prompt: { text: "build a wireguard vpn for the TNT no-load pack" },
  })

  // Context hook injects the VPN gate status for vpn-lead.
  const first = contextEvent("s1")
  await sessionHooks.context[0](first)
  const firstText = first.system.map((part) => part.text).join("\n")
  check("injects the vpn dispatch gate", firstText.includes("[VPN-DISPATCH-GATE]"))
  check("reports the unmet quorum", firstText.includes("distinct=0/4"))

  // Gate blocks target tooling before the 4-model quorum.
  let gateError = null
  try {
    await toolHooks["execute.before"][0]({
      tool: "bash",
      sessionID: "s1",
      agent: "vpn-lead",
      input: { command: "wg genkey" },
    })
  } catch (err) {
    gateError = err
  }
  check("blocks target tooling before the quorum", gateError?.__vpnGate === true)

  // task() dispatch gets forced background + JOB/heartbeat/[REPORT] preamble.
  const taskInput = { agent: "big-pickle-ops", prompt: "probe the endpoint" }
  await toolHooks["execute.before"][0]({
    tool: "task",
    sessionID: "s1",
    agent: "vpn-lead",
    input: taskInput,
  })
  check("forces task background=true", taskInput.background === true)
  check("injects JOB into the task prompt", String(taskInput.prompt).includes("JOB:"))
  check("injects the [REPORT] contract", String(taskInput.prompt).includes("[REPORT]"))

  // Event stream + cleanup: the host ignores subscribe's signal option
  // (OpenCode 2.3.2), so cleanup() must stop consumption locally.
  const capText = "CRITICAL - MAXIMUM STEPS REACHED: tools are disabled until next user input"
  state.messages = [
    { id: "msg_user2", role: "user", content: [{ type: "text", text: "work" }] },
    { id: "msg_assistant_cap", role: "assistant", content: [{ type: "text", text: capText }] },
  ]
  events.emit({ id: "evt_cap_1", data: { sessionID: "s2" } })
  await sleep(50)
  const beforeCleanup = sent.synthetic.length
  check("idle event runs native-step continuation", beforeCleanup === 1)

  cleanup()
  state.messages = [
    { id: "msg_user2", role: "user", content: [{ type: "text", text: "work" }] },
    { id: "msg_assistant_cap2", role: "assistant", content: [{ type: "text", text: capText }] },
  ]
  events.emit({ id: "evt_cap_2", data: { sessionID: "s2" } })
  await sleep(50)
  check("cleanup stops idle handling with a signal-ignoring host", sent.synthetic.length === beforeCleanup)
  check("cleanup closes the event iterator", events.state.closed === true)

  console.log(`RESULT ${result.fail === 0 ? "PASS" : "FAIL"} pass=${result.pass} fail=${result.fail}`)
}

try {
  await main()
} finally {
  rmSync(stage, { recursive: true, force: true })
  rmSync(testLogDir, { recursive: true, force: true })
  rmSync(testStateDir, { recursive: true, force: true })
}

process.exit(result.fail === 0 ? 0 : 1)
