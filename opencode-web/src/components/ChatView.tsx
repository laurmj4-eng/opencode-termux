import { memo, useEffect, useMemo, useRef, useState } from "react"
import { ArrowDown, ShieldAlert } from "lucide-react"
import type { ChatSnapshot } from "../lib/store"
import type { AgentInfo, Attachment, MessageEnvelope, SessionInfo } from "../lib/types"
import type { VariantOption } from "../lib/variants"
import { Message } from "./Message"
import { Composer } from "./Composer"
import { StartScreen } from "./StartScreen"
import { SubagentBanner } from "./SubagentBanner"

interface ChatViewProps {
  snapshot: ChatSnapshot
  draft: string
  modelKey: string | null
  agents: AgentInfo[]
  agentKey: string | null
  reasoning: string | null
  reasoningOptions: VariantOption[]
  onAgentChange: (name: string) => void
  onReasoningChange: (value: string | null) => void
  onDraft: (value: string) => void
  onSend: (text: string, attachments: Attachment[]) => void
  onAbort: () => void
  onSelectSession: (id: string) => void
  onReplyPermission: (id: string, response: "once" | "always" | "reject") => void
  onDismissError: () => void
}

interface MessageListProps {
  messages: MessageEnvelope[]
  streamingMessageID: string | null
  streamingPartIDs: string[]
  streamVersion: number
  showReasoning: boolean
  autoCollapse: boolean
}

const EMPTY_IDS: ReadonlySet<string> = new Set<string>()

const MessageList = memo(function MessageList({
  messages,
  streamingMessageID,
  streamingPartIDs,
  streamVersion,
  showReasoning,
  autoCollapse,
}: MessageListProps) {
  const streamingIDs = useMemo(() => new Set(streamingPartIDs), [streamingPartIDs])

  return (
    <>
      {messages.map((message) => {
        const messageStreaming =
          streamingMessageID === message.info.id ||
          message.parts.some((part) => streamingIDs.has(part.id))
        return (
          <Message
            key={message.info.id}
            message={message}
            streaming={messageStreaming}
            streamVersion={messageStreaming ? streamVersion : 0}
            streamingPartIDs={messageStreaming ? streamingIDs : EMPTY_IDS}
            showReasoning={showReasoning}
            autoCollapse={autoCollapse}
          />
        )
      })}
    </>
  )
})

