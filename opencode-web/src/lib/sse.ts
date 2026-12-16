import { resolveBaseUrl } from "./api";
import type { StreamEnvelope } from "./types";

export type ConnectionState = "connecting" | "live" | "retrying" | "offline";

export interface EventStream {
  start(opts: { onEvent: (e: StreamEnvelope) => void; onStatus?: (s: ConnectionState) => void; directory?: string }): void;
  stop(): void;
}

const BASE_BACKOFF_MS = 600;
const MAX_BACKOFF_MS = 8000;
const LIVE_RESET_MS = 10000;

export function parseSseBuffer(buffer: string): { events: StreamEnvelope[]; rest: string } {
  const events: StreamEnvelope[] = [];
  const records = buffer.split(/\r\n\r\n|\n\n/);
  const rest = records.pop() ?? "";
  for (const record of records) {
    const dataLines: string[] = [];
    for (const line of record.split(/\r\n|\n|\r/)) {
      if (line.startsWith(":")) continue;
      if (line.startsWith("data:")) {
        let value = line.slice(5);
        if (value.startsWith(" ")) value = value.slice(1);
        dataLines.push(value);
      }
    }
    if (dataLines.length === 0) continue;
    const raw = dataLines.join("\n");
    try {
      events.push(JSON.parse(raw) as StreamEnvelope);
    } catch {
      // ignore malformed payloads
    }
  }
  return { events, rest };
}

export async function* readEventStream(body: ReadableStream<Uint8Array>): AsyncGenerator<StreamEnvelope> {
  const reader = body.getReader();
  const decoder = new TextDecoder("utf-8");
  let buffer = "";
  let done = false;
  try {
    while (!done) {
      const chunk = await reader.read();
      if (chunk.done) {
        buffer += decoder.decode();
        done = true;
      } else {
        buffer += decoder.decode(chunk.value, { stream: true });
      }
      const { events, rest } = parseSseBuffer(buffer);
      buffer = rest;
      for (const event of events) {
        yield event;
      }
      if (done) break;
    }
  } finally {
    try {
      await reader.cancel();
    } catch {
      /* reader already released */
    }
  }
}

export function createEventStream(baseUrl?: string): EventStream {
  let controller: AbortController | null = null;
  let timer: ReturnType<typeof setTimeout> | null = null;
  let stopped = false;
  let retryDelay = BASE_BACKOFF_MS;
  let liveSince: number | null = null;
  let current: { onEvent: (e: StreamEnvelope) => void; onStatus?: (s: ConnectionState) => void; directory?: string } | null = null;
  let generation = 0;

  function setStatus(state: ConnectionState): void {
    current?.onStatus?.(state);
  }

  function clearTimer(): void {
    if (timer !== null) {
      clearTimeout(timer);
      timer = null;
    }
  }

  function scheduleReconnect(): void {
    if (stopped) return;
    const delay = retryDelay;
    const jittered = Math.min(MAX_BACKOFF_MS, Math.max(BASE_BACKOFF_MS, delay * (0.8 + Math.random() * 0.4)));
    clearTimer();
    timer = setTimeout(() => {
      void connect(generation);
    }, jittered);
  }

  async function connect(gen: number): Promise<void> {
    if (stopped || !current) return;
    const base = baseUrl ?? resolveBaseUrl();
    const target = current.directory ? `${base}/event?directory=${encodeURIComponent(current.directory)}` : `${base}/event`;
    controller = new AbortController();
    try {
      const response = await fetch(target, {
        headers: { Accept: "text/event-stream" },
        cache: "no-store",
        redirect: "follow",
        signal: controller.signal,
      });
      if (!response.ok || !response.body) {
        controller.abort();
        setStatus("retrying");
        scheduleReconnect();
        return;
      }
      setStatus("live");
      liveSince = Date.now();
      for await (const event of readEventStream(response.body)) {
        if (stopped || gen !== generation) return;
        current.onEvent(event);
      }
    } catch {
      if (stopped || gen !== generation) return;
    }
    if (stopped || gen !== generation) return;
    const liveDuration = liveSince === null ? 0 : Date.now() - liveSince;
    retryDelay = liveDuration >= LIVE_RESET_MS ? BASE_BACKOFF_MS : Math.min(retryDelay * 2, MAX_BACKOFF_MS);
    setStatus("retrying");
    scheduleReconnect();
  }

  const stream: EventStream = {
    start(opts: { onEvent: (e: StreamEnvelope) => void; onStatus?: (s: ConnectionState) => void; directory?: string }): void {
      stopped = false;
      clearTimer();
      const gen = ++generation;
      controller?.abort();
      controller = null;
      current = opts;
      setStatus("connecting");
      void connect(gen);
    },
    stop(): void {
      stopped = true;
      clearTimer();
      controller?.abort();
      controller = null;
      setStatus("offline");
    },
  };

  return stream;
}