import { memo } from "react"
import { PanelLeft, PanelRight } from "lucide-react"
import type { ModelInfo, SessionInfo } from "../lib/types"
import type { ConnectionState, SessionStatusType, UiSettings } from "../lib/store"
import { ModelPicker } from "./ModelPicker"
import { SubagentPanel } from "./SubagentPanel"
import type { SubagentItem } from "./SubagentPanel"

interface TopBarProps {
  session: SessionInfo | null
  directory: string | null
  status: SessionStatusType
  connection: ConnectionState
  models: ModelInfo[]
  modelKey: string | null
  fps: number
  ui: UiSettings
  subagents: SubagentItem[]
  subagentsOpen: boolean
  runningSubagents: number
  onSubagentsOpenChange: (open: boolean) => void
  onSelectSubagent: (id: string) => void
  onModelChange: (key: string) => void
  onToggleSidebar: () => void
  onToggleRail: () => void
}

const CONNECTION_LABEL: Record<ConnectionState, string> = {
  connecting: "connecting",
  live: "live",
  retrying: "retrying",
  offline: "offline",
}

const SEPARATOR = /[\\/]+/

function projectName(directory: string | null): string {
  if (!directory) return "no project"
  const parts = directory.split(SEPARATOR).filter(Boolean)
  return parts[parts.length - 1] ?? directory
}

function TopBarView({
  session,
  directory,
  status,
  connection,
  models,
  modelKey,
  fps,
  ui,
  subagents,
  subagentsOpen,
  runningSubagents,
  onSubagentsOpenChange,
  onSelectSubagent,
  onModelChange,
  onToggleSidebar,
  onToggleRail,
}: TopBarProps) {
  const subtitle = session
    ? [
        projectName(directory),
        session.agent ?? "default agent",
        session.slug ?? session.id.slice(0, 14),
      ]
    : [projectName(directory), "no session", "select or create one"]

  return (
    <header className="top-bar">
      <div className="tb-brand">
        <div className="brand">
          <span className="brand-mark" aria-hidden="true" />
          <span className="brand-copy">
            <span className="brand-title">opencode</span>
            <span className="brand-sub">workspace</span>
          </span>
        </div>
      </div>

      <div className="tb-main">
        <button
          type="button"
          className="icon-btn"
          onClick={onToggleSidebar}
          aria-pressed={ui.sidebarOpen}
          aria-label={ui.sidebarOpen ? "Hide session sidebar" : "Show session sidebar"}
          title="Toggle sessions (Alt+B)"
        >
          <PanelLeft size={15} strokeWidth={1.6} />
        </button>

        <div className="crumb">
          <span className="crumb-title">{session?.title ?? "New workspace"}</span>
          <span className="crumb-sub">
            <span title={directory ?? undefined}>{subtitle[0]}</span>
            <span aria-hidden="true">/</span>
            <span>{subtitle[1]}</span>
            <span aria-hidden="true">/</span>
            <span>{subtitle[2]}</span>
            {status !== "idle" ? <span className="dot live" aria-hidden="true" /> : null}
          </span>
        </div>
      </div>

      <div className="tb-right">
        <span className="conn-pill" title={`Event stream: ${CONNECTION_LABEL[connection]}`}>
          <span className={`dot ${connection}`} aria-hidden="true" />
          <span className="conn-label">{CONNECTION_LABEL[connection]}</span>
        </span>

        {ui.fpsMeter ? (
          <span className={`fps-meter${fps > 0 && fps < 50 ? " warn" : ""}`} title="Frames per second">
            <strong>{fps}</strong>
            <span>fps</span>
          </span>
        ) : null}

        <SubagentPanel
          items={subagents}
          open={subagentsOpen}
          onOpenChange={onSubagentsOpenChange}
          onSelect={onSelectSubagent}
          currentID={session?.id ?? null}
          runningCount={runningSubagents}
        />

        <ModelPicker models={models} value={modelKey} onChange={onModelChange} />

        <button
          type="button"
          className="icon-btn"
          onClick={onToggleRail}
          aria-pressed={ui.railOpen}
          aria-label={ui.railOpen ? "Hide context rail" : "Show context rail"}
          title="Toggle context rail (Alt+R)"
        >
          <PanelRight size={15} strokeWidth={1.6} />
        </button>
      </div>
    </header>
  )
}

export const TopBar = memo(TopBarView)
