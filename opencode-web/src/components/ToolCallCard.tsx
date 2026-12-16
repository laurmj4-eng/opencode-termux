import { memo, useEffect, useRef, useState } from "react";
import type { LucideIcon } from "lucide-react";
import {
  Check,
  ChevronDown,
  Copy,
  FileText,
  FolderSearch,
  Globe,
  PencilLine,
  Search,
  SquareTerminal,
  Users,
  Wrench,
  X,
} from "lucide-react";
import type { ToolPart } from "../lib/types";
import "./ToolCallCard.css";

type ToolStatus = "pending" | "running" | "completed" | "error";

type ToolTimeView = { start?: number; end?: number };

type ToolStateView = {
  status?: string;
  title?: string;
  input?: unknown;
  output?: string;
  error?: string;
  time?: ToolTimeView;
};

const TOOL_ICONS: Record<string, LucideIcon> = {
  Bash: SquareTerminal,
  Read: FileText,
  Write: PencilLine,
  Edit: PencilLine,
  Grep: Search,
  Glob: FolderSearch,
  Task: Users,
  WebFetch: Globe,
  WebSearch: Search,
};

const STATUS_LABELS: Record<ToolStatus, string> = {
  pending: "Pending",
  running: "Running",
  completed: "Completed",
  error: "Error",
};

const MAX_DISPLAY = 20000;

function stateOf(part: ToolPart): ToolStateView {
  const state = (part as unknown as { state?: unknown }).state;
  if (state && typeof state === "object") {
    return state as ToolStateView;
  }
  return {};
}

function normalizeStatus(raw: string | undefined): ToolStatus {
  if (raw === "pending" || raw === "completed" || raw === "error") {
    return raw;
  }
  return "running";
}

function oneLine(value: string, max: number): string {
  const collapsed = value.replace(/\s+/g, " ").trim();
  if (collapsed.length <= max) {
    return collapsed;
  }
  return collapsed.slice(0, max - 3) + "...";
}

function deriveSummary(state: ToolStateView, toolName: string): string {
  if (typeof state.title === "string" && state.title.trim().length > 0) {
    return oneLine(state.title, 120);
  }
  const input = state.input;
  if (input && typeof input === "object") {
    const record = input as Record<string, unknown>;
    const keys = ["command", "filePath", "path", "pattern", "description"];
    for (const key of keys) {
      const value = record[key];
      if (typeof value === "string" && value.trim().length > 0) {
        return oneLine(value, 120);
      }
    }
  }
  return toolName;
}

function formatElapsed(time: ToolTimeView | undefined, now: number): string | null {
  if (!time || typeof time.start !== "number" || !Number.isFinite(time.start)) {
    return null;
  }
  const end = typeof time.end === "number" && Number.isFinite(time.end) ? time.end : now;
  const ms = Math.max(0, end - time.start);
  const seconds = ms / 1000;
  if (seconds < 60) {
    return seconds.toFixed(1) + "s";
  }
  const minutes = Math.floor(seconds / 60);
  const rest = Math.floor(seconds % 60);
  return minutes + "m " + String(rest).padStart(2, "0") + "s";
}

function stringifyInput(input: unknown): string {
  if (input === undefined) {
    return "";
  }
  try {
    const text = JSON.stringify(input, null, 2);
    if (typeof text === "string") {
      return text.length > MAX_DISPLAY ? text.slice(0, MAX_DISPLAY) + "\ninput truncated" : text;
    }
  } catch {
    return String(input);
  }
  return "";
}

function truncateOutput(output: string): string {
  if (output.length <= MAX_DISPLAY) {
    return output;
  }
  return output.slice(0, MAX_DISPLAY) + "\noutput truncated";
}

function StatusGlyph(props: { status: ToolStatus }) {
  const { status } = props;
  if (status === "running") {
    return <span className="tc-spinner" aria-hidden="true" />;
  }
  if (status === "completed") {
    return <Check size={12} aria-hidden="true" />;
  }
  if (status === "error") {
    return <X size={12} aria-hidden="true" />;
  }
  return <span className="tc-dot" aria-hidden="true" />;
}

interface ToolCallCardProps {
  part: ToolPart;
  defaultOpen?: boolean;
}

