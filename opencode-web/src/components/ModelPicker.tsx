import { useEffect, useMemo, useRef, useState } from "react"
import { Check, ChevronDown, Cpu, Search } from "lucide-react"
import type { ModelInfo } from "../lib/types"

interface ModelPickerProps {
  models: ModelInfo[]
  value: string | null
  onChange: (key: string) => void
}

function modelKey(m: ModelInfo): string {
  return `${m.providerID}/${m.id}`
}

function isFree(m: ModelInfo): boolean {
  return /free/i.test(m.id)
}

export function ModelPicker({ models, value, onChange }: ModelPickerProps) {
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

  const current = useMemo(() => models.find((m) => modelKey(m) === value), [models, value])

  const groups = useMemo(() => {
    if (!open) return []
    const q = query.trim().toLowerCase()
    const sorted = [...models].sort((a, b) => {
      const pa = a.providerID === "opencode" ? "" : a.providerID
      const pb = b.providerID === "opencode" ? "" : b.providerID
      if (pa !== pb) return pa.localeCompare(pb)
      return a.name.localeCompare(b.name)
    })
    const filtered = q
      ? sorted.filter(
          (m) =>
            m.name.toLowerCase().includes(q) ||
            m.id.toLowerCase().includes(q) ||
            m.providerID.toLowerCase().includes(q),
        )
      : sorted
    const map = new Map<string, ModelInfo[]>()
    for (const m of filtered) {
      const list = map.get(m.providerID)
      if (list) list.push(m)
      else map.set(m.providerID, [m])
    }
    const limit = q ? 12 : 6
    return Array.from(map.entries())
      .slice(0, q ? 40 : 6)
      .map(([providerID, list]) => [providerID, list.slice(0, limit)] as const)
  }, [models, query, open])

  const visible = useMemo(() => groups.flatMap(([, list]) => list), [groups])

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

  const pick = (m: ModelInfo) => {
    onChange(modelKey(m))
    close()
  }

  return (
    <div className="model-picker" ref={rootRef}>
      <button
        type="button"
        ref={triggerRef}
        className="model-trigger"
        onClick={() => setOpen((v) => !v)}
        aria-haspopup="listbox"
        aria-expanded={open}
        title={value ?? "Select model"}
      >
        <Cpu size={13} strokeWidth={1.7} />
        <span className="current">{current?.name ?? value ?? "Select model"}</span>
        <ChevronDown size={12} strokeWidth={1.8} />
      </button>

      {open ? (
        <div className="model-pop">
          <div className="model-pop-head">
            <div className="search-box">
              <Search size={12} strokeWidth={1.8} />
              <input
                ref={inputRef}
                value={query}
                onChange={(event) => {
                  setQuery(event.target.value)
                  setActive(0)
                }}
                placeholder="Search models"
                aria-label="Search models"
                onKeyDown={(event) => {
                  if (event.key === "ArrowDown") {
                    event.preventDefault()
                    setActive((i) => Math.min(i + 1, visible.length - 1))
                  } else if (event.key === "ArrowUp") {
                    event.preventDefault()
                    setActive((i) => Math.max(i - 1, 0))
                  } else if (event.key === "Enter") {
                    event.preventDefault()
                    const m = visible[active]
                    if (m) pick(m)
                  } else if (event.key === "Escape") {
                    event.preventDefault()
                    close()
                  }
                }}
              />
            </div>
          </div>

          <div className="model-list" role="listbox" aria-label="Models">
            {visible.length === 0 ? (
              <div className="side-empty">No model matches this search.</div>
            ) : (
              groups.map(([providerID, list]) => {
                const shown = list.slice(0, query.trim() ? 12 : 6)
                if (shown.length === 0) return null
                return (
                  <div key={providerID}>
                    <div className="model-group-label">{providerID}</div>
                    {shown.map((m) => {
                      const key = modelKey(m)
                      const isActive = key === value
                      const idx = visible.indexOf(m)
                      return (
                        <button
                          key={key}
                          type="button"
                          role="option"
                          aria-selected={isActive}
                          className={`model-option${idx === active ? " active" : ""}`}
                          onMouseEnter={() => setActive(idx)}
                          onClick={() => pick(m)}
                        >
                          <span className="name">{m.name}</span>
                          {isFree(m) ? <span className="free">free</span> : null}
                          {isActive ? <Check className="check" size={13} strokeWidth={2} /> : null}
                        </button>
                      )
                    })}
                  </div>
                )
              })
            )}
          </div>
        </div>
      ) : null}
    </div>
  )
}
