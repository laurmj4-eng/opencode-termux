import type {
  AgentInfo,
  Attachment,
  CommandInfo,
  McpMap,
  MessageEnvelope,
  MessageInfo,
  ModelInfo,
  ModelRef,
  Part,
  PermissionRequest,
  PromptPart,
  ProviderInfo,
  ProjectInfo,
  SessionInfo,
  SessionStatus,
  StreamEnvelope,
  Todo,
} from "./types"
import type { ApiClient } from "./api"
import type { EventStream } from "./sse"

export type SessionStatusType = "idle" | "busy" | "retry"
export type ConnectionState = "connecting" | "live" | "retrying" | "offline"

export interface UiSettings {
  theme: "dark" | "light"
  showReasoning: boolean
  autoCollapseReasoning: boolean
  density: "compact" | "comfortable"
  sidebarOpen: boolean
  railOpen: boolean
  fpsMeter: boolean
}

export interface ChatSnapshot {
  ready: boolean
  sessions: SessionInfo[]
  sessionID: string | null
  messages: MessageEnvelope[]
  status: SessionStatusType
  sessionStatuses: Record<string, SessionStatus>
  mcp: McpMap
  todos: Todo[]
  agents: AgentInfo[]
  commands: CommandInfo[]
  providers: ProviderInfo[]
  models: ModelInfo[]
  permissions: PermissionRequest[]
  connection: ConnectionState
  streamingPartIDs: string[]
  streamingMessageID: string | null
  error: string | null
  version: number
  ui: UiSettings
  projects: ProjectInfo[]
  directory: string | null
}

export interface SendOptions {
  modelKey?: string
  agent?: string
  variant?: string | null
  attachments?: Attachment[]
}

export interface ChatStore {
  getSnapshot(): ChatSnapshot
  subscribe(fn: () => void): () => void
  init(): Promise<void>
  destroy(): void
  setSession(id: string | null): Promise<void>
  refreshSessions(): Promise<void>
  refreshStatuses(): Promise<void>
  refreshMcp(): Promise<void>
  createSession(options?: SendOptions): Promise<void>
  send(text: string, opts?: SendOptions): Promise<void>
  abort(): Promise<void>
  toggleMcp(name: string, connect: boolean): Promise<void>
  replyPermission(id: string, response: "once" | "always" | "reject"): Promise<void>
  setDirectory(dir: string | null): Promise<void>
  refreshProjects(): Promise<void>
  setUi(patch: Partial<UiSettings>): void
  clearError(): void
}

interface BufferedDelta {
  messageID: string
  partID: string
  field: string
  text: string
  at: number
}

interface Internal {
  ready: boolean
  sessions: SessionInfo[]
  sessionID: string | null
  messages: MessageEnvelope[]
  status: SessionStatusType
  sessionStatuses: Record<string, SessionStatus>
  mcp: McpMap
  todos: Todo[]
  agents: AgentInfo[]
  commands: CommandInfo[]
  providers: ProviderInfo[]
  models: ModelInfo[]
  permissions: PermissionRequest[]
  connection: ConnectionState
  streamingPartIDs: string[]
  streamingMessageID: string | null
  error: string | null
  ui: UiSettings
  projects: ProjectInfo[]
  directory: string | null
}

const UI_KEY = "opencode-web.ui.v1"
const LOCAL_PREFIX = "local_"
const DIRECTORY_KEY = "opencode-web.directory.v1"
const DEFAULT_UI: UiSettings = {
  theme: "dark",
  showReasoning: true,
  autoCollapseReasoning: true,
  density: "comfortable",
  sidebarOpen: true,
  railOpen: true,
  fpsMeter: false,
}

