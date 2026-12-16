import { memo, useMemo, useState } from "react"
import { Check, Copy } from "lucide-react"
import DOMPurify from "dompurify"
import { marked } from "marked"
import type { FilePart, MessageEnvelope, Part, TextPart } from "../lib/types"
import { copyText, formatClock, formatCost, formatDuration, formatTokens } from "../lib/format"
import { colorizeSeverityHtml } from "../lib/severityHtml"
import { ReasoningBlock } from "./ReasoningBlock"
import { SeverityText } from "./SeverityText"
import { ToolCallCard } from "./ToolCallCard"

DOMPurify.addHook("afterSanitizeAttributes", (node) => {
  if (node.tagName === "A") {
    node.setAttribute("target", "_blank")
    node.setAttribute("rel", "noreferrer noopener")
  }
})

function renderMarkdown(text: string): string {
  const html = marked.parse(text, { async: false, gfm: true, breaks: false })
  return DOMPurify.sanitize(String(html))
}

function Markdown({ text }: { text: string }) {
  const html = useMemo(() => colorizeSeverityHtml(renderMarkdown(text)), [text])
  return <div className="md" dangerouslySetInnerHTML={{ __html: html }} />
}

interface MessageProps {
  message: MessageEnvelope
  streaming: boolean
  streamVersion: number
  streamingPartIDs: ReadonlySet<string>
  showReasoning: boolean
  autoCollapse: boolean
}

function MessageRow({
  message,
  streaming,
  streamingPartIDs,
  showReasoning,
  autoCollapse,
}: MessageProps) {
  const { info, parts } = message
  const [copied, setCopied] = useState(false)

  const textParts = parts.filter(
    (part): part is TextPart => part.type === "text" && !part.synthetic,
  )
  const bodyText = textParts.map((part) => part.text).join("\n\n").trim()

  const copy = async () => {
    if (!bodyText) return
    const ok = await copyText(bodyText)
    if (ok) {
      setCopied(true)
      window.setTimeout(() => setCopied(false), 1200)
    }
  }

  if (info.role === "user") {
    const fileParts = parts.filter((p): p is FilePart => p.type === "file")
    return (
      <article className="message user">
        <div className="user-meta">
          <span>you</span>
          <span aria-hidden="true">/</span>
          <span>{formatClock(info.time.created)}</span>
        </div>
        <div className="user-bubble">
          {bodyText || (fileParts.length === 0 ? "(empty message)" : "")}
        </div>
        {fileParts.length > 0 ? (
          <div className="user-attachments">
            {fileParts.map((part) =>
              part.mime.startsWith("image/") ? (
                <a
                  key={part.id}
                  href={part.url}
                  target="_blank"
                  rel="noreferrer noopener"
                  className="user-attach"
                >
                  <img src={part.url} alt={part.filename ?? "attachment"} />
                </a>
              ) : (
                <a
                  key={part.id}
                  href={part.url}
                  target="_blank"
                  rel="noreferrer noopener"
                  className="user-file"
                  download={part.filename ?? ""}
                >
                  {part.filename ?? part.mime}
                </a>
              ),
            )}
          </div>
        ) : null}
      </article>
    )
  }

  if (info.role === "system") return null

  const tokens = info.tokens
  const tokenTotal = tokens ? (tokens.input ?? 0) + (tokens.output ?? 0) : 0
  const reasoningTokens = tokens?.reasoning ?? 0
  const duration =
    info.time.completed !== undefined ? info.time.completed - info.time.created : undefined
  const errorLabel = info.error ? info.error.message ?? info.error.name ?? "unknown error" : null
  const showError = errorLabel !== null && !/aborted/i.test(errorLabel)

  return (
    <article className="message assistant" aria-busy={streaming || undefined}>
      <header className="msg-head">
        <span className={`agent-mark${streaming ? " busy" : ""}`} aria-hidden="true" />
        <span className="msg-who">{info.agent ?? "assistant"}</span>
        {info.providerID && info.modelID ? (
          <span className="msg-model">
            {info.providerID}/{info.modelID}
          </span>
        ) : null}
        <span className="msg-time">{formatClock(info.time.created)}</span>
        <span className="msg-actions">
          <button
            type="button"
            className="icon-btn"
            onClick={copy}
            aria-label="Copy assistant message"
            title="Copy message"
            disabled={!bodyText}
          >
            {copied ? (
              <Check size={13} strokeWidth={2} />
            ) : (
              <Copy size={13} strokeWidth={1.7} />
            )}
          </button>
        </span>
      </header>

      <div className="assistant-flow">
        {parts.map((part: Part) => {
          if (part.type === "reasoning") {
            if (!part.text.trim()) return null
            return (
              <ReasoningBlock
                key={part.id}
                part={part}
                text={part.text}
                show={showReasoning}
                streaming={streamingPartIDs.has(part.id)}
                autoCollapse={autoCollapse}
              />
            )
          }
          if (part.type === "tool") {
            return <ToolCallCard key={part.id} part={part} />
          }
          if (part.type === "step-start") {
            const step = parts.slice(0, parts.indexOf(part) + 1).filter((p) => p.type === "step-start").length
            return (
              <div className="step-rail" key={part.id}>
                step {step}
              </div>
            )
          }
          if (part.type === "text") {
            if (part.synthetic || !part.text.trim()) return null
            const lastText = textParts[textParts.length - 1]
            const isLastText = streaming && lastText !== undefined && part.id === lastText.id
            if (isLastText) {
              return (
                <div className="assistant-text stream-text" key={part.id}>
                  <SeverityText text={part.text} />
                  <span className="stream-caret" aria-hidden="true" />
                </div>
              )
            }
            return (
              <div className="assistant-text" key={part.id}>
                <Markdown text={part.text} />
              </div>
            )
          }
          return null
        })}

        {showError ? (
          <div className="notice error">
            <div className="notice-body">
              <div className="notice-title">Model error</div>
              <div className="notice-text">{errorLabel}</div>
            </div>
          </div>
        ) : null}

        {info.time.completed !== undefined || tokenTotal > 0 ? (
          <footer className="msg-foot">
            {tokenTotal > 0 ? <span>{formatTokens(tokenTotal)} tokens</span> : null}
            {reasoningTokens > 0 ? <span>{formatTokens(reasoningTokens)} thinking</span> : null}
            {info.cost ? <span className="cost">{formatCost(info.cost)}</span> : null}
            {info.finish ? <span>{info.finish}</span> : null}
            <span className="spacer" />
            {duration !== undefined ? <span>{formatDuration(duration)}</span> : null}
          </footer>
        ) : null}
      </div>
    </article>
  )
}

function sameMessage(prev: MessageProps, next: MessageProps): boolean {
  if (prev.streaming !== next.streaming) return false
  if (prev.showReasoning !== next.showReasoning) return false
  if (prev.autoCollapse !== next.autoCollapse) return false
  if (prev.message !== next.message) return false
  if (next.streaming && prev.streamVersion !== next.streamVersion) return false
  return true
}

export const Message = memo(MessageRow, sameMessage)
