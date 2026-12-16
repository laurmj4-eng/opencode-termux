import { build } from "esbuild"
import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { pathToFileURL } from "node:url"

const root = process.cwd()
const temp = mkdtempSync(join(tmpdir(), "opencode-store-test-"))
const outfile = join(temp, "store.mjs")

const fail = (message) => {
  console.log("FAIL " + message)
  process.exitCode = 1
}
const pass = (message) => console.log("PASS " + message)
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

function session(id, updated, extra = {}) {
  return {
    id,
    title: "Session " + id,
    agent: "build",
    model: { providerID: "opencode", modelID: "big-pickle" },
    time: { created: updated - 1000, updated },
    ...extra,
  }
}

const calls = []
const messages = [
  {
    info: { id: "msg_1", sessionID: "s1", role: "user", time: { created: 1 } },
    parts: [{ id: "p_1", sessionID: "s1", messageID: "msg_1", type: "text", text: "hello" }],
  },
  {
    info: { id: "msg_2", sessionID: "s1", role: "assistant", time: { created: 2, completed: 3 } },
    parts: [
      { id: "p_2", sessionID: "s1", messageID: "msg_2", type: "reasoning", text: "loaded thought", time: { start: 2, end: 3 } },
    ],
  },
]

const api = {
  async listSessions() {
    return [session("s1", 200), session("s2", 100)]
  },
  async getMessages(id) {
    return id === "s1" ? messages : []
  },
  async createSession(input) {
    calls.push(["createSession", input])
    return session("s3", 300)
  },
  async promptAsync(sessionID, input) {
    calls.push(["promptAsync", sessionID, input])
  },
  async runCommand(sessionID, input) {
    calls.push(["runCommand", sessionID, input])
  },
  async abort(sessionID) {
    calls.push(["abort", sessionID])
  },
  async listTodos() {
    return [{ content: "verify", status: "in_progress", priority: "high" }]
  },
  async listMcp() {
    return { websearch: { status: "connected" } }
  },
  async connectMcp(name) {
    calls.push(["connectMcp", name])
  },
  async disconnectMcp(name) {
    calls.push(["disconnectMcp", name])
  },
  async listAgents() {
    return [{ name: "build", mode: "primary" }]
  },
  async listCommands() {
    return [{ name: "init", description: "Init" }]
  },
  async setDirectory(_dir) {},
  async listProviders() {
    return [
      {
        id: "opencode",
        name: "opencode",
        models: {
          "big-pickle": { id: "big-pickle", name: "Big Pickle", providerID: "opencode" },
          "glm-5.3-flash-free": { id: "glm-5.3-flash-free", name: "GLM Flash", providerID: "opencode" },
        },
      },
    ]
  },
  async replyPermission(sessionID, permissionID, response) {
    calls.push(["replyPermission", sessionID, permissionID, response])
  },
}

let streamOptions = null
const stream = {
  start(options) {
    streamOptions = options
    options.onStatus?.("live")
  },
  stop() {
    streamOptions = null
  },
}

const storageData = new Map()
const storage = {
  getItem(key) {
    return storageData.has(key) ? storageData.get(key) : null
  },
  setItem(key, value) {
    storageData.set(key, value)
  },
}