function asRecord(value: unknown): Record<string, unknown> | undefined {
  return value !== null && typeof value === "object" ? (value as Record<string, unknown>) : undefined
}
function asArray(value: unknown): unknown[] | undefined {
  return Array.isArray(value) ? value : undefined
}
function asStr(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined
}
function statusesOrEmpty(value: unknown): Record<string, SessionStatus> {
  const record = asRecord(value)
  if (!record) return {}
  const out: Record<string, SessionStatus> = {}
  for (const [id, raw] of Object.entries(record)) {
    const status = asRecord(raw)
    const type = asStr(status?.type)
    if (type !== "idle" && type !== "busy" && type !== "retry") continue
    out[id] = {
      type,
      message: asStr(status?.message),
      attempt: typeof status?.attempt === "number" ? status.attempt : undefined,
      next: typeof status?.next === "number" ? status.next : undefined,
    }
  }
  return out
}
function errText(error: unknown): string {
  if (error instanceof Error) return error.message
  if (typeof error === "string" && error) return error
  return "request failed"
}
function payloadOf(event: StreamEnvelope): Record<string, unknown> {
  return asRecord(event.properties) ?? (event as unknown as Record<string, unknown>)
}
function textOf(part: Part): string | undefined {
  const text = (part as { text?: unknown }).text
  return typeof text === "string" ? text : undefined
}
function setPartText(part: Part, text: string): void {
  ;(part as { text?: string }).text = text
}
function sessionUpdated(session: SessionInfo): number {
  return session.time?.updated ?? session.time?.created ?? 0
}
function flattenModels(providers: ProviderInfo[]): ModelInfo[] {
  const out: ModelInfo[] = []
  const seen = new Set<string>()
  for (const provider of providers) {
    for (const model of Object.values(provider.models ?? {})) {
      const key = `${provider.id}/${model.id}`
      if (seen.has(key)) continue
      seen.add(key)
      out.push({ ...model, providerID: provider.id })
    }
  }
  return out
}
  function resolveModel(key: string | undefined, fallback?: ModelRef | null): { providerID: string; modelID: string } | undefined {
    if (key) {
      const slash = key.indexOf("/")
      if (slash > 0 && slash < key.length - 1) {
        return { providerID: key.slice(0, slash), modelID: key.slice(slash + 1) }
      }
      return undefined
    }
    if (fallback?.providerID && fallback.modelID) {
      return { providerID: fallback.providerID, modelID: fallback.modelID }
    }
    return undefined
  }
  function resolveAgent(candidate: string | undefined, agents: AgentInfo[]): string | undefined {
    if (!candidate) return undefined
    return agents.some((agent) => agent.name === candidate) ? candidate : undefined
  }
function defaultStorage(): Pick<Storage, "getItem" | "setItem"> | undefined {
  return typeof globalThis.localStorage === "undefined" ? undefined : globalThis.localStorage
}
function loadUi(storage: Pick<Storage, "getItem" | "setItem"> | undefined): UiSettings {
  const ui: UiSettings = { ...DEFAULT_UI }
  if (!storage) return ui
  try {
    const parsed = asRecord(JSON.parse(storage.getItem(UI_KEY) ?? "{}") as unknown)
    if (!parsed) return ui
    if (parsed.theme === "dark" || parsed.theme === "light") ui.theme = parsed.theme
    if (parsed.density === "compact" || parsed.density === "comfortable") ui.density = parsed.density
    for (const key of ["showReasoning", "autoCollapseReasoning", "sidebarOpen", "railOpen", "fpsMeter"] as const) {
      if (typeof parsed[key] === "boolean") ui[key] = parsed[key]
    }
  } catch {
    return ui
  }
  return ui
}
function loadDirectory(storage: Pick<Storage, "getItem" | "setItem"> | undefined): string | null {
  if (!storage) return null
  try {
    const parsed = asRecord(JSON.parse(storage.getItem(DIRECTORY_KEY) ?? "null") as unknown)
    const dir = asStr(parsed?.directory)
    return dir && dir.trim().length > 0 ? dir : null
  } catch {
    return null
  }
}
function persistDirectory(
  storage: Pick<Storage, "getItem" | "setItem"> | undefined,
  dir: string | null,
): void {
  try {
    storage?.setItem(DIRECTORY_KEY, JSON.stringify({ directory: dir }))
  } catch {
    /* storage unavailable */
  }
}
function defaultDirectory(projects: ProjectInfo[]): string | null {
  const candidates = projects
    .filter(
      (project) =>
        project.worktree &&
        project.worktree !== "/" &&
        project.worktree !== "\\" &&
        !/^[A-Za-z]:\\Windows(\\|$)/i.test(project.worktree),
    )
    .sort((a, b) => (b.time?.updated ?? 0) - (a.time?.updated ?? 0))
  return candidates[0]?.worktree ?? null
}

