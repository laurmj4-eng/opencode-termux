import { useEffect, useMemo, useRef, useState } from "react"
import type { ReactElement } from "react"
import { ChevronDown, Search, TerminalSquare } from "lucide-react"
import type { AgentInfo } from "../lib/types"
import { personaLabel, personaOptions } from "../lib/agents"
import "./AgentPicker.css"

interface AgentPickerProps {
  agents: AgentInfo[]
  value: string | null
  onChange: (name: string) => void
  disabled?: boolean
}

export function AgentPicker({ agents, value, onChange, disabled }: AgentPickerProps): ReactElement {
  const [open, setOpen] = useState(false)
  const [query, setQuery] = useState("")
  const [active, setActive] = useState(0)
  const rootRef = useRef<HTMLDivElement>(null)
  const inputRef = useRef<HTMLInputElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)

  const close = () => {
    setOpen(false)
    requestAnimationFrame(() => triggerRef.current?.focus())
  }

  const options = useMemo(() => personaOptions(agents), [agents])

  const selected = useMemo(() => options.find((o: any) => o.name === value) ?? null, [options, value])

  const visible = useMemo(() => {
    if (!open) return []
    const q = query.trim().toLowerCase()
    const sorted = [...options]
    const filtered = q
      ? sorted.filter(
          (o: any) =>
            o.name.toLowerCase().includes(q) ||
            o.label.toLowerCase().includes(q) ||
            (o.description ?? "").toLowerCase().includes(q),
        )
      : sorted
    return filtered
  }, [options, query, open])

  useEffect(() => {
    if (!open) return
    setActive(0)
    setQuery("")
    const onDown = (event: PointerEvent) => {
      if (rootRef.current && !rootRef.current.contains(event.target as Node)) close()
    }
    document.addEventListener("pointerdown", onDown)
    const focus = requestAnimationFrame(() => inputRef.current?.focus())
    return () => {
      document.removeEventListener("pointerdown", onDown)
      cancelAnimationFrame(focus)
    }
  }, [open])

  useEffect(() => {
    if (active >= visible.length) setActive(Math.max(0, visible.length - 1))
  }, [active, visible.length])

  const pick = (name: string) => {
    onChange(name)
    close()
  }

  return (
    <div className="agent-picker" ref={rootRef}>
      <button
        type="button"
        ref={triggerRef}
        className="chip agent-trigger"
        onClick={() => {
          if (disabled) return
          setOpen((v) => !v)
        }}
        aria-haspopup="listbox"
        aria-expanded={open}
        disabled={disabled}
        title="Select agent persona"
      >
        <TerminalSquare size={12} strokeWidth={1.8} />
        <span className="chip-label">{selected?.label ?? personaLabel(value)}</span>
        <ChevronDown size={12} strokeWidth={1.8} />
      </button>

      {open ? (
        <div className="agent-pop" role="listbox" aria-label="Agent personas">
          <div className="agent-pop-head">
            <div className="search-box">
              <Search size={12} strokeWidth={1.8} />
              <input
                ref={inputRef}
                value={query}
                onChange={(event) => {
                  setQuery(event.target.value)
                  setActive(0)
                }}
                placeholder="Search personas"
                aria-label="Search agents"
                onKeyDown={(event) => {
                  if (event.key === "ArrowDown") {
                    event.preventDefault()
                    setActive((i) => Math.min(i + 1, visible.length - 1))
                  } else if (event.key === "ArrowUp") {
                    event.preventDefault()
                    setActive((i) => Math.max(i - 1, 0))
                  } else if (event.key === "Enter") {
                    event.preventDefault()
                    const o = visible[active]
                    if (o) pick(o.name)
                  } else if (event.key === "Escape") {
                    event.preventDefault()
                    close()
                  }
                }}
              />
            </div>
          </div>

          <div className="agent-list">
            {visible.length === 0 ? (
              <div className="side-empty">No persona matches this search.</div>
            ) : (
              visible.map((o: any, idx: number) => {
                const isActive = o.name === value
                return (
                  <button
                    key={o.name}
                    type="button"
                    role="option"
                    aria-selected={isActive}
                    className={`agent-option${idx === active ? " active" : ""}`}
                    onMouseEnter={() => setActive(idx)}
                    onClick={() => pick(o.name)}
                  >
                    <span className="agent-option-label">{o.label}</span>
                    <span className="agent-option-mode">primary</span>
                    <span className="agent-option-desc">{o.description ?? ""}</span>
                  </button>
                )
              })
            )}
          </div>
        </div>
      ) : null}
    </div>
  )
}
