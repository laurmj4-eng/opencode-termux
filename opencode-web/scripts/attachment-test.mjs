import { build } from "esbuild"
import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { pathToFileURL } from "node:url"

const root = process.cwd()
const temp = mkdtempSync(join(tmpdir(), "opencode-attachment-test-"))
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
let promptShouldReject = false
const messages = [
  {
    info: { id: "msg_1", sessionID: "s1", role: "user", time: { created: 1 } },
    parts: [{ id: "p_1", sessionID: "s1", messageID: "msg_1", type: "text", text: "hello" }],
  },
]

const api = {
  async listSessions() {
    return [session("s1", 200)]
  },
  async getMessages(id) {
    return id === "s1" ? messages : []
  },
  async listProjects() {
    return []
  },
  async listStatuses() {
    return []
  },
  setDirectory() {},
  async createSession(input) {
    calls.push(["createSession", input])
    return session("s3", 300)
  },
  async promptAsync(sessionID, input) {
    calls.push(["promptAsync", sessionID, input])
    if (promptShouldReject) throw new Error("prompt rejected")
  },
  async runCommand(sessionID, input) {
    calls.push(["runCommand", sessionID, input])
  },
  async abort(sessionID) {
    calls.push(["abort", sessionID])
  },
  async listTodos() {
    return []
  },
  async listMcp() {
    return {}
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
  async listProviders() {
    return [
      {
        id: "opencode",
        name: "opencode",
        models: {
          "big-pickle": { id: "big-pickle", name: "Big Pickle", providerID: "opencode" },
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

const png = {
  id: "att_1",
  filename: "shot.png",
  mime: "image/png",
  dataUrl: "data:image/png;base64,AAAA",
  size: 4,
}
const filePart = { type: "file", mime: "image/png", filename: "shot.png", url: "data:image/png;base64,AAAA" }

const promptCallsSince = (marker) =>
  calls.slice(marker).filter((c) => c[0] === "promptAsync")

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
  if (snap.ready && snap.sessionID === "s1") pass("init ready, session selected")
  else fail("init not ready / session not selected")

  // Case 1: image-only send (empty text)
  let marker = calls.length
  await store.send("", { attachments: [png] })
  await sleep(40)
  let prompts = promptCallsSince(marker)
  if (prompts.length === 1) pass("image-only send: exactly one promptAsync call")
  else fail("image-only send: expected 1 promptAsync call, got " + prompts.length + " (" + JSON.stringify(calls.slice(marker).map((c) => c[0])) + ")")
  const p1 = prompts[0]?.[2]
  if (p1 && Array.isArray(p1.parts) && p1.parts.length === 1) pass("image-only send: parts length 1")
  else fail("image-only send: parts length wrong: " + JSON.stringify(p1?.parts))
  const got = p1?.parts?.[0]
  if (
    got &&
    got.type === "file" &&
    got.mime === "image/png" &&
    got.filename === "shot.png" &&
    got.url === "data:image/png;base64,AAAA"
  ) pass("image-only send: parts[0] file part exact")
  else fail("image-only send: parts[0] wrong: " + JSON.stringify(got))

  // Case 2: text + image send, text part first
  marker = calls.length
  await store.send("  describe this  ", { attachments: [png] })
  await sleep(40)
  prompts = promptCallsSince(marker)
  const p2 = prompts[0]?.[2]
  if (p2?.parts?.[0]?.type === "text" && p2.parts[0].text === "describe this") pass("text+image: parts[0] trimmed text")
  else fail("text+image: parts[0] wrong: " + JSON.stringify(p2?.parts?.[0]))
  if (
    p2?.parts?.[1] &&
    p2.parts[1].type === "file" &&
    p2.parts[1].mime === "image/png" &&
    p2.parts[1].filename === "shot.png" &&
    p2.parts[1].url === "data:image/png;base64,AAAA"
  ) pass("text+image: parts[1] file part in order")
  else fail("text+image: parts[1] wrong: " + JSON.stringify(p2?.parts?.[1]))

  // Case 3: optimistic local_ message contains file part with data URL
  marker = calls.length
  const pending = store.send("with image", { attachments: [png] })
  snap = store.getSnapshot()
  const local = snap.messages.find((m) => m.info.id.startsWith("local_") && m.info.role === "user")
  const localFilePart = local?.parts?.find((part) => part.type === "file")
  if (
    local &&
    localFilePart &&
    localFilePart.url === "data:image/png;base64,AAAA" &&
    localFilePart.mime === "image/png" &&
    localFilePart.filename === "shot.png"
  ) pass("optimistic local_ message carries file part with data URL")
  else fail("optimistic local_ file part missing: " + JSON.stringify(local?.parts))
  await pending
  await sleep(40)

  // Case 4: model/agent forwarding
  marker = calls.length
  await store.send("forward check", { modelKey: "opencode/big-pickle", agent: "build", attachments: [png] })
  await sleep(40)
  prompts = promptCallsSince(marker)
  const p4 = prompts[0]?.[2]
  if (p4?.model?.providerID === "opencode" && p4?.model?.modelID === "big-pickle") pass("model forwarded as providerID/modelID")
  else fail("model wrong: " + JSON.stringify(p4?.model))
  if (p4?.agent === "build") pass("agent forwarded as 'build'")
  else fail("agent wrong: " + JSON.stringify(p4?.agent))

  // Case 5: rejection cleanup
  marker = calls.length
  snap = store.getSnapshot()
  const localBefore = snap.messages.filter((m) => m.info.id.startsWith("local_")).length
  promptShouldReject = true
  await store.send("will fail", { attachments: [png] })
  promptShouldReject = false
  await sleep(40)
  snap = store.getSnapshot()
  const leftover = snap.messages.filter((m) => m.info.id.startsWith("local_"))
  if (leftover.length === localBefore) pass("rejection: rejected send's optimistic local_ message removed")
  else fail("rejection: local_ count changed: before " + localBefore + " after " + JSON.stringify(leftover.map((m) => m.info.id)))
  if (!leftover.some((m) => m.parts?.some((part) => part.type === "text" && part.text === "will fail"))) pass("rejection: no local_ message contains 'will fail'")
  else fail("rejection: local_ message with 'will fail' remains: " + JSON.stringify(leftover.map((m) => m.info.id)))
  if (typeof snap.error === "string" && snap.error.length > 0) pass("rejection: state.error set")
  else fail("rejection: state.error empty: " + JSON.stringify(snap.error))

  // Case 6: slash command + attachment bypasses runCommand
  marker = calls.length
  await store.send("/init", { attachments: [png] })
  await sleep(40)
  const ranCommand = calls.slice(marker).some((c) => c[0] === "runCommand")
  prompts = promptCallsSince(marker)
  if (!ranCommand) pass("slash+attachment: runCommand not called")
  else fail("slash+attachment: runCommand was called")
  const p6 = prompts[0]?.[2]
  if (
    p6 &&
    Array.isArray(p6.parts) &&
    p6.parts.some((part) => part.type === "file" && part.url === "data:image/png;base64,AAAA")
  ) pass("slash+attachment: promptAsync called with file part")
  else fail("slash+attachment: promptAsync file part missing: " + JSON.stringify(p6?.parts))

  store.destroy()
  if (process.exitCode !== 1) console.log("ATTACHMENT TEST OK")
} catch (error) {
  fail(error?.stack ?? String(error))
} finally {
  rmSync(temp, { recursive: true, force: true })
}
