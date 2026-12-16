import { memo } from "react"
import type { ChatSnapshot, UiSettings } from "../lib/store"
import type { SessionInfo } from "../lib/types"
import { formatCost, formatDuration, formatTokens, truncate } from "../lib/format"
import { TodoPanel } from "./TodoPanel"

interface RailProps {
  snapshot: ChatSnapshot
  session: SessionInfo | null
  directory: string | null
  modelKey: string | null
  onUi: (patch: Partial<UiSettings>) => void
}

function Switch({
  checked,
  label,
  onChange,
}: {
  checked: boolean
  label: string
  onChange: (value: boolean) => void
}) {
  return (
    <div className="rail-toggle-row">
      <span>{label}</span>
      <button
        type="button"
        className="switch"
        role="switch"
        aria-checked={checked}
        aria-label={label}
        onClick={() => onChange(!checked)}
      />
    </div>
  )
}

function RailView({ snapshot, session, directory, modelKey, onUi }: RailProps) {
  const tokens = session?.tokens
  const totalTokens = tokens ? tokens.input + tokens.output + tokens.reasoning : 0
  const duration = session ? session.time.updated - session.time.created : 0
  const mcpEntries = Object.entries(snapshot.mcp)
  const mcpUp = mcpEntries.filter(([, status]) => status.status === "connected").length
  const doneTodos = snapshot.todos.filter((todo) => todo.status === "completed").length
  const subagents = session
    ? snapshot.sessions.filter((candidate) => candidate.parentID === session.id)
    : []

  return (
    <aside className="rail" aria-label="Session context">
      <section className="rail-section">
        <div className="rail-title">
          Session
          <span className="rail-title-count">{snapshot.messages.length} msg</span>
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
            <div className="stat-value">
              {snapshot.todos.length ? `${doneTodos}/${snapshot.todos.length}` : "-"}
            </div>
          </div>
        </div>
        <div className="rail-note" style={{ marginTop: 10 }}>
          <div className="shortcut">
            <span>model</span>
            <span className="stat-value" style={{ fontSize: 11 }}>
              {modelKey ?? "auto"}
            </span>
          </div>
          <div className="shortcut" style={{ marginTop: 5 }}>
            <span>project</span>
            <span
              className="stat-value"
              style={{ fontSize: 11 }}
              title={directory ?? session?.directory}
            >
              {directory ?? session?.directory ? truncate(directory ?? session?.directory ?? "", 24) : "-"}
            </span>
          </div>
          <div className="shortcut" style={{ marginTop: 5 }}>
            <span>subagents</span>
            <span
              className="stat-value"
              style={{ fontSize: 11 }}
              title={subagents.map((child) => child.agent ?? child.title).join(", ")}
            >
              {subagents.length}
            </span>
          </div>
        </div>
      </section>

      <section className="rail-section">
        <TodoPanel todos={snapshot.todos} status={snapshot.status} />
      </section>

      <section className="rail-section">
        <div className="rail-title">Runtime</div>
        <div className="shortcut">
          <span>event stream</span>
          <span className={`conn-pill`} style={{ height: 20 }}>
            <span className={`dot ${snapshot.connection}`} aria-hidden="true" />
            {snapshot.connection}
          </span>
        </div>
        <div className="shortcut" style={{ marginTop: 7 }}>
          <span>mcp servers</span>
          <span className="stat-value" style={{ fontSize: 11 }}>
            {mcpUp}/{mcpEntries.length} up
          </span>
        </div>
        <div className="shortcut" style={{ marginTop: 7 }}>
          <span>catalog</span>
          <span className="stat-value" style={{ fontSize: 11 }}>
            {snapshot.models.length} models
          </span>
        </div>
        <div className="shortcut" style={{ marginTop: 7 }}>
          <span>agents</span>
          <span className="stat-value" style={{ fontSize: 11 }}>
            {snapshot.agents.length}
          </span>
        </div>
        <div className="shortcut" style={{ marginTop: 7 }}>
          <span>commands</span>
          <span className="stat-value" style={{ fontSize: 11 }}>
            {snapshot.commands.length}
          </span>
        </div>
      </section>

      <section className="rail-section">
        <div className="rail-title">Display</div>
        <Switch
          label="Show reasoning"
          checked={snapshot.ui.showReasoning}
          onChange={(value) => onUi({ showReasoning: value })}
        />
        <Switch
          label="Auto-collapse thoughts"
          checked={snapshot.ui.autoCollapseReasoning}
          onChange={(value) => onUi({ autoCollapseReasoning: value })}
        />
        <Switch
          label="FPS meter"
          checked={snapshot.ui.fpsMeter}
          onChange={(value) => onUi({ fpsMeter: value })}
        />
        <Switch
          label="Light theme"
          checked={snapshot.ui.theme === "light"}
          onChange={(value) => onUi({ theme: value ? "light" : "dark" })}
        />
      </section>

      <section className="rail-section">
        <div className="rail-title">Shortcuts</div>
        <div className="shortcuts">
          <div className="shortcut">
            <span>New session</span>
            <span className="keys">
              <kbd>Ctrl</kbd>
              <kbd>K</kbd>
            </span>
          </div>
          <div className="shortcut">
            <span>Sessions</span>
            <span className="keys">
              <kbd>Alt</kbd>
              <kbd>B</kbd>
            </span>
          </div>
          <div className="shortcut">
            <span>Context rail</span>
            <span className="keys">
              <kbd>Alt</kbd>
              <kbd>R</kbd>
            </span>
          </div>
          <div className="shortcut">
            <span>Send / newline</span>
            <span className="keys">
              <kbd>Enter</kbd>
              <kbd>Shift</kbd>
            </span>
          </div>
        </div>
      </section>
    </aside>
  )
}

function sameRail(prev: RailProps, next: RailProps): boolean {
  if (
    prev.session !== next.session ||
    prev.directory !== next.directory ||
    prev.modelKey !== next.modelKey ||
    prev.onUi !== next.onUi
  ) {
    return false
  }
  const a = prev.snapshot
  const b = next.snapshot
  return (
    a.messages.length === b.messages.length &&
    a.mcp === b.mcp &&
    a.todos === b.todos &&
    a.sessions === b.sessions &&
    a.models === b.models &&
    a.agents === b.agents &&
    a.commands === b.commands &&
    a.connection === b.connection &&
    a.status === b.status &&
    a.ui === b.ui
  )
}

export const Rail = memo(RailView, sameRail)
