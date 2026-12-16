import { Bug, Gauge, Rocket } from "lucide-react";
import type { AgentInfo, CommandInfo, SessionInfo } from "../lib/types";
import "./StartScreen.css";

const STARTERS = [
  {
    id: "trace-bug",
    label: "Trace a bug",
    desc: "Find the root cause and land a minimal fix.",
    prompt:
      "Reproduce the bug in this workspace, find the root cause, and fix it with a minimal patch. Run the relevant tests.",
    icon: Bug,
  },
  {
    id: "ship-feature",
    label: "Ship a feature",
    desc: "Plan, build, and verify the next change.",
    prompt:
      "Implement the next feature described in AGENTS.md or TODO.md. Plan first, then build and verify it.",
    icon: Rocket,
  },
  {
    id: "audit-performance",
    label: "Audit performance",
    desc: "Profile the slow paths, then fix them.",
    prompt:
      "Profile this web app, find the slowest interactions, and apply fixes. Report the before and after.",
    icon: Gauge,
  },
];

export function StartScreen(props: {
  onPickPrompt: (text: string) => void;
  onPickSession: (id: string) => void;
  commands: CommandInfo[];
  agents: AgentInfo[];
  recent: SessionInfo[];
  agent?: string;
}) {
  const { onPickPrompt, onPickSession, commands, agents, recent, agent } = props;
  const sessions = recent.slice(0, 4);

  return (
    <div className="start-screen">
      <div className="ss-layout">
        <div className="ss-main">
          <h1 className="ss-heading">What are we building?</h1>
          <p className="ss-sub">
            This workspace is connected to your local opencode server. Pick a start or type below.
          </p>
          <div className="ss-starters">
            {STARTERS.map((item) => {
              const Icon = item.icon;
              return (
                <button
                  key={item.id}
                  type="button"
                  className="ss-starter"
                  onClick={() => onPickPrompt(item.prompt)}
                >
                  <Icon className="ss-starter-icon" aria-hidden="true" />
                  <span className="ss-starter-body">
                    <span className="ss-starter-label">{item.label}</span>
                    <span className="ss-starter-desc">{item.desc}</span>
                  </span>
                </button>
              );
            })}
          </div>
          <section className="ss-recent" aria-label="Recent sessions">
            {sessions.length === 0 ? (
              <p className="ss-empty">No sessions yet.</p>
            ) : (
              <ul className="ss-session-list">
                {sessions.map((session) => (
                  <li key={session.id}>
                    <button
                      type="button"
                      className="ss-session"
                      onClick={() => onPickSession(session.id)}
                      title={session.title}
                    >
                      <span className="ss-session-title">
                        {session.title || "Untitled session"}
                      </span>
                      <span className="ss-session-meta">
                        {session.agent ? (
                          <span className="ss-chip">{session.agent}</span>
                        ) : null}
                        <span className="ss-time">
                          {new Date(session.time.updated).toLocaleDateString()}
                        </span>
                      </span>
                    </button>
                  </li>
                ))}
              </ul>
            )}
          </section>
        </div>
        <aside className="ss-side" aria-label="Connection status">
          <div className="ss-connected">
            <h2 className="ss-section-title">Connected</h2>
            <dl className="ss-facts">
              <div className="ss-fact">
                <dt>Agent</dt>
                <dd>{agent ?? "default"}</dd>
              </div>
              <div className="ss-fact">
                <dt>Slash commands</dt>
                <dd style={{ fontVariantNumeric: "tabular-nums" }}>
                  {commands.length}
                </dd>
              </div>
              <div className="ss-fact">
                <dt>Agents</dt>
                <dd style={{ fontVariantNumeric: "tabular-nums" }}>
                  {agents.length}
                </dd>
              </div>
            </dl>
          </div>
        </aside>
      </div>
    </div>
  );
}