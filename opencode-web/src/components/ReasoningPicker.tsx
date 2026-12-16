import { useEffect, useId, useMemo, useRef, useState } from "react"
import type { ReactElement } from "react"
import { Check, ChevronDown, Gauge } from "lucide-react"
import type { VariantOption } from "../lib/variants"
import "./ReasoningPicker.css"

export interface ReasoningPickerProps {
  options: VariantOption[]
  value: string | null
  onChange: (value: string | null) => void
  disabled?: boolean
  className?: string
}

export function ReasoningPicker({
  options,
  value,
  onChange,
  disabled,
  className,
}: ReasoningPickerProps): ReactElement | null {
  const [open, setOpen] = useState(false)
  const [active, setActive] = useState(0)
  const rootRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)
  const listRef = useRef<HTMLDivElement>(null)
  const rawID = useId()
  const listID = `reasoning-${rawID.replace(/:/g, "")}`

  const selectedIndex = useMemo(
    () => options.findIndex((option) => option.value === value),
    [options, value],
  )
  const selected = selectedIndex >= 0 ? options[selectedIndex] : null

  const close = () => {
    setOpen(false)
    requestAnimationFrame(() => triggerRef.current?.focus())
  }

  useEffect(() => {
    if (!open) return
    setActive(selectedIndex >= 0 ? selectedIndex : 0)
    const focus = requestAnimationFrame(() => listRef.current?.focus())
    const onDown = (event: PointerEvent) => {
      if (rootRef.current && !rootRef.current.contains(event.target as Node)) close()
    }
    document.addEventListener("pointerdown", onDown)
    return () => {
      cancelAnimationFrame(focus)
      document.removeEventListener("pointerdown", onDown)
    }
  }, [open, selectedIndex])

  useEffect(() => {
    if (disabled && open) setOpen(false)
  }, [disabled, open])

  if (options.length <= 1) return null

  const label = selected?.label ?? "Default"
  const isSet = value !== null

  const pick = (next: string | null) => {
    onChange(next)
    close()
  }

  const move = (delta: number) => {
    setActive((current) => {
      const count = options.length
      return (current + delta + count) % count
    })
  }

  return (
    <div className={className ? `reasoning-picker ${className}` : "reasoning-picker"} ref={rootRef}>
      <button
        type="button"
        ref={triggerRef}
        className={`chip reasoning-trigger${isSet ? " set" : ""}`}
        onClick={() => {
          if (disabled) return
          setOpen((current) => !current)
        }}
        onKeyDown={(event) => {
          if (event.key === "ArrowDown" || event.key === "ArrowUp") {
            event.preventDefault()
            if (!open) setOpen(true)
          }
        }}
        aria-haspopup="listbox"
        aria-controls={listID}
        aria-expanded={open}
        aria-label={`Reasoning effort: ${label}`}
        disabled={disabled}
        title={`Reasoning effort: ${label}`}
      >
        <Gauge size={12} strokeWidth={1.8} />
        <span className="chip-label">{label}</span>
        <ChevronDown size={12} strokeWidth={1.8} />
      </button>

      {open ? (
        <div
          id={listID}
          ref={listRef}
          className="reasoning-pop"
          role="listbox"
          aria-label="Reasoning effort"
          aria-activedescendant={`${listID}-option-${active}`}
          tabIndex={-1}
          onKeyDown={(event) => {
            if (event.key === "ArrowDown") {
              event.preventDefault()
              move(1)
              return
            }
            if (event.key === "ArrowUp") {
              event.preventDefault()
              move(-1)
              return
            }
            if (event.key === "Enter" || event.key === " ") {
              event.preventDefault()
              const option = options[active]
              if (option) pick(option.value)
              return
            }
            if (event.key === "Escape") {
              event.preventDefault()
              close()
              return
            }
            if (event.key === "Tab") {
              close()
            }
          }}
        >
          {options.map((option, index) => {
            const isActive = option.value === value
            return (
              <button
                key={option.value ?? "__default__"}
                id={`${listID}-option-${index}`}
                type="button"
                role="option"
                aria-selected={isActive}
                tabIndex={-1}
                className={`reasoning-option${index === active ? " active" : ""}${
                  isActive ? " selected" : ""
                }${isActive && option.value !== null ? " accent" : ""}`}
                onMouseEnter={() => setActive(index)}
                onClick={() => pick(option.value)}
              >
                <span className="reasoning-option-label">{option.label}</span>
                {isActive ? <Check className="check" size={13} strokeWidth={2} /> : null}
              </button>
            )
          })}
        </div>
      ) : null}
    </div>
  )
}