function ToolCallCardView(props: ToolCallCardProps) {
  const { part, defaultOpen } = props;
  const [open, setOpen] = useState(defaultOpen ?? false);
  const [copiedId, setCopiedId] = useState<"input" | "output" | null>(null);
  const copyTimer = useRef<number | null>(null);

  useEffect(() => {
    return () => {
      if (copyTimer.current !== null) {
        window.clearTimeout(copyTimer.current);
      }
    };
  }, []);

  const state = stateOf(part);
  const status = normalizeStatus(state.status);
  const toolName = typeof part.tool === "string" && part.tool.length > 0 ? part.tool : "Tool";
  const Icon = TOOL_ICONS[toolName] ?? Wrench;
  const summary = deriveSummary(state, toolName);
  const inputText = stringifyInput(state.input);
  const errorMessage = typeof state.error === "string" ? state.error : "";
  const rawOutput = typeof state.output === "string" ? state.output : "";
  const outputIsError = status === "error" && errorMessage.length > 0;
  const outputSource = outputIsError ? errorMessage : rawOutput;
  const outputText = truncateOutput(outputSource);
  const elapsed = formatElapsed(state.time, Date.now());
  const openAttr = open ? "true" : "false";

  async function copyText(id: "input" | "output", raw: string): Promise<void> {
    if (raw.length === 0) {
      return;
    }
    try {
      await navigator.clipboard.writeText(raw);
      setCopiedId(id);
      if (copyTimer.current !== null) {
        window.clearTimeout(copyTimer.current);
      }
      copyTimer.current = window.setTimeout(() => {
        setCopiedId(null);
        copyTimer.current = null;
      }, 1200);
    } catch {
      setCopiedId(null);
    }
  }

  return (
    <section className="tc" data-status={status} data-open={openAttr} aria-label={"Tool call: " + toolName}>
      <button
        type="button"
        className="tc-row"
        aria-expanded={open}
        onClick={() => setOpen((value) => !value)}
      >
        <Icon size={14} className="tc-tool-icon" aria-hidden="true" />
        <span className="tc-tool-name">{toolName}</span>
        <span className="tc-summary">{summary}</span>
        <span className="tc-status" role="img" aria-label={STATUS_LABELS[status]}>
          <StatusGlyph status={status} />
        </span>
        {elapsed ? <span className="tc-elapsed">{elapsed}</span> : null}
        <ChevronDown size={14} className="tc-chevron" aria-hidden="true" />
      </button>
      {open ? (
        <div className="tc-panel">
          <div className="tc-block">
            <div className="tc-block-header">
              <span className="tc-block-title">Input</span>
              <button
                type="button"
                className="tc-copy"
                aria-label="Copy input"
                disabled={inputText.length === 0}
                onClick={() => void copyText("input", state.input === undefined ? "" : JSON.stringify(state.input, null, 2) ?? "")}
              >
                {copiedId === "input" ? (
                  <Check size={12} aria-hidden="true" />
                ) : (
                  <Copy size={12} aria-hidden="true" />
                )}
                <span>{copiedId === "input" ? "Copied" : "Copy"}</span>
              </button>
            </div>
            <pre className="tc-pre tc-pre-input">{inputText}</pre>
          </div>
          <div className="tc-block">
            <div className="tc-block-header">
              <span className="tc-block-title">{outputIsError ? "Error" : "Output"}</span>
              <button
                type="button"
                className="tc-copy"
                aria-label={outputIsError ? "Copy error" : "Copy output"}
                disabled={outputSource.length === 0}
                onClick={() => void copyText("output", outputSource)}
              >
                {copiedId === "output" ? (
                  <Check size={12} aria-hidden="true" />
                ) : (
                  <Copy size={12} aria-hidden="true" />
                )}
                <span>{copiedId === "output" ? "Copied" : "Copy"}</span>
              </button>
            </div>
            <pre
              className={
                "tc-pre tc-pre-output" + (outputIsError || status === "error" ? " tc-pre-danger" : "")
              }
            >
              {outputText}
            </pre>
          </div>
        </div>
      ) : null}
    </section>
  );
}

export const ToolCallCard = memo(ToolCallCardView);
