// fleet-telemetry.js - P1.4 fleet telemetry V1 plugin hooks.
//
// Registered by persona/opencode.default.jsonc, persona/opencode.hacker.jsonc,
// and persona/opencode.vpn.jsonc via absolute repo path (same style as role-stamp.js).
// Hard no-op unless CYBERSTRIKE_PERSONA is `default`, `hacker`, or `vpn`.
//
// Emits canonical `telemetry.event` JSONL records to
//   ${FLEET_TELEMETRY_DIR:-piso-evidence/fleet}/telemetry.jsonl
// using a retryable lock file and UTF-8 appendFile. Every hook is wrapped so a
// telemetry failure can never throw into the OpenCode host. Secrets are redacted
// at the boundary and strings are capped at 200 chars.
//
// Hook surface confirmed against the installed opencode-ai binary (rg -a on
// opencode.exe): `event`, `tool.execute.before` and `tool.execute.after` are all
// real trigger names. Signatures observed in the binary:
//   tool.execute.before(input={tool,sessionID,callID}, output={args})
//   tool.execute.after(input={tool,sessionID,callID,args}, output={title,output,metadata,...})
//   event({event:{type,properties}})
// No gap to document: `after` is supported by this installed version.

import { appendFile, mkdir, open, stat, unlink } from "fs/promises";
import { join, resolve } from "path";

const ALLOWED_PERSONAS = new Set(["default", "hacker", "vpn"]);
const SECRET_KEY_RE = /(?:key|token|secret|password|authorization|cookie)/i;
const MAX_STRING = 200;
const MAX_DEPTH = 6;
const MAX_ARRAY = 50;
const MAX_ID_LEN = 120;
const LOCK_STALE_MS = 15_000;
const LOCK_TIMEOUT_MS = 2_000;

// Monotonic across the process and seeded from wall clock so suffixes do not
// collide after a restart. Still matches ^[A-Za-z0-9._:-]+$.
let seq = Date.now();
const starts = new Map();

function personaActive() {
  const persona = String(process.env.CYBERSTRIKE_PERSONA || "").trim().toLowerCase();
  return ALLOWED_PERSONAS.has(persona);
}

function telemetryDir() {
  if (process.env.FLEET_TELEMETRY_DIR) return resolve(process.env.FLEET_TELEMETRY_DIR);
  const repoRoot = process.env.CYBERSTRIKE_REPO_ROOT;
  return resolve(repoRoot ? join(repoRoot, "piso-evidence", "fleet") : "piso-evidence/fleet");
}

function sanitize(value) {
  return String(value ?? "")
    .replace(/[^A-Za-z0-9._:-]/g, "_")
    .slice(0, 40) || "unknown";
}

function makeEventId(session, hook) {
  seq += 1;
  const id = `telemetry-${sanitize(session)}-${sanitize(hook)}-${seq}`;
  return id.length > MAX_ID_LEN ? id.slice(0, MAX_ID_LEN) : id;
}

function redactValue(value, depth = 0) {
  if (value === null || value === undefined) return null;
  if (typeof value === "string") {
    return value.length > MAX_STRING ? value.slice(0, MAX_STRING) : value;
  }
  if (typeof value === "number" || typeof value === "boolean") return value;
  if (depth >= MAX_DEPTH) return "[TRUNCATED]";
  if (Array.isArray(value)) {
    return value.slice(0, MAX_ARRAY).map((item) => redactValue(item, depth + 1));
  }
  if (typeof value === "object") {
    const out = {};
    for (const [key, item] of Object.entries(value)) {
      out[key] = SECRET_KEY_RE.test(key) ? "[REDACTED]" : redactValue(item, depth + 1);
    }
    return out;
  }
  return String(value).slice(0, MAX_STRING);
}

function redactArgs(args) {
  if (args && typeof args === "object" && !Array.isArray(args)) return redactValue(args);
  return { _value: redactValue(args) };
}

const cap = (value) => String(value ?? "unknown").slice(0, MAX_STRING);

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function withLock(dir, fn) {
  const lockPath = join(dir, "telemetry.lock");
  const deadline = Date.now() + LOCK_TIMEOUT_MS;
  let acquired = false;
  while (Date.now() < deadline) {
    try {
      const handle = await open(lockPath, "wx");
      await handle.close();
      acquired = true;
      break;
    } catch (err) {
      if (err && err.code === "EEXIST") {
        try {
          const info = await stat(lockPath);
          if (Date.now() - info.mtimeMs > LOCK_STALE_MS) {
            await unlink(lockPath).catch(() => {});
            continue;
          }
        } catch {}
        await sleep(20);
        continue;
      }
      return false;
    }
  }
  if (!acquired) return false;
  try {
    await fn();
    return true;
  } finally {
    await unlink(lockPath).catch(() => {});
  }
}

async function emit(hook, sessionID, fields) {
  const record = {
    ts: new Date().toISOString(),
    event: "telemetry.event",
    event_id: makeEventId(sessionID, hook),
    data: {
      session_id: cap(sessionID),
      hook: cap(hook),
      tool: fields.tool == null ? null : cap(fields.tool),
      call_id: fields.call_id == null ? null : cap(fields.call_id),
      status: fields.status ?? "ok",
      duration_ms: Number(fields.duration_ms) || 0,
      args_redacted: redactArgs(fields.args),
    },
  };
  const dir = telemetryDir();
  await mkdir(dir, { recursive: true });
  const line = `${JSON.stringify(record)}\n`;
  await withLock(dir, () => appendFile(join(dir, "telemetry.jsonl"), line, "utf8"));
}

function rememberCall(callID) {
  const key = String(callID ?? "");
  if (!key) return;
  starts.set(key, Date.now());
  if (starts.size > 500) {
    const first = starts.keys().next();
    if (!first.done) starts.delete(first.value);
  }
}

function takeDuration(callID) {
  const key = String(callID ?? "");
  const started = starts.get(key);
  starts.delete(key);
  return started ? Math.max(0, Date.now() - started) : 0;
}

export default async function plugin() {
  if (!personaActive()) return {};

  return {
    event: async (eventData) => {
      try {
        const event = eventData?.event ?? eventData;
        if (event?.type !== "session.idle") return;
        const sessionID = event.properties?.sessionID ?? "unknown";
        await emit("event", sessionID, {
          tool: null,
          call_id: null,
          status: "idle",
          duration_ms: 0,
          args: {},
        });
      } catch {}
    },

    "tool.execute.before": async (input, output) => {
      try {
        const callID = input?.callID ?? null;
        rememberCall(callID);
        await emit("tool.execute.before", input?.sessionID ?? "unknown", {
          tool: input?.tool ?? null,
          call_id: callID,
          status: "before",
          duration_ms: 0,
          args: output?.args ?? {},
        });
      } catch {}
    },

    "tool.execute.after": async (input, output) => {
      try {
        const callID = input?.callID ?? null;
        const status = output?.metadata?.error ? "error" : "ok";
        await emit("tool.execute.after", input?.sessionID ?? "unknown", {
          tool: input?.tool ?? null,
          call_id: callID,
          status,
          duration_ms: takeDuration(callID),
          args: input?.args ?? {},
        });
      } catch {}
    },
  };
}

// Test/introspection helpers. opencode's loader iterates module exports and
// requires each to be a function; attaching properties to the default function
// keeps the module surface to one function (same pattern as hacker-orchestrator).
plugin.redactValue = redactValue;
plugin.sanitize = sanitize;
plugin.makeEventId = makeEventId;
plugin.personaActive = personaActive;
