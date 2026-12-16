import { useState } from "react";
import { RefreshCw, Search } from "lucide-react";
import type { McpMap } from "../lib/types";
import "./McpPanel.css";

type ServerStatus = "connected" | "needs_auth" | "failed" | "disabled";

type McpServerView = {
  status?: string;
  error?: string;
  message?: string;
};

type ServerEntry = {
  name: string;
  status: ServerStatus;
  errorText: string;
};

const GROUP_ORDER: ReadonlyArray<{ key: ServerStatus; label: string }> = [
  { key: "connected", label: "Connected" },
  { key: "needs_auth", label: "Needs auth" },
  { key: "failed", label: "Failed" },
  { key: "disabled", label: "Disabled" },
];

function normalizeStatus(raw: string | undefined): ServerStatus {
  if (typeof raw !== "string" || raw.trim().length === 0) {
    return "disabled";
  }
  const value = raw.toLowerCase().replace(/[\s-]+/g, "_");
  if (value === "connected" || value === "ok" || value === "online" || value === "active") {
    return "connected";
  }
  if (
    value === "needs_auth" ||
    value === "needsauth" ||
    value === "auth" ||
    value === "unauthorized"
  ) {
    return "needs_auth";
  }
  if (value === "failed" || value === "error" || value === "disconnected") {
    return "failed";
  }
  return "disabled";
}

function readEntries(mcp: McpMap): ServerEntry[] {
  if (!mcp || typeof mcp !== "object") {
    return [];
  }
  const entries: ServerEntry[] = [];
  for (const [name, value] of Object.entries(mcp as Record<string, unknown>)) {
    const view: McpServerView =
      value && typeof value === "object" ? (value as McpServerView) : {};
    const status = normalizeStatus(view.status);
    const errorSource =
      typeof view.error === "string"
        ? view.error
        : typeof view.message === "string"
          ? view.message
          : "";
    entries.push({
      name,
      status,
      errorText: errorSource,
    });
  }
  entries.sort((a, b) => a.name.localeCompare(b.name));
  return entries;
}

function actionLabel(status: ServerStatus): string {
  if (status === "connected") {
    return "Disconnect";
  }
  if (status === "needs_auth") {
    return "Authorize";
  }
  return "Connect";
}

export function McpPanel(props: {
  mcp: McpMap;
  onToggle: (name: string, connect: boolean) => void;
  busy?: Record<string, boolean>;
  onRefresh?: () => void;
}) {
  const { mcp, onToggle, busy, onRefresh } = props;
  const [query, setQuery] = useState("");

  const entries = readEntries(mcp);
  const needle = query.trim().toLowerCase();
  const filtered =
    needle.length === 0
      ? entries
      : entries.filter((entry) => entry.name.toLowerCase().includes(needle));

  let connectedCount = 0;
  let failedCount = 0;
  for (const entry of entries) {
    if (entry.status === "connected") {
      connectedCount += 1;
    } else if (entry.status === "failed") {
      failedCount += 1;
    }
  }

  const groups = GROUP_ORDER.map((group) => ({
    ...group,
    servers: filtered.filter((entry) => entry.status === group.key),
  })).filter((group) => group.servers.length > 0);

  return (
    <section className="mcp" aria-label="MCP servers">
      <header className="mcp-header">
        <h2 className="mcp-title">MCP servers</h2>
        <span className="mcp-count" aria-live="polite">
          {connectedCount} up / {failedCount} failed
        </span>
        <button
          type="button"
          className="mcp-refresh"
          aria-label="Refresh MCP servers"
          disabled={!onRefresh}
          onClick={() => {
            if (onRefresh) {
              onRefresh();
            }
          }}
        >
          <RefreshCw size={14} aria-hidden="true" />
        </button>
      </header>
      <div className="mcp-search">
        <Search size={14} className="mcp-search-icon" aria-hidden="true" />
        <input
          type="text"
          className="mcp-search-input"
          value={query}
          placeholder="Filter servers"
          aria-label="Filter MCP servers by name"
          onChange={(event) => setQuery(event.target.value)}
        />
      </div>
      {entries.length === 0 ? (
        <div className="mcp-empty">
          <p className="mcp-empty-title">No MCP servers reported by the server.</p>
          <p className="mcp-empty-hint">Check the opencode config, then refresh.</p>
        </div>
      ) : groups.length === 0 ? (
        <div className="mcp-empty">
          <p className="mcp-empty-title">No servers match the current filter.</p>
        </div>
      ) : (
        <ul className="mcp-list">
          {groups.map((group) => (
            <li key={group.key} className="mcp-group">
              <p className="mcp-group-label">
                {group.label} ({group.servers.length})
              </p>
              <ul className="mcp-group-list">
                {group.servers.map((server) => {
                  const isBusy = busy ? busy[server.name] === true : false;
                  const connect = server.status !== "connected";
                  return (
                    <li
                      key={server.name}
                      className="mcp-row"
                      data-status={server.status}
                      data-busy={isBusy ? "true" : "false"}
                    >
                      <span
                        className="mcp-dot"
                        data-status={server.status}
                        data-busy={isBusy ? "true" : "false"}
                        aria-hidden="true"
                      />
                      <div className="mcp-info">
                        <span className="mcp-name">{server.name}</span>
                        {server.status === "failed" && server.errorText.length > 0 ? (
                          <span className="mcp-error" title={server.errorText}>
                            {server.errorText}
                          </span>
                        ) : null}
                      </div>
                      <button
                        type="button"
                        className="mcp-action"
                        disabled={isBusy}
                        aria-label={
                          (connect ? "Connect " : "Disconnect ") + server.name
                        }
                        onClick={() => onToggle(server.name, connect)}
                      >
                        {isBusy ? <span className="mcp-spinner" aria-hidden="true" /> : null}
                        <span>{actionLabel(server.status)}</span>
                      </button>
                    </li>
                  );
                })}
              </ul>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