try {
  await build({
    entryPoints: [join(root, "src/lib/store.ts")],
    bundle: true,
    format: "esm",
    platform: "node",
    target: "node20",
    outfile,
    logLevel: "silent",
  })

  const mod = await import(pathToFileURL(outfile).href + "?v=" + Date.now())
  if (typeof mod.createChatStore !== "function") {
    fail("createChatStore export missing")
    process.exit(1)
  }

  const store = mod.createChatStore({ api, stream, storage })
  await store.init()
  await sleep(40)
  let snap = store.getSnapshot()
  if (snap.ready) pass("init ready")
  else fail("init not ready")
  if (snap.sessions.length === 2 && snap.sessions[0].id === "s1") pass("sessions sorted and selected")
  else fail("sessions not sorted/selected")
  if (snap.sessionID === "s1") pass("session selected")
  else fail("session not selected")
  if (snap.models.length === 2 && snap.models.every((m) => m.providerID === "opencode")) pass("providers flattened")
  else fail("providers not flattened")
  if (snap.messages.length === 2 && snap.messages[1].parts[0].text === "loaded thought") pass("messages loaded")
  else fail("messages not loaded")
  if (snap.connection === "live") pass("stream status live")
  else fail("stream status not live")

  if (streamOptions) {
    streamOptions.onEvent({
      type: "message.part.delta",
      properties: { sessionID: "s1", messageID: "msg_3", partID: "p_3", field: "text", delta: "early " },
    })
    streamOptions.onEvent({
      type: "message.part.updated",
      properties: {
        part: { id: "p_3", sessionID: "s1", messageID: "msg_3", type: "reasoning", text: "", time: { start: 5 } },
      },
    })
    streamOptions.onEvent({
      type: "message.part.delta",
      properties: { sessionID: "s1", messageID: "msg_3", partID: "p_3", field: "text", delta: "delta" },
    })
    await sleep(40)
    snap = store.getSnapshot()
    const part = snap.messages.flatMap((m) => m.parts).find((p) => p.id === "p_3")
    if (part && part.text === "early delta") pass("delta buffer merged in order")
    else fail("delta buffer merge failed: " + JSON.stringify(part?.text))
    if (snap.streamingPartIDs.includes("p_3") && snap.streamingMessageID === "msg_3") pass("streaming ids tracked")
    else fail("streaming ids missing")

    streamOptions.onEvent({ type: "session.idle", properties: { sessionID: "s1" } })
    await sleep(40)
    snap = store.getSnapshot()
    if (snap.status === "idle" && snap.streamingPartIDs.length === 0) pass("idle clears streaming")
    else fail("idle did not clear streaming")
  } else {
    fail("stream never started")
  }

  await store.send("hello again", { modelKey: "opencode/big-pickle" })
  await sleep(40)
  const prompt = calls.find((c) => c[0] === "promptAsync")
  if (prompt && prompt[1] === "s1" && prompt[2]?.parts?.[0]?.text === "hello again") pass("promptAsync parts payload")
  else fail("promptAsync payload wrong: " + JSON.stringify(prompt))
  if (prompt && prompt[2]?.model?.providerID === "opencode" && prompt[2]?.model?.modelID === "big-pickle") pass("promptAsync model payload")
  else fail("promptAsync model wrong: " + JSON.stringify(prompt?.[2]?.model))

  await store.createSession({ modelKey: "opencode/glm-5.3-flash-free" })
  await sleep(40)
  const created = calls.find((c) => c[0] === "createSession")
  if (created && created[1]?.model?.providerID === "opencode" && created[1]?.model?.id === "glm-5.3-flash-free") pass("createSession model payload")
  else fail("createSession payload wrong: " + JSON.stringify(created))

  store.setUi({ theme: "light", density: "compact" })
  await sleep(40)
  snap = store.getSnapshot()
  if (snap.ui.theme === "light" && snap.ui.density === "compact") pass("ui updated")
  else fail("ui not updated")
  const saved = JSON.parse(storageData.get("opencode-web.ui.v1") || "{}")
  if (saved.theme === "light" && saved.density === "compact") pass("ui persisted")
  else fail("ui not persisted")

  await store.replyPermission("perm_1", "once")
  const permission = calls.find((c) => c[0] === "replyPermission")
  if (permission && permission[2] === "perm_1" && permission[3] === "once") pass("permission reply")
  else fail("permission reply wrong: " + JSON.stringify(permission))

  store.destroy()
  if (process.exitCode !== 1) console.log("STORE TEST OK")
} catch (error) {
  fail(error?.stack ?? String(error))
} finally {
  rmSync(temp, { recursive: true, force: true })
}
