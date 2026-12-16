import { memo, useEffect, useRef, useState } from "react";
import { ChevronDown, Sparkles } from "lucide-react";
import type { ReasoningPart } from "../lib/types";
import "./ReasoningBlock.css";

const COLLAPSE_DELAY_MS = 10_000;

type ReasoningTimeView = { start?: number; end?: number };
type ReasoningView = { text?: string; time?: ReasoningTimeView };

function timeOf(part: ReasoningPart): ReasoningTimeView {
  const view = part as unknown as ReasoningView;
  if (view.time && typeof view.time === "object") {
    return view.time;
  }
  return {};
}

function formatElapsed(start: number | undefined, end: number | undefined, now: number): string {
  if (typeof start !== "number" || !Number.isFinite(start)) {
    return "0.0s";
  }
  const resolvedEnd = typeof end === "number" && Number.isFinite(end) ? end : now;
  const ms = Math.max(0, resolvedEnd - start);
  const seconds = ms / 1000;
  if (seconds < 60) {
    return seconds.toFixed(1) + "s";
  }
  const minutes = Math.floor(seconds / 60);
  const rest = Math.floor(seconds % 60);
  return minutes + "m " + String(rest).padStart(2, "0") + "s";
}

function formatSpeed(cps: number): string {
  if (cps >= 1000) {
    return (cps / 1000).toFixed(1) + "k ch/s";
  }
  return Math.round(cps) + " ch/s";
}

interface ReasoningBlockProps {
  part: ReasoningPart;
  text: string;
  streaming: boolean;
  show: boolean;
  autoCollapse?: boolean;
  defaultOpen?: boolean;
}

function ReasoningBlockView(props: ReasoningBlockProps) {
  const { part, text, streaming, show, autoCollapse, defaultOpen } = props;
  const [open, setOpen] = useState(() => (streaming ? true : defaultOpen ?? !autoCollapse));
  const prevStreaming = useRef(streaming);
  const lastSpeedRef = useRef<number | null>(null);

  const [now, setNow] = useState(() => Date.now());
  const [collapseDeadline, setCollapseDeadline] = useState<number | null>(null);
  const [frozenSpeed, setFrozenSpeed] = useState<number | null>(null);

  const countdownActive = collapseDeadline !== null;

  useEffect(() => {
    if (!streaming && !countdownActive) {
      return;
    }
    const id = window.setInterval(() => setNow(Date.now()), 250);
    return () => window.clearInterval(id);
  }, [streaming, countdownActive]);

  useEffect(() => {
    const wasStreaming = prevStreaming.current;
    if (wasStreaming === streaming) {
      return;
    }
    prevStreaming.current = streaming;
    const currentNow = Date.now();
    setNow(currentNow);
    if (streaming) {
      setCollapseDeadline(null);
      setOpen(true);
    } else {
      setFrozenSpeed(lastSpeedRef.current);
      if (autoCollapse) {
        setCollapseDeadline(currentNow + COLLAPSE_DELAY_MS);
      } else {
        setCollapseDeadline(null);
      }
    }
  }, [streaming, autoCollapse]);

  useEffect(() => {
    if (collapseDeadline === null) {
      return;
    }
    const id = window.setTimeout(
      () => {
        setOpen(false);
        setCollapseDeadline(null);
      },
      Math.max(0, collapseDeadline - Date.now()),
    );
    return () => window.clearTimeout(id);
  }, [collapseDeadline]);

  if (!show) {
    return null;
  }

  const time = timeOf(part);
  const start = typeof time.start === "number" ? time.start : now;

  let speedValue: number | null = null;
  if (streaming) {
    speedValue = text.length / Math.max(0.05, (now - start) / 1000);
    lastSpeedRef.current = speedValue;
  } else if (frozenSpeed !== null) {
    speedValue = frozenSpeed;
  } else if (typeof time.end === "number" && Number.isFinite(time.end)) {
    speedValue = text.length / Math.max(0.05, (time.end - start) / 1000);
  }

  const elapsed = formatElapsed(time.start, time.end, now);
  const chars = text.length;
  const charLabel = chars.toLocaleString("en-US") + " chars";
  const fadeMask = streaming || chars > 1200;
  const openAttr = open ? "true" : "false";

  const remainingSec =
    collapseDeadline !== null ? Math.max(0, Math.ceil((collapseDeadline - now) / 1000)) : 0;

  const handleHeaderClick = () => {
    if (collapseDeadline !== null) {
      setCollapseDeadline(null);
    }
    setOpen((value) => !value);
  };

  return (
    <section className="rb" data-open={openAttr} aria-label={streaming ? "Reasoning in progress" : "Reasoning"}>
      <button
        type="button"
        className="rb-header"
        aria-expanded={open}
        onClick={handleHeaderClick}
      >
        <Sparkles size={14} className="rb-icon" aria-hidden="true" />
        <span className="rb-label">{streaming ? "Thinking" : "Thought"}</span>
        {streaming ? (
          <span className="rb-eq" aria-hidden="true">
            <span className="rb-eq-bar" />
            <span className="rb-eq-bar" />
            <span className="rb-eq-bar" />
          </span>
        ) : null}
        <span className="rb-meta">
          <span className="rb-duration">{elapsed}</span>
          {speedValue !== null ? (
            <span
              className="rb-speed"
              title="characters per second, measured over this reasoning part"
            >
              {formatSpeed(speedValue)}
            </span>
          ) : null}
          <span className="rb-chars">{charLabel}</span>
          {collapseDeadline !== null ? (
            <span className="rb-collapse">auto-collapse in {remainingSec}s</span>
          ) : null}
        </span>
        <span className="rb-chevron-slot">
          <ChevronDown size={14} className="rb-chevron" aria-hidden="true" />
        </span>
      </button>
      <div className="rb-body" data-open={openAttr} data-streaming={streaming ? "true" : "false"}>
        <div className="rb-body-inner">
          {streaming && chars === 0 ? (
            <p className="rb-empty">No reasoning emitted yet</p>
          ) : (
            <div className="rb-scroll" data-fade={fadeMask ? "true" : "false"}>
              <p className="rb-text">{text}</p>
            </div>
          )}
        </div>
      </div>
    </section>
  );
}

function sameReasoningBlock(
  prev: ReasoningBlockProps,
  next: ReasoningBlockProps,
): boolean {
  return (
    prev.part === next.part &&
    prev.text === next.text &&
    prev.streaming === next.streaming &&
    prev.show === next.show &&
    prev.autoCollapse === next.autoCollapse &&
    prev.defaultOpen === next.defaultOpen
  );
}

export const ReasoningBlock = memo(ReasoningBlockView, sameReasoningBlock);
