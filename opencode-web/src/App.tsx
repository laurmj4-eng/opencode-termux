import { useCallback, useEffect, useMemo, useState } from "react"
import type { ChatStore, UiSettings } from "./lib/store"
import type { Attachment, ModelInfo } from "./lib/types"
import { resolvePersona } from "./lib/agents"
import { resolveVariant, variantOptions } from "./lib/variants"
import { rootOf, sessionModelLabel, subagentNodes } from "./lib/subagents"
import { useChatStore, useFps } from "./hooks/useChat"
import { TopBar } from "./components/TopBar"
import { Sidebar } from "./components/Sidebar"
import { ChatView } from "./components/ChatView"
import { Rail } from "./components/Rail"

const MODEL_STORAGE = "opencode-web.model.v1"
const AGENT_STORAGE = "opencode-web.agent.v1"
const VARIANT_STORAGE = "opencode-web.variant.v1"

function loadVariantMap(): Record<string, string | null> {
  try {
    const raw = window.localStorage.getItem(VARIANT_STORAGE)
    if (!raw) return {}
    const parsed = JSON.parse(raw) as unknown
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return {}
    const out: Record<string, string | null> = {}
    for (const [key, value] of Object.entries(parsed)) {
      if (typeof value === "string" || value === null) out[key] = value
    }
    return out
  } catch {
    return {}
  }
}

function keyOf(model: ModelInfo): string {
  return `${model.providerID}/${model.id}`
}

function defaultModel(models: ModelInfo[]): string | null {
  const preferred =
    models.find((m) => m.providerID === "opencode" && /deepseek|glm|nemotron/i.test(m.id)) ??
    models.find((m) => m.providerID === "opencode") ??
    models[0]
  return preferred ? keyOf(preferred) : null
}

