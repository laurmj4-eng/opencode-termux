import { memo, useEffect, useMemo, useState } from "react"
import { ChevronDown, ChevronRight, Plus, Search } from "lucide-react"
import type { McpMap, ProjectInfo, SessionInfo, Todo } from "../lib/types"
import { formatCost, formatDuration, formatTokens, groupByDay, relativeTime, sessionTitle } from "../lib/format"
import { McpPanel } from "./McpPanel"
import { ProjectPicker } from "./ProjectPicker"
import { TodoPanel } from "./TodoPanel"

interface SidebarProps {
  sessions: SessionInfo[]
  sessionID: string | null
  mcp: McpMap
  mcpBusy: Record<string, boolean>
  projects: ProjectInfo[]
  directory: string | null
  projectBusy: boolean
  todos: Todo[]
  status: "idle" | "busy" | "retry"
  session: SessionInfo | null
  modelKey: string | null
  messageCount: number
  onSelect: (id: string) => void
  onNew: () => void
  onMcpToggle: (name: string, connect: boolean) => void
  onMcpRefresh: () => void
  onPickProject: (directory: string) => void
  onOpenFolder: (path: string) => void
  onRefreshProjects: () => void
}

function SidebarView({
  sessions,
  sessionID,
  mcp,
  mcpBusy,
  projects,
  directory,
  projectBusy,
  todos,
  status,
  session,
  modelKey,
  messageCount,
  onSelect,
  onNew,
  onMcpToggle,
  onMcpRefresh,
  onPickProject,
  onOpenFolder,
  onRefreshProjects,
}: SidebarProps) {
  const [query, setQuery] = useState("")
  const [expanded, setExpanded] = useState<Record<string, boolean>>({})

  const sessionMap = useMemo(() => {
    const map = new Map<string, SessionInfo>()
    for (const s of sessions) {
      map.set(s.id, s)
    }
    return map
  }, [sessions])

  const childrenByParent = useMemo(() => {
    const map = new Map<string, SessionInfo[]>()
    for (const s of sessions) {
      if (s.parentID) {
        const list = map.get(s.parentID)
        if (list) {
          list.push(s)
        } else {
          map.set(s.parentID, [s])
        }
      }
    }
    return map
  }, [sessions])

  const roots = useMemo(() => {
    const result: SessionInfo[] = []
    for (const s of sessions) {
      if (!s.parentID) {
        result.push(s)
        continue
      }
      if (!sessionMap.has(s.parentID)) {
        result.push(s)
      }
    }
    return result
  }, [sessions, sessionMap])

  const filteredRoots = useMemo(() => {
    const q = query.trim().toLowerCase()
    if (!q) return roots
    const matched = new Set<string>()
    for (const s of sessions) {
      const title = sessionTitle(s).toLowerCase()
      const agent = (s.agent ?? "").toLowerCase()
      if (title.includes(q) || agent.includes(q)) {
        matched.add(s.id)
        if (s.parentID) {
          matched.add(s.parentID)
        }
      }
    }
    return roots.filter((r) => matched.has(r.id))
  }, [roots, sessions, query])

  useEffect(() => {
    if (!sessionID) return
    const current = sessionMap.get(sessionID)
    if (current?.parentID && sessionMap.has(current.parentID)) {
      setExpanded((prev) => ({ ...prev, [current.parentID!]: true }))
    }
  }, [sessionID, sessionMap])

  useEffect(() => {
    const q = query.trim().toLowerCase()
    if (!q) return
    const toExpand: Record<string, boolean> = {}
    for (const s of sessions) {
      if (!s.parentID) continue
      const title = sessionTitle(s).toLowerCase()
      const agent = (s.agent ?? "").toLowerCase()
      if ((title.includes(q) || agent.includes(q)) && sessionMap.has(s.parentID)) {
        toExpand[s.parentID] = true
      }
    }
    if (Object.keys(toExpand).length > 0) {
      setExpanded((prev) => ({ ...prev, ...toExpand }))
    }
  }, [query, sessions, sessionMap])

  const groups = useMemo(() => groupByDay(filteredRoots), [filteredRoots])

  const tokens = session?.tokens
  const totalTokens = tokens ? tokens.input + tokens.output + tokens.reasoning : 0
  const duration = session ? session.time.updated - session.time.created : 0
  const doneTodos = todos.filter((todo) => todo.status === "completed").length

  const toggleExpanded = (id: string) => {
    setExpanded((prev) => ({ ...prev, [id]: !prev[id] }))
  }

  return (
    <aside className="sidebar" aria-label="Sessions and MCP servers">
      <div className="side-top">
        <ProjectPicker
          projects={projects}
          directory={directory}
          busy={projectBusy}
          onPick={onPickProject}
          onOpenFolder={onOpenFolder}
          onRefresh={onRefreshProjects}
        />

        <button type="button" className="new-session-btn" onClick={onNew}>
          <span style={{ display: "inline-flex", alignItems: "center", gap: 7 }}>
            <Plus size={14} strokeWidth={1.9} />
            New session
          </span>
          <span className="kbd-hint">CTRL K</span>
        </button>

        <div className="search-box">
          <Search size={12} strokeWidth={1.8} />
          <input
            value={query}
            onChange={(event) => setQuery(event.target.value)}
            placeholder="Filter sessions"
            aria-label="Filter sessions"
          />
        </div>
      </div>

      <div className="side-mobile-extra">
        <section className="rail-section">
          <div className="rail-title">
            Context
            <span className="rail-title-count">{messageCount} msg</span>
          </div>
          <div className="stat-grid">
            <div className="stat">
              <div className="stat-label">tokens</div>
              <div className="stat-value">{formatTokens(totalTokens)}</div>
            </div>
            <div className="stat">
              <div className="stat-label">cost</div>
              <div className="stat-value">{formatCost(session?.cost)}</div>
            </div>
            <div className="stat">
              <div className="stat-label">elapsed</div>
              <div className="stat-value">{formatDuration(duration)}</div>
            </div>
            <div className="stat">
              <div className="stat-label">plan</div>
              <div className="stat-value">{todos.length ? `${doneTodos}/${todos.length}` : "-"}</div>
            </div>
          </div>
          <div className="rail-note" style={{ marginTop: 10 }}>
            <div className="shortcut">
              <span>model</span>
              <span className="stat-value" style={{ fontSize: 11 }}>
                {modelKey ?? "auto"}
              </span>
            </div>
          </div>
        </section>
        <section className="rail-section">
          <TodoPanel todos={todos} status={status} />
        </section>
      </div>

      <div className="session-scroll">
        {groups.length === 0 ? (
          <div className="side-empty">{query ? "No session matches this filter." : "No sessions yet."}</div>
        ) : (
          groups.map((group) => (
            <div className="session-group" key={group.label}>
              <div className="group-label">{group.label}</div>
              {group.items.map((s) => {
                const active = s.id === sessionID
                const children = childrenByParent.get(s.id) ?? []
                const isExpanded = expanded[s.id] ?? false
                const childCount = children.length
                return (
                  <div key={s.id}>
                    <div className="session-row">
                      <button
                        type="button"
                        className={`session-item${active ? " active" : ""}`}
                        onClick={() => onSelect(s.id)}
                        aria-current={active ? "true" : undefined}
                      >
                        <span className="active-marker" aria-hidden="true" />
                        <span className="session-item-body">
                          <span className="session-name">{sessionTitle(s)}</span>
                          <span className="session-meta">
                            <span>{relativeTime(s.time.updated)}</span>
                            {s.agent ? (
                              <>
                                <span className="sep">/</span>
                                <span>{s.agent}</span>
                              </>
                            ) : null}
                          </span>
                        </span>
                      </button>
                      {childCount > 0 ? (
                        <button
                          type="button"
                          className="session-toggle"
                          onClick={(e) => {
                            e.stopPropagation()
                            toggleExpanded(s.id)
                          }}
                          aria-label={isExpanded ? "Collapse subagents" : "Expand subagents"}
                        >
                          {isExpanded ? <ChevronDown size={14} /> : <ChevronRight size={14} />}
                          <span className="session-subcount">{childCount} sub</span>
                        </button>
                      ) : null}
                    </div>
                    {childCount > 0 && isExpanded ? (
                      <div className="session-kids">
                        {children.map((child) => {
                          const childActive = child.id === sessionID
                          return (
                            <button
                              type="button"
                              key={child.id}
                              className={`session-item sub${childActive ? " active" : ""}`}
                              onClick={() => onSelect(child.id)}
                              aria-current={childActive ? "true" : undefined}
                            >
                              <span className="active-marker" aria-hidden="true" />
                              <span className="session-item-body">
                                <span className="session-name">{sessionTitle(child)}</span>
                                <span className="session-meta">
                                  <span>{relativeTime(child.time.updated)}</span>
                                  {child.agent ? (
                                    <>
                                      <span className="sep">/</span>
                                      <span>{child.agent}</span>
                                    </>
                                  ) : null}
                                </span>
                              </span>
                            </button>
                          )
                        })}
                      </div>
                    ) : null}
                  </div>
                )
              })}
            </div>
          ))
        )}
      </div>

      <div className="mcp-dock">
        <McpPanel mcp={mcp} busy={mcpBusy} onToggle={onMcpToggle} onRefresh={onMcpRefresh} />
      </div>
    </aside>
  )
}

export const Sidebar = memo(SidebarView)
