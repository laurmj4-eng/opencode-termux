import { useEffect, useRef, useState } from "react"
import { Users } from "lucide-react"
import { relativeTime } from "../lib/format"
import "./SubagentPanel.css"

export interface SubagentItem {
  id: string
  title: string
  agent?: string
  model?: string
  depth: number
  running: boolean
  status: string
  updated?: number
}

interface SubagentPanelProps {
  items: SubagentItem[]
  open: boolean
  onOpenChange: (open: boolean) => void
  onSelect: (id: string) => void
  currentID?: string | null
  runningCount: number
}

export function SubagentPanel({
  items,
  open,
  onOpenChange,
  onSelect,
  currentID,
  runningCount,
}: SubagentPanelProps) {
  const rootRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)
  const popRef = useRef<HTMLDivElement>(null)
  const [active, setActive] = useState(0)
  const wasOpenRef = useRef(false)

  useEffect(() => {
    if (open) {
      setActive(0)
      wasOpenRef.current = true
      const raf = requestAnimationFrame(() => popRef.current?.focus())
      return () => cancelAnimationFrame(raf)
    }
    if (wasOpenRef.current) {
      wasOpenRef.current = false
      requestAnimationFrame(() => triggerRef.current?.focus())
    }
  }, [open])

  useEffect(() => {
    if (!open) return
    const onDown = (event: PointerEvent) => {
      if (rootRef.current && !rootRef.current.contains(event.target as Node)) {
        onOpenChange(false)
      }
    }
    document.addEventListener("pointerdown", onDown)
    return () => document.removeEventListener("pointerdown", onDown)
  }, [open, onOpenChange])

  useEffect(() => {
    if (!open) return
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.preventDefault()
        onOpenChange(false)
      }
    }
    document.addEventListener("keydown", onKey)
    return () => document.removeEventListener("keydown", onKey)
  }, [open, onOpenChange])

  if (items.length === 0) return null

  const handleSelect = (id: string) => {
    onSelect(id)
    onOpenChange(false)
  }

  const onKeyDown = (event: React.KeyboardEvent<HTMLDivElement>) => {
    if (event.key === "ArrowDown") {
      event.preventDefault()
      setActive((i) => Math.min(i + 1, items.length - 1))
    } else if (event.key === "ArrowUp") {
      event.preventDefault()
      setActive((i) => Math.max(i - 1, 0))
    } else if (event.key === "Enter" || event.key === " ") {
      event.preventDefault()
      const it = items[active]
      if (it) handleSelect(it.id)
    }
  }

  return (
    <div className="subagent-panel" ref={rootRef}>
      <button
        type="button"
        ref={triggerRef}
        className={`chip subagent-trigger${runningCount > 0 ? " pulse" : ""}`}
        onClick={() => onOpenChange(!open)}
        aria-haspopup="dialog"
        aria-expanded={open}
        aria-label={`Subagents, ${items.length} total, ${runningCount} running`}
        title="Subagents"
      >
        <Users size={12} strokeWidth={1.8} />
        <span className="chip-label subagent-label">Subagents</span>
        <span className="subagent-count">{items.length}</span>
      </button>

      {open ? (
        <div
          ref={popRef}
          className="subagent-pop"
          role="dialog"
          aria-label="Subagents"
          tabIndex={-1}
          onKeyDown={onKeyDown}
        >
          <div className="subagent-list">
            {items.map((item, idx) => {
              const isCurrent = item.id === currentID
              const dotClass =
                item.running && item.status !== "retrying"
                  ? "success"
                  : item.status.toLowerCase().includes("retry")
                    ? "warn"
                    : "muted"
              return (
                <button
                  key={item.id}
                  type="button"
                  className={`subagent-row${isCurrent ? " current" : ""}${idx === active ? " active" : ""}`}
                  style={{ paddingLeft: `${8 + item.depth * 10}px` }}
                  onMouseEnter={() => setActive(idx)}
                  onClick={() => handleSelect(item.id)}
                >
                  <span className={`subagent-dot ${dotClass}`} aria-hidden="true" />
                  <span className="subagent-body">
                    <span className="subagent-top">
                      <span className="subagent-agent">{item.agent ?? "agent"}</span>
                      <span className="subagent-title">{item.title}</span>
                    </span>
                    <span className="subagent-meta">
                      <span className={`subagent-state ${dotClass}`}>{item.status}</span>
                      {item.model ? <span className="subagent-model">{item.model}</span> : null}
                      {item.updated ? (
                        <span className="subagent-time">{relativeTime(item.updated)}</span>
                      ) : null}
                    </span>
                  </span>
                </button>
              )
            })}
          </div>
        </div>
      ) : null}
    </div>
  )
}