export function ChatView({
  snapshot,
  draft,
  modelKey,
  agents,
  agentKey,
  reasoning,
  reasoningOptions,
  onAgentChange,
  onReasoningChange,
  onDraft,
  onSend,
  onAbort,
  onSelectSession,
  onReplyPermission,
  onDismissError,
}: ChatViewProps) {
  const scrollRef = useRef<HTMLDivElement>(null)
  const stickRef = useRef(true)
  const [showJump, setShowJump] = useState(false)

  const session: SessionInfo | null =
    snapshot.sessions.find((s) => s.id === snapshot.sessionID) ?? null
  const parentSession = session?.parentID
    ? snapshot.sessions.find((s) => s.id === session.parentID) ?? null
    : null
  const viewingSubagent = Boolean(session?.parentID)

  useEffect(() => {
    const el = scrollRef.current
    if (!el) return
    const onScroll = () => {
      const distance = el.scrollHeight - el.scrollTop - el.clientHeight
      const near = distance < 140
      stickRef.current = near
      setShowJump(!near && snapshot.messages.length > 0)
    }
    el.addEventListener("scroll", onScroll, { passive: true })
    return () => el.removeEventListener("scroll", onScroll)
  }, [snapshot.messages.length])

  useEffect(() => {
    if (!stickRef.current) return
    const el = scrollRef.current
    if (!el) return
    el.scrollTop = el.scrollHeight
  }, [snapshot.version])

  useEffect(() => {
    stickRef.current = true
    setShowJump(false)
    const raf = requestAnimationFrame(() => {
      const el = scrollRef.current
      if (el) el.scrollTop = el.scrollHeight
    })
    return () => cancelAnimationFrame(raf)
  }, [snapshot.sessionID])

  const jump = () => {
    const el = scrollRef.current
    if (!el) return
    el.scrollTop = el.scrollHeight
    stickRef.current = true
    setShowJump(false)
  }

  const busy = snapshot.status !== "idle"
  const hasMessages = snapshot.messages.length > 0
  const modelLabel = modelKey ? modelKey.replace("/", " / ") : snapshot.models[0]?.name ?? "model"
  const selectedModel = modelKey
    ? snapshot.models.find((model) => `${model.providerID}/${model.id}` === modelKey) ?? null
    : null
  const attachmentSupported = selectedModel?.capabilities?.attachment !== false

  return (
    <section className="chat-column" aria-label="Conversation">
      {session?.parentID ? (
        <SubagentBanner
          title={session.title}
          agent={session.agent}
          parentTitle={parentSession?.title ?? "parent session"}
          onBack={() => onSelectSession(session.parentID!)}
        />
      ) : null}

      <div className="chat-scroll" ref={scrollRef}>
        <div className="chat-inner">
          {!snapshot.ready ? (
            <div className="boot">
              <span className="boot-row">
                <span className="spinner" aria-hidden="true" />
                Connecting to workspace
              </span>
            </div>
          ) : hasMessages ? (
            <>
              <MessageList
                messages={snapshot.messages}
                streamingMessageID={snapshot.streamingMessageID}
                streamingPartIDs={snapshot.streamingPartIDs}
                streamVersion={snapshot.version}
                showReasoning={snapshot.ui.showReasoning}
                autoCollapse={snapshot.ui.autoCollapseReasoning}
              />

              {snapshot.status === "retry" ? (
                <div className="notice warn">
                  <div className="notice-body">
                    <div className="notice-title">Retrying model request</div>
                    <div className="notice-text">
                      The provider rejected the last attempt. The request will be retried
                      automatically.
                    </div>
                  </div>
                </div>
              ) : null}

              {snapshot.permissions.map((permission) => (
                <div className="notice warn" key={permission.id}>
                  <ShieldAlert size={15} strokeWidth={1.7} style={{ flex: "0 0 auto", marginTop: 1 }} />
                  <div className="notice-body">
                    <div className="notice-title">Permission required: {permission.permission}</div>
                    <div className="notice-text">
                      {permission.patterns?.length
                        ? permission.patterns.join(", ")
                        : "The agent is waiting for approval to continue."}
                    </div>
                    {permission.tool?.callID ? (
                      <span className="permission-pattern">call {permission.tool.callID}</span>
                    ) : null}
                  </div>
                  <div className="notice-actions">
                    <button
                      type="button"
                      className="btn ghost"
                      onClick={() => onReplyPermission(permission.id, "reject")}
                    >
                      Reject
                    </button>
                    <button
                      type="button"
                      className="btn"
                      onClick={() => onReplyPermission(permission.id, "always")}
                    >
                      Always
                    </button>
                    <button
                      type="button"
                      className="btn signal"
                      onClick={() => onReplyPermission(permission.id, "once")}
                    >
                      Allow once
                    </button>
                  </div>
                </div>
              ))}

            </>
          ) : viewingSubagent ? (
            <div className="subagent-empty">Waiting for subagent output</div>
          ) : (
            <div className="start-wrap">
              <StartScreen
                onPickPrompt={(text) => onDraft(text)}
                onPickSession={onSelectSession}
                commands={snapshot.commands}
                agents={snapshot.agents}
                recent={snapshot.sessions.filter((s) => !s.parentID).slice(0, 4)}
                agent={session?.agent}
              />
            </div>
          )}

          {snapshot.error ? (
            <div className="notice error" role="alert">
              <div className="notice-body">
                <div className="notice-title">Request failed</div>
                <div className="notice-text">{snapshot.error}</div>
              </div>
              <div className="notice-actions">
                <button type="button" className="btn ghost" onClick={onDismissError}>
                  Dismiss
                </button>
              </div>
            </div>
          ) : null}
        </div>
      </div>

      {showJump ? (
        <button type="button" className="scroll-bottom" onClick={jump} aria-label="Scroll to latest">
          <ArrowDown size={14} strokeWidth={1.9} />
        </button>
      ) : null}

      {viewingSubagent ? (
        <div className="subagent-readonly">
          Subagent transcript is read-only. Return to the parent to continue.
        </div>
      ) : (
        <Composer
          value={draft}
          busy={busy}
          commands={snapshot.commands}
          modelLabel={modelLabel}
          agents={agents}
          agentKey={agentKey}
          reasoning={reasoning}
          reasoningOptions={reasoningOptions}
          attachmentSupported={attachmentSupported}
          onAgentChange={onAgentChange}
          onReasoningChange={onReasoningChange}
          onChange={onDraft}
          onSend={onSend}
          onAbort={onAbort}
        />
      )}
    </section>
  )
}
