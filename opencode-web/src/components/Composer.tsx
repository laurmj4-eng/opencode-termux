import { useEffect, useMemo, useRef, useState } from "react"
import { ArrowUp, Cpu, Plus, Square, X } from "lucide-react"
import type { AgentInfo, Attachment, CommandInfo } from "../lib/types"
import type { VariantOption } from "../lib/variants"
import { estimateTokens, truncate } from "../lib/format"
import { AgentPicker } from "./AgentPicker"
import { ReasoningPicker } from "./ReasoningPicker"

interface ComposerProps {
  value: string
  busy: boolean
  commands: CommandInfo[]
  modelLabel: string
  agents: AgentInfo[]
  agentKey: string | null
  reasoning: string | null
  reasoningOptions: VariantOption[]
  attachmentSupported: boolean
  onChange: (value: string) => void
  onSend: (text: string, attachments: Attachment[]) => void
  onAbort: () => void
  onAgentChange: (name: string) => void
  onReasoningChange: (value: string | null) => void
}

const ACCEPTED_IMAGE_TYPES = ["image/png", "image/jpeg", "image/gif", "image/webp"]
const MAX_ATTACHMENT_BYTES = 10 * 1024 * 1024
const MAX_ATTACHMENTS = 8
const ATTACHMENT_ERROR = "PNG/JPG/GIF/WebP up to 10 MB, max 8"

let attachmentSeq = 0

function nextAttachmentId(): string {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID()
  }
  attachmentSeq += 1
  return `attachment-${Date.now()}-${attachmentSeq}`
}

function isAcceptedImage(file: File): boolean {
  return ACCEPTED_IMAGE_TYPES.includes(file.type) && file.size <= MAX_ATTACHMENT_BYTES
}

function readAttachment(file: File): Promise<Attachment> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => {
      const result = reader.result
      if (typeof result !== "string") {
        reject(new Error("attachment read failed"))
        return
      }
      resolve({
        id: nextAttachmentId(),
        filename: file.name || "image",
        mime: file.type,
        dataUrl: result,
        size: file.size,
      })
    }
    reader.onerror = () => reject(reader.error ?? new Error("attachment read failed"))
    reader.readAsDataURL(file)
  })
}

function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`
  if (bytes < 1024 * 1024) return `${Math.round(bytes / 1024)} KB`
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`
}