export function createChatStore(deps?: {
  api?: ApiClient
  stream?: EventStream
  storage?: Pick<Storage, "getItem" | "setItem">
}): ChatStore {
  const api = deps?.api
  const stream = deps?.stream
  const storage = deps?.storage ?? defaultStorage()
  const state: Internal = {
    ready: false,
    sessions: [],
    sessionID: null,
    messages: [],
    status: "idle",
    sessionStatuses: {},
    mcp: {},
    todos: [],
    agents: [],
    commands: [],
    providers: [],
    models: [],
    permissions: [],
    connection: "connecting",
    streamingPartIDs: [],
    streamingMessageID: null,
    error: null,
    ui: loadUi(storage),
    projects: [],
    directory: null,
  }
  const messageIndex = new Map<string, MessageEnvelope>()
  const partIndex = new Map<string, { msg: MessageEnvelope }>()
  const deltaBuffer = new Map<string, BufferedDelta>()
  const subscribers = new Set<() => void>()
  let version = 0
  let snapshot = buildSnapshot()
  let rafHandle: number | null = null
  let cancelPending: (() => void) | null = null
  let mcpTimer: ReturnType<typeof setTimeout> | null = null
  let sessionLoad = 0
  let localSeq = 0
  let initialized = false
  let destroyed = false

  function buildSnapshot(): ChatSnapshot {
    return {
      ready: state.ready,
      sessions: state.sessions,
      sessionID: state.sessionID,
      messages: [...state.messages],
      status: state.status,
      sessionStatuses: state.sessionStatuses,
      mcp: state.mcp,
      todos: state.todos,
      agents: state.agents,
      commands: state.commands,
      providers: state.providers,
      models: state.models,
      permissions: state.permissions,
      connection: state.connection,
      streamingPartIDs: [...state.streamingPartIDs],
      streamingMessageID: state.streamingMessageID,
      error: state.error,
      version,
      ui: state.ui,
      projects: state.projects,
      directory: state.directory,
    }
  }
  function flushNow(): void {
    if (destroyed) return
    version += 1
    snapshot = buildSnapshot()
    for (const fn of [...subscribers]) fn()
  }
  function queue(): void {
    if (destroyed || rafHandle !== null) return
    const raf = globalThis.requestAnimationFrame
    if (typeof raf === "function") {
      rafHandle = raf.call(globalThis, () => {
        rafHandle = null
        cancelPending = null
        flushNow()
      })
      cancelPending = () => {
        if (rafHandle !== null) globalThis.cancelAnimationFrame?.(rafHandle)
      }
    } else {
      rafHandle = setTimeout(() => {
        rafHandle = null
        cancelPending = null
        flushNow()
      }, 16) as unknown as number
      cancelPending = () => {
        if (rafHandle !== null) clearTimeout(rafHandle)
      }
    }
  }
  function applyTheme(): void {
    if (typeof document !== "undefined") document.documentElement.dataset.theme = state.ui.theme
  }
  function persistUi(): void {
    try {
      storage?.setItem(UI_KEY, JSON.stringify(state.ui))
    } catch {
      /* storage unavailable */
    }
  }
  function sortSessionsDesc(): void {
    state.sessions = [...state.sessions].sort((a, b) => sessionUpdated(b) - sessionUpdated(a))
  }
  function clearStreaming(): void {
    state.streamingPartIDs = []
    state.streamingMessageID = null
  }
  function rebuildIndexes(): void {
    messageIndex.clear()
    partIndex.clear()
    for (const message of state.messages) {
      messageIndex.set(message.info.id, message)
      for (const part of message.parts) partIndex.set(part.id, { msg: message })
    }
  }
  function pruneBuffer(): void {
    const cutoff = Date.now() - 60_000
    for (const [key, entry] of deltaBuffer) {
      if (entry.at < cutoff) deltaBuffer.delete(key)
    }
    while (deltaBuffer.size > 500) {
      const first = deltaBuffer.keys().next().value
      if (first === undefined) break
      deltaBuffer.delete(first)
    }
  }
  function bufferDelta(messageID: string, partID: string, delta: string): void {
    const now = Date.now()
    const entry = deltaBuffer.get(partID) ?? { messageID, partID, field: "text", text: "", at: now }
    entry.messageID = messageID
    entry.text += delta
    entry.at = now
    deltaBuffer.set(partID, entry)
    pruneBuffer()
  }
  function upsertPart(message: MessageEnvelope, incoming: Part): void {
    const index = message.parts.findIndex((part) => part.id === incoming.id)
    if (index >= 0) {
      const existing = message.parts[index]
      const existingText = textOf(existing)
      const incomingText = textOf(incoming)
      if (
        state.streamingMessageID === message.info.id &&
        existingText &&
        (incomingText === undefined || incomingText.length < existingText.length)
      ) {
        setPartText(incoming, existingText)
      }
      message.parts[index] = incoming
    } else {
      message.parts.push(incoming)
    }
    const buffered = deltaBuffer.get(incoming.id)
    if (buffered) {
      const incomingText = textOf(incoming) ?? ""
      if (!incomingText || buffered.text.length > incomingText.length) {
        setPartText(incoming, buffered.text)
      }
      deltaBuffer.delete(incoming.id)
    }
    partIndex.set(incoming.id, { msg: message })
  }
  function removeLocalMessage(localID: string): void {
    state.messages = state.messages.filter((message) => message.info.id !== localID)
    messageIndex.delete(localID)
    for (const [partID, entry] of partIndex) {
      if (entry.msg.info.id === localID) {
        partIndex.delete(partID)
        deltaBuffer.delete(partID)
      }
    }
  }
  function removeOptimisticUser(since: number): void {
    const local = state.messages
      .filter(
        (message) =>
          message.info.id.startsWith(LOCAL_PREFIX) &&
          message.info.role === "user" &&
          message.info.time.created >= since - 60_000,
      )
      .sort((a, b) => a.info.time.created - b.info.time.created)[0]
    if (!local) return
    for (const part of local.parts) partIndex.delete(part.id)
    state.messages = state.messages.filter((message) => message !== local)
    messageIndex.delete(local.info.id)
  }
  function onMessageUpdated(payload: Record<string, unknown>): void {
    if (!state.sessionID) return
    const info = asRecord(payload.info) as unknown as MessageInfo | undefined
    if (!info || info.sessionID !== state.sessionID || !info.id) return
    if (String(info.role).toLowerCase() === "user") {
      removeOptimisticUser(info.time?.created ?? Date.now())
    }
    const existing = messageIndex.get(info.id)
    if (existing) {
      Object.assign(existing.info, info)
    } else {
      const message: MessageEnvelope = { info, parts: [] }
      state.messages.push(message)
      messageIndex.set(info.id, message)
    }
    const title = info.summary?.title
    if (info.role === "assistant" && (info.tokens || info.cost !== undefined || title)) {
      state.sessions = state.sessions.map((session) =>
        session.id === info.sessionID
          ? {
              ...session,
              tokens: info.tokens ?? session.tokens,
              cost: info.cost ?? session.cost,
              title: title ?? session.title,
            }
          : session,
      )
    }
    queue()
  }
  function onPartUpdated(payload: Record<string, unknown>): void {
    if (!state.sessionID) return
    const part = asRecord(payload.part) as unknown as Part | undefined
    if (!part || !part.id || !part.messageID) return
    const sessionID = part.sessionID || asStr(payload.sessionID)
    if (sessionID !== state.sessionID) return
    let message = messageIndex.get(part.messageID)
    if (!message) {
      message = {
        info: { id: part.messageID, sessionID: state.sessionID, role: "assistant", time: { created: Date.now() } },
        parts: [],
      }
      state.messages.push(message)
      messageIndex.set(part.messageID, message)
    }
    upsertPart(message, part)
    queue()
  }
  function onPartDelta(payload: Record<string, unknown>): void {
    if (!state.sessionID) return
    const sessionID = asStr(payload.sessionID)
    if (sessionID !== undefined && sessionID !== state.sessionID) return
    const messageID = asStr(payload.messageID)
    const partID = asStr(payload.partID)
    const delta = asStr(payload.delta)
    if (!messageID || !partID || !delta || asStr(payload.field) !== "text") return
    const message = messageIndex.get(messageID) ?? partIndex.get(partID)?.msg
    const part = message?.parts.find((entry) => entry.id === partID)
    if (part) {
      if (part.type !== "text" && part.type !== "reasoning") return
      setPartText(part, (textOf(part) ?? "") + delta)
    } else {
      bufferDelta(messageID, partID, delta)
    }
    if (!state.streamingPartIDs.includes(partID)) state.streamingPartIDs.push(partID)
    state.streamingMessageID = messageID
    queue()
  }
  function onPartRemoved(payload: Record<string, unknown>): void {
    if (!state.sessionID) return
    const sessionID = asStr(payload.sessionID)
    if (sessionID !== undefined && sessionID !== state.sessionID) return
    const messageID = asStr(payload.messageID)
    const partID = asStr(payload.partID)
    if (!messageID || !partID) return
    const message = messageIndex.get(messageID)
    if (!message) return
    message.parts = message.parts.filter((part) => part.id !== partID)
    partIndex.delete(partID)
    deltaBuffer.delete(partID)
    queue()
  }
  function onMessageRemoved(payload: Record<string, unknown>): void {
    if (!state.sessionID) return
    const sessionID = asStr(payload.sessionID)
    if (sessionID !== undefined && sessionID !== state.sessionID) return
    const messageID = asStr(payload.messageID) ?? asStr(payload.id)
    if (!messageID) return
    const message = messageIndex.get(messageID)
    if (!message) return
    for (const part of message.parts) partIndex.delete(part.id)
    state.messages = state.messages.filter((entry) => entry !== message)
    messageIndex.delete(messageID)
    queue()
  }
  function onSessionUpsert(payload: Record<string, unknown>): void {
    const info = (asRecord(payload.info) ?? payload) as unknown as SessionInfo | undefined
    if (!info?.id) return
    const index = state.sessions.findIndex((session) => session.id === info.id)
    if (index >= 0) {
      state.sessions = state.sessions.map((session, at) =>
        at === index ? { ...session, ...info } : session,
      )
    } else {
      state.sessions = [...state.sessions, info]
    }
    sortSessionsDesc()
    queue()
  }
  function onSessionDeleted(payload: Record<string, unknown>): void {
    const id = asStr(payload.sessionID) ?? asStr(payload.id) ?? asStr(asRecord(payload.info)?.id)
    if (!id) return
    state.sessions = state.sessions.filter((session) => session.id !== id)
    if (state.sessionStatuses[id]) {
      const next = { ...state.sessionStatuses }
      delete next[id]
      state.sessionStatuses = next
    }
    if (state.sessionID === id) {
      const next = state.sessions[0]?.id ?? null
      void setSession(next)
    }
    queue()
  }
  function applySessionStatus(sessionID: string, status: SessionStatus): void {
    state.sessionStatuses = { ...state.sessionStatuses, [sessionID]: status }
    if (state.sessionID === sessionID) {
      state.status = status.type
      if (status.type === "idle") clearStreaming()
    }
    queue()
  }
  function onSessionStatus(payload: Record<string, unknown>): void {
    const sessionID = asStr(payload.sessionID) ?? state.sessionID
    if (!sessionID) return
    const raw = asRecord(payload.status)
    const type = asStr(raw?.type) ?? asStr(payload.status)
    if (type !== "idle" && type !== "busy" && type !== "retry") return
    applySessionStatus(sessionID, {
      type,
      message: asStr(raw?.message),
      attempt: typeof raw?.attempt === "number" ? raw.attempt : undefined,
      next: typeof raw?.next === "number" ? raw.next : undefined,
    })
  }
  function onSessionIdle(payload: Record<string, unknown>): void {
    const sessionID = asStr(payload.sessionID) ?? state.sessionID
    if (!sessionID) return
    applySessionStatus(sessionID, { type: "idle" })
  }
  function onSessionError(payload: Record<string, unknown>): void {
    const sessionID = asStr(payload.sessionID) ?? state.sessionID
    if (!sessionID) return
    if (sessionID !== state.sessionID) {
      applySessionStatus(sessionID, { type: "idle" })
      return
    }
    const raw = payload.error
    const record = asRecord(raw)
    const message =
      (typeof raw === "string" && raw) ||
      asStr(record?.message) ||
      asStr(asRecord(record?.data)?.message) ||
      "session error"
    if (/aborted/i.test(message) || /MessageAbortedError/i.test(message)) {
      applySessionStatus(sessionID, { type: "idle" })
      return
    }
    state.error = message
    applySessionStatus(sessionID, { type: "idle" })
  }
  function onTodoUpdated(payload: Record<string, unknown>): void {
    const sessionID = asStr(payload.sessionID)
    if (sessionID !== undefined && sessionID !== state.sessionID) return
    const todos = asArray(payload.todos) as Todo[] | undefined
    if (!todos) return
    state.todos = todos
    queue()
  }
  function onPermissionAsked(payload: Record<string, unknown>): void {
    const id = asStr(payload.id) ?? asStr(payload.permissionID)
    const sessionID = asStr(payload.sessionID)
    if (!id || !sessionID || sessionID !== state.sessionID) return
    if (state.permissions.some((permission) => permission.id === id)) return
    state.permissions = [
      ...state.permissions,
      {
        ...(payload as object),
        id,
        sessionID,
        permission: asStr(payload.permission) ?? "",
      } as unknown as PermissionRequest,
    ]
    queue()
  }
  function onPermissionReplied(payload: Record<string, unknown>): void {
    const requestID = asStr(payload.requestID) ?? asStr(payload.id)
    if (!requestID) return
    state.permissions = state.permissions.filter((permission) => permission.id !== requestID)
    queue()
  }
  function scheduleMcpRefresh(): void {
    if (mcpTimer !== null) return
    mcpTimer = setTimeout(() => {
      mcpTimer = null
      void refreshMcp()
    }, 400)
  }
  function handleEvent(event: StreamEnvelope): void {
    if (destroyed) return
    const payload = payloadOf(event)
    switch (event.type) {
      case "message.updated":
        onMessageUpdated(payload)
        break
      case "message.part.updated":
        onPartUpdated(payload)
        break
      case "message.part.delta":
        onPartDelta(payload)
        break
      case "message.part.removed":
        onPartRemoved(payload)
        break
      case "message.removed":
        onMessageRemoved(payload)
        break
      case "session.created":
      case "session.updated":
        onSessionUpsert(payload)
        break
      case "session.deleted":
        onSessionDeleted(payload)
        break
      case "session.status":
        onSessionStatus(payload)
        break
      case "session.idle":
        onSessionIdle(payload)
        break
      case "session.error":
        onSessionError(payload)
        break
      case "todo.updated":
        onTodoUpdated(payload)
        break
      case "permission.asked":
        onPermissionAsked(payload)
        break
      case "permission.replied":
        onPermissionReplied(payload)
        break
      case "mcp.tools.changed":
        scheduleMcpRefresh()
        break
      default:
        break
    }
  }
  function onStreamStatus(next: ConnectionState): void {
    if (destroyed) return
    const previous = state.connection
    state.connection = next
    if (next === "live" && (previous === "retrying" || previous === "offline") && state.sessionID) {
      void reloadMessages(state.sessionID)
    }
    queue()
  }
  async function reloadMessages(sessionID: string): Promise<void> {
    if (!api || destroyed) return
    try {
      const messages = await api.getMessages(sessionID, 200)
      if (destroyed || state.sessionID !== sessionID) return
      state.messages = [...messages].sort((a, b) => a.info.time.created - b.info.time.created)
      rebuildIndexes()
      queue()
    } catch {
      /* keep the current transcript */
    }
  }
  async function loadProviders(): Promise<void> {
    if (!api) return
    try {
      const providers = await api.listProviders()
      if (destroyed) return
      state.providers = providers
      state.models = flattenModels(providers)
      queue()
    } catch (error) {
      if (!destroyed && !state.error) state.error = errText(error)
      queue()
    }
  }
  async function refreshProjects(): Promise<void> {
    if (!api) return
    try {
      const projects = await api.listProjects()
      if (destroyed) return
      state.projects = [...projects].sort(
        (a, b) => (b.time?.updated ?? 0) - (a.time?.updated ?? 0),
      )
    } catch (error) {
      if (!destroyed) state.error = errText(error)
    }
    queue()
  }
  async function init(): Promise<void> {
    if (initialized) return
    initialized = true
    applyTheme()
    let firstError: string | null = null
    const persisted = loadDirectory(storage)
    let initialDirectory = persisted
    if (api) {
      try {
        const projects = await api.listProjects()
        if (destroyed) return
        state.projects = [...projects].sort(
          (a, b) => (b.time?.updated ?? 0) - (a.time?.updated ?? 0),
        )
      } catch (error) {
        firstError = errText(error)
      }
      if (initialDirectory === null) initialDirectory = defaultDirectory(state.projects)
      state.directory = initialDirectory
      api.setDirectory(initialDirectory)
      persistDirectory(storage, initialDirectory)
      const [sessions, mcp, agents, commands] = await Promise.allSettled([
        api.listSessions(100),
        api.listMcp(),
        api.listAgents(),
        api.listCommands(),
      ])
      if (sessions.status === "fulfilled") {
        state.sessions = sessions.value
        sortSessionsDesc()
      } else if (!firstError) {
        firstError = errText(sessions.reason)
      }
      if (mcp.status === "fulfilled") state.mcp = mcp.value
      else if (!firstError) firstError = errText(mcp.reason)
      if (agents.status === "fulfilled") state.agents = agents.value
      else if (!firstError) firstError = errText(agents.reason)
      if (commands.status === "fulfilled") state.commands = commands.value
      else if (!firstError) firstError = errText(commands.reason)
    }
    if (firstError) state.error = firstError
    state.ready = true
    void loadProviders()
    if (stream) {
      try {
        stream.start({
          onEvent: handleEvent,
          onStatus: onStreamStatus,
          directory: state.directory ?? undefined,
        })
      } catch (error) {
        state.connection = "offline"
        state.error = state.error ?? errText(error)
      }
    }
    flushNow()
    const first = state.sessions.find((session) => !session.parentID) ?? state.sessions[0]
    await setSession(first?.id ?? null)
    void refreshStatuses()
  }
  async function setDirectory(next: string | null): Promise<void> {
    const target = next && next.trim().length > 0 ? next.trim() : null
    if (state.directory === target) return
    state.directory = target
    api?.setDirectory(target)
    persistDirectory(storage, target)
    const token = ++sessionLoad
    state.sessionID = null
    state.messages = []
    state.todos = []
    state.permissions = []
    state.error = null
    state.status = "idle"
    state.sessionStatuses = {}
    clearStreaming()
    messageIndex.clear()
    partIndex.clear()
    deltaBuffer.clear()
    flushNow()
    await refreshProjects()
    if (stream) {
      try {
        stream.start({
          onEvent: handleEvent,
          onStatus: onStreamStatus,
          directory: target ?? undefined,
        })
      } catch (error) {
        state.connection = "offline"
        state.error = state.error ?? errText(error)
      }
    }
    if (api) {
      const [agents, commands] = await Promise.allSettled([api.listAgents(), api.listCommands()])
      if (destroyed) return
      if (agents.status === "fulfilled") state.agents = agents.value
      if (commands.status === "fulfilled") state.commands = commands.value
    }
    await refreshSessions()
    if (destroyed || token !== sessionLoad) return
    const first = state.sessions.find((session) => !session.parentID) ?? state.sessions[0]
    await setSession(first?.id ?? null)
    void loadProviders()
    void refreshMcp()
    void refreshStatuses()
    flushNow()
  }
  async function setSession(id: string | null): Promise<void> {
    if (state.sessionID === id) return
    const token = ++sessionLoad
    state.sessionID = id
    state.messages = []
    state.todos = []
    state.permissions = []
    state.error = null
    state.status = id ? (state.sessionStatuses[id]?.type ?? "idle") : "idle"
    clearStreaming()
    messageIndex.clear()
    partIndex.clear()
    deltaBuffer.clear()
    if (id === null || !api) {
      flushNow()
      return
    }
    flushNow()
    const [messages, todos] = await Promise.allSettled([api.getMessages(id, 200), api.listTodos(id)])
    if (token !== sessionLoad || destroyed) return
    if (messages.status === "fulfilled") {
      state.messages = [...messages.value].sort((a, b) => a.info.time.created - b.info.time.created)
      rebuildIndexes()
    } else {
      state.error = errText(messages.reason)
    }
    if (todos.status === "fulfilled") state.todos = todos.value
    else state.error = state.error ?? errText(todos.reason)
    flushNow()
  }
  async function refreshSessions(): Promise<void> {
    if (!api) return
    const scope = state.directory
    try {
      const sessions = await api.listSessions(100)
      if (destroyed || state.directory !== scope) return
      state.sessions = sessions
      sortSessionsDesc()
    } catch (error) {
      if (destroyed || state.directory !== scope) return
      state.error = errText(error)
    }
    queue()
  }
  async function refreshStatuses(): Promise<void> {
    if (!api) return
    const scope = state.directory
    try {
      const statuses = statusesOrEmpty(await api.listStatuses())
      if (destroyed || state.directory !== scope) return
      state.sessionStatuses = { ...state.sessionStatuses, ...statuses }
      const current = state.sessionID ? statuses[state.sessionID] : undefined
      if (current) state.status = current.type
    } catch {
      // Session status is supplementary; keep the current snapshot on failure.
    }
    queue()
  }
  async function refreshMcp(): Promise<void> {
    if (!api) return
    const scope = state.directory
    try {
      const mcp = await api.listMcp()
      if (destroyed || state.directory !== scope) return
      state.mcp = mcp
    } catch (error) {
      if (destroyed || state.directory !== scope) return
      state.error = errText(error)
    }
    queue()
  }
  async function createSession(options?: SendOptions): Promise<void> {
    if (!api) return
    const scope = state.directory
    const current = state.sessions.find((session) => session.id === state.sessionID)
    const model = resolveModel(options?.modelKey, current?.model)
    const variant =
      options?.variant !== undefined
        ? options.variant ?? undefined
        : current?.model?.variant ?? undefined
    try {
      const created = await api.createSession({
        agent: resolveAgent(options?.agent ?? current?.agent, state.agents),
        model: model
          ? {
              id: model.modelID,
              providerID: model.providerID,
              variant,
            }
          : undefined,
      })
      await refreshSessions()
      if (destroyed || state.directory !== scope) return
      if (created?.id) {
        await setSession(created.id)
      } else {
        state.error = "session creation returned no id"
        queue()
      }
    } catch (error) {
      state.error = errText(error)
      queue()
    }
  }
  async function send(text: string, opts?: SendOptions): Promise<void> {
    const trimmed = text.trim()
    const attachments = opts?.attachments ?? []
    const parts: PromptPart[] = []
    if (trimmed) parts.push({ type: "text", text: trimmed })
    for (const attachment of attachments) {
      parts.push({
        type: "file",
        mime: attachment.mime,
        filename: attachment.filename,
        url: attachment.dataUrl,
      })
    }
    if (parts.length === 0 || !api) return
    let sessionID = state.sessionID
    if (!sessionID) {
      await createSession(opts)
      sessionID = state.sessionID
      if (!sessionID) return
    }
    const current = state.sessions.find((session) => session.id === sessionID)
    const model = resolveModel(opts?.modelKey, current?.model)
    const agent = resolveAgent(opts?.agent ?? current?.agent, state.agents)
    const variant =
      opts?.variant !== undefined ? opts.variant ?? undefined : current?.model?.variant ?? undefined
    if (trimmed.startsWith("/") && attachments.length === 0) {
      const body = trimmed.slice(1)
      const space = body.indexOf(" ")
      const name = space === -1 ? body : body.slice(0, space)
      const rest = space === -1 ? "" : body.slice(space + 1).trim()
      if (name && state.commands.some((command) => command.name === name)) {
        state.error = null
        try {
          await api.runCommand(sessionID, { command: name, arguments: rest, agent, model, variant })
          void refreshSessions()
        } catch (error) {
          state.error = errText(error)
          queue()
        }
        return
      }
    }
    const stamp = Date.now()
    localSeq += 1
    const localID = `${LOCAL_PREFIX}${stamp}_${localSeq}`
    const localPartID = `${localID}_part`
    const optimisticParts: Part[] = []
    if (trimmed) {
      optimisticParts.push({ id: localPartID, messageID: localID, sessionID, type: "text", text: trimmed })
    }
    attachments.forEach((attachment, index) => {
      optimisticParts.push({
        id: `${localID}_file_${index}`,
        messageID: localID,
        sessionID,
        type: "file",
        mime: attachment.mime,
        filename: attachment.filename,
        url: attachment.dataUrl,
      })
    })
    const optimistic: MessageEnvelope = {
      info: { id: localID, sessionID, role: "user", time: { created: stamp } },
      parts: optimisticParts,
    }
    state.messages.push(optimistic)
    messageIndex.set(localID, optimistic)
    for (const part of optimisticParts) partIndex.set(part.id, { msg: optimistic })
    state.status = "busy"
    state.error = null
    clearStreaming()
    flushNow()
    try {
      await api.promptAsync(sessionID, { parts, model, agent, variant })
      void refreshSessions()
      if (state.connection !== "live") {
        setTimeout(() => {
          if (!destroyed && state.sessionID === sessionID) void reloadMessages(sessionID)
        }, 600)
      }
    } catch (error) {
      removeLocalMessage(localID)
      state.error = errText(error)
      state.status = "idle"
      flushNow()
    }
  }
  async function abort(): Promise<void> {
    const sessionID = state.sessionID
    if (!sessionID || !api) return
    try {
      await api.abort(sessionID)
    } catch (error) {
      state.error = errText(error)
    }
    state.status = "idle"
    clearStreaming()
    queue()
  }
  async function toggleMcp(name: string, connect: boolean): Promise<void> {
    if (!api) return
    try {
      if (connect) await api.connectMcp(name)
      else await api.disconnectMcp(name)
      await refreshMcp()
    } catch (error) {
      state.error = errText(error)
      queue()
    }
  }
  async function replyPermission(id: string, response: "once" | "always" | "reject"): Promise<void> {
    const sessionID = state.sessionID
    if (!sessionID || !api) return
    try {
      await api.replyPermission(sessionID, id, response)
      state.permissions = state.permissions.filter((permission) => permission.id !== id)
      state.error = null
    } catch (error) {
      state.error = errText(error)
    }
    queue()
  }
  function setUi(patch: Partial<UiSettings>): void {
    const themeChanged = patch.theme !== undefined && patch.theme !== state.ui.theme
    state.ui = { ...state.ui, ...patch }
    persistUi()
    if (themeChanged) applyTheme()
    queue()
  }
  function clearError(): void {
    state.error = null
    queue()
  }
  function destroy(): void {
    destroyed = true
    stream?.stop()
    if (cancelPending) {
      cancelPending()
      cancelPending = null
    }
    rafHandle = null
    if (mcpTimer !== null) {
      clearTimeout(mcpTimer)
      mcpTimer = null
    }
    subscribers.clear()
    messageIndex.clear()
    partIndex.clear()
    deltaBuffer.clear()
  }

  return {
    getSnapshot: () => snapshot,
    subscribe: (fn: () => void) => {
      subscribers.add(fn)
      return () => {
        subscribers.delete(fn)
      }
    },
    init,
    destroy,
    setSession,
    refreshSessions,
    refreshStatuses,
    refreshMcp,
    setDirectory,
    refreshProjects,
    createSession,
    send,
    abort,
    toggleMcp,
    replyPermission,
    setUi,
    clearError,
  }
}