export function App({ store }: { store: ChatStore }) {
  const snapshot = useChatStore(store)
  const { ui } = snapshot
  const fps = useFps(ui.fpsMeter)

  const [draft, setDraft] = useState("")
  const [modelKey, setModelKey] = useState<string | null>(() => {
    try {
      return window.localStorage.getItem(MODEL_STORAGE)
    } catch {
      return null
    }
  })
  const [agentKey, setAgentKey] = useState<string | null>(() => {
    try {
      return window.localStorage.getItem(AGENT_STORAGE)
    } catch {
      return null
    }
  })
  const [variantByModel, setVariantByModel] = useState<Record<string, string | null>>(loadVariantMap)
  const [mcpBusy, setMcpBusy] = useState<Record<string, boolean>>({})
  const [projectBusy, setProjectBusy] = useState(false)
  const [subagentsOpen, setSubagentsOpen] = useState(false)

  const session = snapshot.sessions.find((s) => s.id === snapshot.sessionID) ?? null
  const rootID = useMemo(
    () => rootOf(snapshot.sessionID, snapshot.sessions),
    [snapshot.sessionID, snapshot.sessions],
  )
  const subagentItems = useMemo(
    () =>
      subagentNodes(rootID, snapshot.sessions, snapshot.sessionStatuses).map((node) => ({
        id: node.session.id,
        title: node.session.title,
        agent: node.session.agent,
        model: node.session.model ? sessionModelLabel(node.session) : undefined,
        depth: node.depth,
        running: node.running,
        status: node.status,
        updated: node.session.time.updated,
      })),
    [rootID, snapshot.sessions, snapshot.sessionStatuses],
  )
  const runningSubagents = useMemo(
    () => subagentItems.reduce((count, item) => count + (item.running ? 1 : 0), 0),
    [subagentItems],
  )

  const selectedModel = useMemo(
    () => (modelKey ? snapshot.models.find((model) => keyOf(model) === modelKey) ?? null : null),
    [snapshot.models, modelKey],
  )
  const reasoningOptions = useMemo(
    () => variantOptions(selectedModel?.variants),
    [selectedModel],
  )
  const sessionVariant =
    session?.model && modelKey === `${session.model.providerID}/${session.model.modelID}`
      ? session.model.variant ?? null
      : null
  const storedVariant =
    modelKey !== null && Object.prototype.hasOwnProperty.call(variantByModel, modelKey)
      ? variantByModel[modelKey]
      : undefined
  const reasoning = resolveVariant(
    storedVariant !== undefined ? storedVariant : sessionVariant,
    selectedModel?.variants,
  )

  useEffect(() => {
    const width = window.innerWidth
    if (width <= 1120 && store.getSnapshot().ui.railOpen) store.setUi({ railOpen: false })
    if (width <= 820 && store.getSnapshot().ui.sidebarOpen) store.setUi({ sidebarOpen: false })
  }, [store])

  useEffect(() => {
    const models = snapshot.models
    if (models.length === 0) return
    if (modelKey && models.some((m) => keyOf(m) === modelKey)) return
    const fromSession = session?.model
      ? `${session.model.providerID}/${session.model.modelID}`
      : null
    const next = fromSession && models.some((m) => keyOf(m) === fromSession)
      ? fromSession
      : defaultModel(models)
    if (next && next !== modelKey) setModelKey(next)
  }, [snapshot.models, session, modelKey])

  useEffect(() => {
    if (snapshot.agents.length === 0) return
    const resolved = resolvePersona(agentKey, snapshot.agents)
    if (resolved && resolved !== agentKey) setAgentKey(resolved)
  }, [snapshot.agents, agentKey])

  useEffect(() => {
    if (!agentKey) return
    try {
      window.localStorage.setItem(AGENT_STORAGE, agentKey)
    } catch {
      /* storage unavailable */
    }
  }, [agentKey])

  const setDraftAndFocus = useCallback((value: string) => {
    setDraft(value)
    const input = document.getElementById("composer-input") as HTMLTextAreaElement | null
    if (input && document.activeElement === input) return
    requestAnimationFrame(() => {
      const target = document.getElementById("composer-input") as HTMLTextAreaElement | null
      target?.focus()
      target?.setSelectionRange(value.length, value.length)
    })
  }, [])

  const setUi = useCallback(
    (patch: Partial<UiSettings>) => {
      store.setUi(patch)
    },
    [store],
  )

  const toggleSidebar = useCallback(() => {
    store.setUi({ sidebarOpen: !store.getSnapshot().ui.sidebarOpen })
  }, [store])

  const toggleRail = useCallback(() => {
    store.setUi({ railOpen: !store.getSnapshot().ui.railOpen })
  }, [store])

  const changeModel = useCallback((key: string) => {
    setModelKey(key)
    try {
      window.localStorage.setItem(MODEL_STORAGE, key)
    } catch {
      /* storage unavailable */
    }
  }, [])

  const changeAgent = useCallback((name: string) => {
    setAgentKey(name)
  }, [])

  const changeReasoning = useCallback(
    (next: string | null) => {
      if (!modelKey) return
      setVariantByModel((current) => {
        const updated = { ...current, [modelKey]: next }
        try {
          window.localStorage.setItem(VARIANT_STORAGE, JSON.stringify(updated))
        } catch {
          /* storage unavailable */
        }
        return updated
      })
    },
    [modelKey],
  )

  const send = useCallback(
    async (text: string, attachments: Attachment[] = []) => {
      const value = text.trim()
      if (!value && attachments.length === 0) return
      setDraft("")
      if (!store.getSnapshot().sessionID) {
        await store.createSession({
          modelKey: modelKey ?? undefined,
          agent: agentKey ?? undefined,
          variant: reasoning,
        })
      }
      await store.send(value, {
        modelKey: modelKey ?? undefined,
        agent: agentKey ?? undefined,
        variant: reasoning,
        attachments,
      })
    },
    [store, modelKey, agentKey, reasoning],
  )

  const newSession = useCallback(async () => {
    setDraft("")
    await store.createSession({
      modelKey: modelKey ?? undefined,
      agent: agentKey ?? undefined,
      variant: reasoning,
    })
  }, [store, modelKey, agentKey, reasoning])

  const handleSend = useCallback(
    (text: string, attachments: Attachment[]) => {
      void send(text, attachments)
    },
    [send],
  )

  const handleNew = useCallback(() => {
    void newSession()
  }, [newSession])

  const handleReplyPermission = useCallback(
    (id: string, response: "once" | "always" | "reject") => {
      void store.replyPermission(id, response)
    },
    [store],
  )

  const handleDismissError = useCallback(() => {
    store.clearError()
  }, [store])

  const switchProject = useCallback(
    (directory: string) => {
      setProjectBusy(true)
      void store.setDirectory(directory).finally(() => setProjectBusy(false))
    },
    [store],
  )

  const refreshProjects = useCallback(() => {
    setProjectBusy(true)
    void store.refreshProjects().finally(() => setProjectBusy(false))
  }, [store])

  const selectSession = useCallback(
    (id: string) => {
      setSubagentsOpen(false)
      if (window.innerWidth <= 820) store.setUi({ sidebarOpen: false })
      void store.setSession(id)
    },
    [store],
  )

  const changeSubagentsOpen = useCallback(
    (open: boolean) => {
      setSubagentsOpen(open)
      if (open) {
        void store.refreshSessions()
        void store.refreshStatuses()
      }
    },
    [store],
  )

  const toggleMcp = useCallback(
    async (name: string, connect: boolean) => {
      setMcpBusy((busy) => ({ ...busy, [name]: true }))
      try {
        await store.toggleMcp(name, connect)
      } finally {
        setMcpBusy((busy) => {
          const next = { ...busy }
          delete next[name]
          return next
        })
      }
    },
    [store],
  )

  const handleMcpToggle = useCallback(
    (name: string, connect: boolean) => {
      void toggleMcp(name, connect)
    },
    [toggleMcp],
  )

  const handleMcpRefresh = useCallback(() => {
    void store.refreshMcp()
  }, [store])

  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      const mod = event.ctrlKey || event.metaKey
      if (mod && !event.altKey && event.key.toLowerCase() === "k") {
        event.preventDefault()
        void newSession()
        return
      }
      if (event.altKey && !mod && !event.shiftKey) {
        if (event.key.toLowerCase() === "b") {
          event.preventDefault()
          store.setUi({ sidebarOpen: !store.getSnapshot().ui.sidebarOpen })
        }
        if (event.key.toLowerCase() === "r") {
          event.preventDefault()
          store.setUi({ railOpen: !store.getSnapshot().ui.railOpen })
        }
      }
    }
    window.addEventListener("keydown", onKey)
    return () => window.removeEventListener("keydown", onKey)
  }, [store, newSession])

  useEffect(() => {
    let startX = 0
    let startY = 0
    let tracking = false
    const edgeZone = () => Math.min(112, Math.max(64, window.innerWidth * 0.22))
    const onTouchStart = (event: TouchEvent) => {
      tracking = false
      if (event.touches.length !== 1) return
      const target = event.target as HTMLElement | null
      if (target?.closest("input, textarea, select, [contenteditable='true']")) return
      const touch = event.touches[0]
      startX = touch.clientX
      startY = touch.clientY
      tracking = true
    }
    const onTouchEnd = (event: TouchEvent) => {
      if (!tracking) return
      tracking = false
      const touch = event.changedTouches[0]
      if (!touch) return
      const dx = touch.clientX - startX
      const dy = touch.clientY - startY
      if (Math.abs(dx) < 64 || Math.abs(dy) > 48) return
      const ui = store.getSnapshot().ui
      if (dx > 0) {
        if (!ui.sidebarOpen && startX <= edgeZone()) {
          // Swipe right from the left band: sessions, MCP, todos and context.
          store.setUi({ sidebarOpen: true, railOpen: false })
        } else if (ui.railOpen) {
          store.setUi({ railOpen: false })
        }
        return
      }
      if (ui.sidebarOpen) {
        store.setUi({ sidebarOpen: false })
      } else if (!ui.railOpen && startX >= window.innerWidth - edgeZone()) {
        store.setUi({ railOpen: true, sidebarOpen: false })
      }
    }
    window.addEventListener("touchstart", onTouchStart, { passive: true })
    window.addEventListener("touchend", onTouchEnd, { passive: true })
    return () => {
      window.removeEventListener("touchstart", onTouchStart)
      window.removeEventListener("touchend", onTouchEnd)
    }
  }, [store])

  return (
    <div
      className={`app-frame${ui.sidebarOpen ? "" : " side-collapsed"}${
        ui.railOpen ? "" : " rail-collapsed"
      }`}
      data-density={ui.density}
      data-theme={ui.theme}
    >
      <TopBar
        session={session}
        directory={snapshot.directory}
        status={snapshot.status}
        connection={snapshot.connection}
        models={snapshot.models}
        modelKey={modelKey}
        fps={fps}
        ui={ui}
        subagents={subagentItems}
        subagentsOpen={subagentsOpen}
        runningSubagents={runningSubagents}
        onSubagentsOpenChange={changeSubagentsOpen}
        onSelectSubagent={selectSession}
        onModelChange={changeModel}
        onToggleSidebar={toggleSidebar}
        onToggleRail={toggleRail}
      />

      <div className="shell">
        <Sidebar
          sessions={snapshot.sessions}
          sessionID={snapshot.sessionID}
          mcp={snapshot.mcp}
          mcpBusy={mcpBusy}
          projects={snapshot.projects}
          directory={snapshot.directory}
          projectBusy={projectBusy}
          todos={snapshot.todos}
          status={snapshot.status}
          session={session}
          modelKey={modelKey}
          messageCount={snapshot.messages.length}
          onSelect={selectSession}
          onNew={handleNew}
          onMcpToggle={handleMcpToggle}
          onMcpRefresh={handleMcpRefresh}
          onPickProject={switchProject}
          onOpenFolder={switchProject}
          onRefreshProjects={refreshProjects}
        />

        <ChatView
          snapshot={snapshot}
          draft={draft}
          modelKey={modelKey}
          agents={snapshot.agents}
          agentKey={agentKey}
          reasoning={reasoning}
          reasoningOptions={reasoningOptions}
          onAgentChange={changeAgent}
          onReasoningChange={changeReasoning}
          onDraft={setDraftAndFocus}
          onSend={handleSend}
          onAbort={() => void store.abort()}
          onSelectSession={selectSession}
          onReplyPermission={handleReplyPermission}
          onDismissError={handleDismissError}
        />

        <Rail
          snapshot={snapshot}
          session={session}
          directory={snapshot.directory}
          modelKey={modelKey}
          onUi={setUi}
        />
      </div>

      {ui.sidebarOpen || ui.railOpen ? (
        <button
          type="button"
          className="scrim"
          aria-label="Close panels"
          onClick={() => store.setUi({ sidebarOpen: false, railOpen: false })}
        />
      ) : null}
    </div>
  )
}