export function Composer({
  value,
  busy,
  commands,
  modelLabel,
  agents,
  agentKey,
  reasoning,
  reasoningOptions,
  attachmentSupported,
  onChange,
  onSend,
  onAbort,
  onAgentChange,
  onReasoningChange,
}: ComposerProps) {
  const textRef = useRef<HTMLTextAreaElement>(null)
  const fileRef = useRef<HTMLInputElement>(null)
  const dragDepth = useRef(0)
  const attachmentsRef = useRef<Attachment[]>([])
  const [attachments, setAttachments] = useState<Attachment[]>([])
  const [attachError, setAttachError] = useState<string | null>(null)
  const [dragging, setDragging] = useState(false)
  const [menuIndex, setMenuIndex] = useState(0)
  const [dismissed, setDismissed] = useState(false)

  const query = value.startsWith("/") && !/\s/.test(value) ? value.slice(1).toLowerCase() : null

  const matches = useMemo(() => {
    if (query === null) return []
    return commands
      .filter(
        (c) =>
          c.name.toLowerCase().includes(query) ||
          (c.description ?? "").toLowerCase().includes(query),
      )
      .slice(0, 9)
  }, [commands, query])

  const menuOpen = !dismissed && matches.length > 0

  useEffect(() => {
    if (query === null) setDismissed(false)
  }, [query])

  useEffect(() => {
    setMenuIndex(0)
  }, [query])

  useEffect(() => {
    const el = textRef.current
    if (!el) return
    el.style.height = "auto"
    el.style.height = `${Math.min(el.scrollHeight, 220)}px`
  }, [value])

  useEffect(() => {
    if (!busy) return
    dragDepth.current = 0
    setDragging(false)
  }, [busy])

  const replaceAttachments = (next: Attachment[]) => {
    attachmentsRef.current = next
    setAttachments(next)
  }

  const addFiles = async (files: File[]) => {
    if (busy || files.length === 0) return
    const images = files.filter((file) => ACCEPTED_IMAGE_TYPES.includes(file.type))
    if (images.length === 0) {
      setAttachError(ATTACHMENT_ERROR)
      return
    }
    const sized = images.filter((file) => file.size <= MAX_ATTACHMENT_BYTES)
    const room = Math.max(MAX_ATTACHMENTS - attachmentsRef.current.length, 0)
    const accepted = sized.slice(0, room)
    if (sized.length !== images.length || accepted.length !== sized.length) {
      setAttachError(ATTACHMENT_ERROR)
    } else {
      setAttachError(null)
    }
    if (accepted.length === 0) return
    try {
      const created = await Promise.all(accepted.map((file) => readAttachment(file)))
      const roomNow = Math.max(MAX_ATTACHMENTS - attachmentsRef.current.length, 0)
      replaceAttachments([...attachmentsRef.current, ...created.slice(0, roomNow)])
    } catch {
      setAttachError(ATTACHMENT_ERROR)
    }
  }

  const removeAttachment = (id: string) => {
    replaceAttachments(attachmentsRef.current.filter((att) => att.id !== id))
    setAttachError(null)
  }

  const submit = () => {
    if (busy) return
    const text = value.trim()
    if (!text && attachments.length === 0) return
    onSend(text, attachments)
    replaceAttachments([])
    setAttachError(null)
  }

  const pickCommand = (name: string) => {
    setDismissed(true)
    onChange(`/${name} `)
    textRef.current?.focus()
  }

  return (
    <div className="composer-dock">
      <div className="composer-shell">
        {menuOpen ? (
          <div className="slash-menu" role="listbox" aria-label="Slash commands">
            <div className="slash-title">Commands</div>
            {matches.map((c, index) => (
              <button
                type="button"
                key={c.name}
                role="option"
                aria-selected={index === menuIndex}
                className={`slash-item${index === menuIndex ? " active" : ""}`}
                onMouseEnter={() => setMenuIndex(index)}
                onMouseDown={(event) => {
                  event.preventDefault()
                  pickCommand(c.name)
                }}
              >
                <span className="cmd">/{c.name}</span>
                <span className="desc">{truncate(c.description ?? c.source ?? "command", 72)}</span>
              </button>
            ))}
          </div>
        ) : null}

        <div
          className={`composer${dragging ? " dragging" : ""}`}
          onDragEnter={(event) => {
            if (busy) return
            const types = Array.from(event.dataTransfer?.types ?? [])
            if (!types.includes("Files")) return
            event.preventDefault()
            dragDepth.current += 1
            setDragging(true)
          }}
          onDragOver={(event) => {
            if (busy) return
            event.preventDefault()
            if (event.dataTransfer) event.dataTransfer.dropEffect = "copy"
            if (!dragging) setDragging(true)
          }}
          onDragLeave={(event) => {
            if (busy) return
            event.preventDefault()
            dragDepth.current = Math.max(dragDepth.current - 1, 0)
            if (dragDepth.current === 0) setDragging(false)
          }}
          onDrop={(event) => {
            if (busy) return
            event.preventDefault()
            dragDepth.current = 0
            setDragging(false)
            const dropped = Array.from(event.dataTransfer?.files ?? [])
            void addFiles(dropped)
          }}
        >
          {attachments.length > 0 ? (
            <div className="attach-tray" aria-label="Attached images">
              {attachments.map((att) => (
                <div className="attach-thumb" key={att.id}>
                  <img src={att.dataUrl} alt={att.filename} />
                  <button
                    type="button"
                    className="attach-remove"
                    onClick={() => removeAttachment(att.id)}
                    aria-label={`Remove ${att.filename}`}
                    title={`Remove ${att.filename}`}
                  >
                    <X size={11} strokeWidth={2.4} />
                  </button>
                  <span className="attach-meta" title={`${att.filename} · ${formatBytes(att.size)}`}>
                    <span className="attach-name">{att.filename}</span>
                    <span className="attach-size">{formatBytes(att.size)}</span>
                  </span>
                </div>
              ))}
            </div>
          ) : null}

          {attachError ? (
            <p className="attach-error" role="alert">
              {attachError}
            </p>
          ) : null}

          <textarea
            id="composer-input"
            ref={textRef}
            className="composer-input"
            value={value}
            rows={1}
            spellCheck={false}
            placeholder="Ask, plan, or type / for commands"
            aria-label="Message composer"
            onChange={(event) => onChange(event.target.value)}
            onPaste={(event) => {
              if (busy) return
              const clipboard = event.clipboardData
              if (!clipboard) return
              const direct = Array.from(clipboard.files ?? [])
              const images =
                direct.length > 0
                  ? direct.filter((file) => ACCEPTED_IMAGE_TYPES.includes(file.type))
                  : Array.from(clipboard.items ?? [])
                      .filter((item) => item.kind === "file" && item.type.startsWith("image/"))
                      .map((item) => item.getAsFile())
                      .filter(
                        (file): file is File =>
                          file !== null && ACCEPTED_IMAGE_TYPES.includes(file.type),
                      )
              if (images.length === 0) return
              event.preventDefault()
              void addFiles(images)
            }}
            onKeyDown={(event) => {
              if (menuOpen) {
                if (event.key === "ArrowDown") {
                  event.preventDefault()
                  setMenuIndex((i) => Math.min(i + 1, matches.length - 1))
                  return
                }
                if (event.key === "ArrowUp") {
                  event.preventDefault()
                  setMenuIndex((i) => Math.max(i - 1, 0))
                  return
                }
                if (event.key === "Enter" || event.key === "Tab") {
                  event.preventDefault()
                  const cmd = matches[menuIndex]
                  if (cmd) pickCommand(cmd.name)
                  return
                }
                if (event.key === "Escape") {
                  event.preventDefault()
                  setDismissed(true)
                  return
                }
              }
              if (event.key === "Enter" && !event.shiftKey) {
                event.preventDefault()
                submit()
              }
            }}
          />

          <input
            ref={fileRef}
            type="file"
            accept="image/png,image/jpeg,image/gif,image/webp"
            multiple
            hidden
            onChange={(event) => {
              const picked = Array.from(event.currentTarget.files ?? [])
              event.currentTarget.value = ""
              void addFiles(picked)
            }}
          />

          <div className="composer-bar">
            <button
              type="button"
              className="attach-btn"
              onClick={() => fileRef.current?.click()}
              disabled={busy}
              aria-label="Attach images"
              title="Attach images"
            >
              <Plus size={14} strokeWidth={2} />
            </button>
            <span className="chip" title={modelLabel}>
              <Cpu size={12} strokeWidth={1.8} />
              <span className="chip-label">{modelLabel}</span>
            </span>
            <ReasoningPicker
              options={reasoningOptions}
              value={reasoning}
              onChange={onReasoningChange}
              disabled={busy}
            />
            <AgentPicker agents={agents} value={agentKey} onChange={onAgentChange} disabled={busy} />

            <span className="composer-spacer" />

            {busy ? (
              <button type="button" className="stop-btn" onClick={onAbort} aria-label="Stop response">
                <Square size={12} strokeWidth={2.4} fill="currentColor" />
              </button>
            ) : (
              <button
                type="button"
                className="send-btn"
                onClick={submit}
                disabled={!value.trim() && attachments.length === 0}
                aria-label="Send message"
              >
                <ArrowUp size={16} strokeWidth={2.2} />
              </button>
            )}
          </div>
        </div>

        <div className="composer-hint">
          <span className="keys">
            <kbd>Enter</kbd>
            <span>send</span>
            <kbd>Shift</kbd>
            <kbd>Enter</kbd>
            <span>newline</span>
          </span>
          {attachmentSupported ? null : (
            <span className="attach-hint">Selected model reports no image input</span>
          )}
          <span className="context-meter">
            {value.trim() ? `~${estimateTokens(value)} tok` : `${commands.length} commands`}
          </span>
        </div>
      </div>
    </div>
  )
}
