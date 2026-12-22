// fleet-quorum-gate.js - deterministic 4-worker quorum for the default persona.
//
// Prompt-only orchestration rules are not enough: the web-lead boss has skipped
// the fleet and edited solo. This plugin blocks every mutating tool until the
// current real user turn has:
//   1. loaded a skill (skill tool),
//   2. attempted Jev (jev_decide or tools\jev.ps1),
//   3. dispatched at least four background task() workers on four distinct models.
//
// It also forces task(..., background=true), rejects duplicate models while the
// quorum is unmet, and rejects the boss agent/model as a worker.
//
// Active only for CYBERSTRIKE_PERSONA=default (or hacker if wired).
// Override: [SOLO]/[NO-DISPATCH] in the operator prompt, or
// CYBERSTRIKE_DISPATCH_GATE=off.
//
// Hook shapes confirmed against the installed opencode binary:
//   chat.params(input={sessionID,agent,...})
//   chat.message(input={sessionID,agent,...}, output={message,parts})
//   tool.execute.before(input={tool,sessionID,callID}, output={args})
//   experimental.chat.system.transform(input={sessionID,...}, output={system})

import { appendFileSync, mkdirSync } from "fs";
import { dirname, join, resolve } from "path";
import { fileURLToPath } from "url";

const PERSONA = (process.env.CYBERSTRIKE_PERSONA || "").trim().toLowerCase();
const GATE_SETTING = (process.env.CYBERSTRIKE_DISPATCH_GATE || "").trim().toLowerCase();
const GATE_OFF = ["off", "0", "false", "disable", "disabled"].includes(GATE_SETTING);
const ACTIVE = (PERSONA === "default" || PERSONA === "hacker") && !GATE_OFF;

const BOSSES = new Set(["web-lead", "hacker"]);
const BOSS_MODEL = "opencode/deepseek-v4.1-flash-free";
const REQUIRED = 4;
const REQUIRED_ENGAGEMENT = 4;
const REQUIRED_VERIFICATION = 2;
const GATE_MARKER = "[FLEET-QUORUM-GATE]";

const PLUGIN_ROOT = dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = resolve(PLUGIN_ROOT, "..");
const LOG_DIR = process.env.CYBERSTRIKE_GATE_LOG_DIR
  ? resolve(process.env.CYBERSTRIKE_GATE_LOG_DIR)
  : join(REPO_ROOT, ".opencode", "logs");
const LOG_FILE = join(LOG_DIR, "fleet-quorum-gate.jsonl");
const DEBUG = process.env.CYBERSTRIKE_RETRY_DEBUG;

// Keep this map in sync with persona/opencode.default.jsonc. Distinct-model
// quorum counts the model id, so workers sharing a model (web-app,
// iceman-ops) count only once.
const WORKER_MODELS = Object.freeze({
  "big-pickle-ops": "opencode/big-pickle",
  "hy4-flash-ops": "opencode/hy4-flash-free",
  "flint-v1-1-ops": "opencode/flint-v1.1-free",
  "mimo-v2-6-flash-ops": "opencode/mimo-v2.6-flash-free",
  "nemotron-3-5-super-vl-ops": "opencode/nemotron-3.5-super-vl-free",
  "nemotron-3-5-lightning-ops": "opencode/nemotron-3.5-lightning-free",
  "subq-savant-1-4-ops": "opencode/subq-savant-1.4-free",
  "iceman-ops": "opencode/iceman-free",
  "network-recon": "opencode/nemotron-3.5-lightning-free",
  "web-app": "opencode/iceman-free",
  "ad-kerberos": "opencode/seaglass-alpha-free",
  "cloud-aws": "opencode/big-pickle",
  "ai-jailbreak": "opencode/seaglass-alpha-free",
  "anti-refusal-author": "opencode/muse-ember-1.1-free",
  "muse-ember-1-1-ops": "opencode/muse-ember-1.1-free",
});

const TASK_RESULT_RE =
  /^\s*(?:\[SYSTEM\]\s*)?<task\b[^>]*\bstate\s*=\s*["'][^"']+["'][^>]*>[\s\S]*<\/task>/i;
const SOLO_RE =
  /\[(?:solo|no-dispatch)\]|\b(?:no dispatch|do not dispatch|don't dispatch|without workers|run solo|solo mode|solo run)\b|^\s*solo\s*$/i;
const GREETING_RE = /^\s*(hi|hello|hellow|hey|yo|test|ping|ready)\b[\s!.?]*$/i;
const QUORUM_RE = /\[QUORUM:(\d+)\]/i;
const VERIFICATION_RE =
  /^\s*(verify|verification|audit|review|check|confirm|validate|inspect|summarize|report|read|analyze|explain|patch|config|edit|refactor|implement|fix|write)\b/i;
const ENGAGEMENT_RE =
  /\b(exploit|attack|scan|recon|enumerate|fuzz|brute|crack|inject|shell|payload|target|host|domain|url|http|sqlmap|nmap|ffuf|nuclei|hydra|webshell|vuln|pwn|hack)\b/i;
const SYNTHETIC_MARKERS = [
  "[SYSTEM] [AUTO-CONTINUE]",
  "[SYSTEM] [STEP-CAP]",
  "[SYSTEM] [NATIVE-STEP-CONTINUE]",
  "[SYSTEM] [FLEET-QUORUM-GATE]",
];

const INFRA_SCRIPT_RE =
  /\b(fleet-(?:job|heartbeat|boss-report|preflight|models|progress-watchdog|fallback)|jev\.ps1)\b/i;
const READONLY_INFRA_RE =
  /\b(Get-Content|Get-ChildItem|Test-Path|Select-String|rg\b|git\s+(?:status|diff|log)|node\s+--check|node\s+tools[\\/](?:test|validate)-|npx\s+-y\s+json5|opencode\s+mcp\s+list|npm\s+test)\b/i;

const MUTATING_VERBS =
  /\b(Set-Content|Add-Content|Out-File|Tee-Object|New-Item|Remove-Item|Copy-Item|Move-Item|Rename-Item|mkdir|rmdir|rm\s|del\s|git\s+(?:add|commit|push|pull|checkout|reset|clean|merge|rebase|apply)|npm\s+(?:install|i|uninstall|update|publish)|pnpm\s+(?:add|install)|yarn\s+(?:add|install)|pip\s+install|sed\s+-i|perl\s+-pi|chmod|chown|touch\s|apply_patch)\b/i;

const sessions = new Map();
const agentBySession = new Map();

function ensureLogDir() {
  try {
    mkdirSync(LOG_DIR, { recursive: true });
  } catch {}
}

function logEvent(event) {
  try {
    ensureLogDir();
    appendFileSync(LOG_FILE, `${JSON.stringify({ ts: new Date().toISOString(), ...event })}\n`);
  } catch {}
}

function debug(message) {
  if (!DEBUG) return;
  try {
    ensureLogDir();
    appendFileSync(join(LOG_DIR, "fleet-quorum-gate.log"), `${new Date().toISOString()} ${message}\n`);
  } catch {}
}

function pruneMaps() {
  for (const map of [sessions, agentBySession]) {
    while (map.size > 200) {
      const first = map.keys().next();
      if (first.done) break;
      map.delete(first.value);
    }
  }
}

function textOf(parts) {
  return (parts ?? [])
    .filter((part) => part && part.type === "text")
    .map((part) => part.text || "")
    .join("");
}

function isTaskResultEnvelope(text) {
  return TASK_RESULT_RE.test(String(text || ""));
}

function isSyntheticMessage(output) {
  if (output?.message?.synthetic === true) return true;
  if (output?.message?.role && output.message.role !== "user") return true;
  return (output?.parts ?? []).some((part) => part?.synthetic === true);
}

function isBoss(agent) {
  return BOSSES.has(String(agent || "").trim().toLowerCase());
}

// Task-class quorum: an explicit [QUORUM:N] marker wins; solo/greeting is 0;
// a read-only verification/config prompt is 2; anything else is an engagement
// and keeps the full 4-worker saturation. Engagement keywords in a
// verification-looking prompt force the engagement class, so "check the login
// page for SQLi and exploit it" never downgrades the quorum.
function requiredFor(text) {
  const value = String(text || "");
  const marker = QUORUM_RE.exec(value);
  if (marker) {
    const n = Number.parseInt(marker[1], 10);
    return Number.isFinite(n) ? Math.max(0, Math.min(8, n)) : REQUIRED_ENGAGEMENT;
  }
  if (SOLO_RE.test(value) || GREETING_RE.test(value)) return 0;
  if (VERIFICATION_RE.test(value) && !ENGAGEMENT_RE.test(value)) return REQUIRED_VERIFICATION;
  return REQUIRED_ENGAGEMENT;
}

function stateFor(sessionID, agent) {
  let state = sessions.get(sessionID);
  if (!state) {
    state = {
      sessionID,
      agent: agent || "",
      epoch: 1,
      solo: false,
      required: REQUIRED_ENGAGEMENT,
      skillLoaded: false,
      jevAttempted: false,
      dispatches: [],
      lastUserText: "",
      lastUserMsgId: "",
      blocked: 0,
    };
    sessions.set(sessionID, state);
    pruneMaps();
  }
  if (agent) state.agent = agent;
  return state;
}

function distinctModels(state) {
  return new Set((state.dispatches || []).map((dispatch) => dispatch.model).filter(Boolean));
}

function gateError(message) {
  const error = new Error(message);
  error.__fleetQuorumGate = true;
  return error;
}

function splitSegments(text) {
  const value = String(text || "");
  const out = [];
  let current = "";
  let quote = "";
  for (let i = 0; i < value.length; i++) {
    const char = value[i];
    if (quote) {
      current += char;
      if (char === quote) quote = "";
      continue;
    }
    if (char === '"' || char === "'") {
      quote = char;
      current += char;
      continue;
    }
    if (char === ";" || char === "\n") {
      out.push(current.trim());
      current = "";
      continue;
    }
    if ((char === "&" && value[i + 1] === "&") || (char === "|" && value[i + 1] === "|")) {
      out.push(current.trim());
      current = "";
      i++;
      continue;
    }
    if (char === "&" || char === "|") {
      out.push(current.trim());
      current = "";
      continue;
    }
    current += char;
  }
  out.push(current.trim());
  return out.filter(Boolean);
}

function stripQuoted(text) {
  return String(text || "").replace(/"[^"]*"|'[^']*'/g, " ");
}

function isInfraCommand(command) {
  const segments = splitSegments(command);
  if (segments.length === 0) return false;
  return segments.every((segment) => {
    const stripped = stripQuoted(segment);
    if (INFRA_SCRIPT_RE.test(stripped)) return true;
    if (!READONLY_INFRA_RE.test(stripped)) return false;
    return !isMutatingCommand(segment);
  });
}

function isMutatingCommand(command) {
  const raw = String(command || "");
  const noStreams = raw
    .replace(/2>&1/gi, " ")
    .replace(/[12]?>\s*\$null/gi, " ")
    .replace(/>\s*\$null/gi, " ");
  if (MUTATING_VERBS.test(noStreams)) return true;

  const noQuotes = stripQuoted(noStreams);
  if (/(^|[^0-9])>\s*[^&\s]/.test(noQuotes)) return true;
  if (/>>/.test(noQuotes)) return true;
  if (/\btee\b/i.test(noQuotes)) return true;
  if (/\b(?:curl|wget)\b[^\n]*\s(?:-o|-O|--output)\b/i.test(noQuotes)) return true;
  return false;
}

function slug(value) {
  return (
    String(value || "")
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-+|-+$/g, "")
      .slice(0, 40) || "worker"
  );
}

function injectPreamble(prompt, state, worker) {
  if (typeof prompt !== "string" || !prompt.trim()) return prompt;
  const jobMatch = prompt.match(/\bJOB:\s*([A-Za-z0-9._-]+)/i);
  const jobId =
    (jobMatch && jobMatch[1]) || `quorum-${state.epoch}-${slug(worker)}-${state.dispatches.length + 1}`;
  const lines = [];
  if (!prompt.includes("[SKILL+JEV-GATE]")) {
    lines.push(
      "[SKILL+JEV-GATE] SKILL-GATE: first tool call skill({name:\"<closest>\"}); log [SKILL] <name>. " +
        "JEV-GATE: call jev_decide({state:\"<raw evidence>\"}) or run tools\\jev.ps1 -ViaProxy; log [JEV] ... . " +
        "REPORT-GATE: include SKILL: and JEV: in the [REPORT].",
    );
  }
  if (!/\bJOB:\s*\S+/i.test(prompt)) {
    lines.push(`JOB: ${jobId} - use this exact id in every heartbeat.`);
  }
  const repoRoot = process.env.CYBERSTRIKE_REPO_ROOT || "";
  if (repoRoot && !/REPO ROOT:/i.test(prompt)) {
    lines.push(`REPO ROOT: ${repoRoot} - prefix tools\\, piso-evidence\\, chmsu-evidence\\ paths with it when cwd differs.`);
  }
  if (!/fleet-heartbeat\.ps1/i.test(prompt)) {
    lines.push(
      `FLEET HEARTBEAT: powershell -NoProfile -ExecutionPolicy Bypass -File tools\\fleet-heartbeat.ps1 -TaskId ${jobId} -Event START|STEP|DONE ...`,
    );
  }
  if (!/\[REPORT\]/.test(prompt)) {
    lines.push(
      "REPORT-GATE: return a [REPORT] block with STATUS/PROOF/FINDINGS/PLAN-ID/PARENT-ID/UPSTREAM-ARTIFACTS/ACCEPTANCE/CONFIDENCE/SKILL/JEV/NEXT.",
    );
  }
  if (lines.length === 0) return prompt;
  return `${lines.join("\n")}\n\n${prompt}`;
}

function handleTask(state, args, sessionID) {
  if (!args || typeof args !== "object") return;

  const worker = String(args.subagent_type || args.agent || args.name || "").trim();
  if (isBoss(worker)) {
    throw gateError(`${GATE_MARKER} Cannot dispatch the boss agent "${worker}".`);
  }

  const model = WORKER_MODELS[worker] || "";
  if (model && model === BOSS_MODEL) {
    throw gateError(`${GATE_MARKER} Worker "${worker}" resolves to the reserved boss model.`);
  }

  args.background = true;
  if (!args.description) args.description = `Dispatch: ${worker || "worker"}`;

  const distinct = distinctModels(state);
  const required = state.required ?? REQUIRED_ENGAGEMENT;
  if (!state.solo && distinct.size < required) {
    if (!model) {
      throw gateError(
        `${GATE_MARKER} Unknown worker "${worker || "(missing)"}" - not in WORKER_MODELS. ` +
          "Use a configured worker so the quorum can count distinct models.",
      );
    }
    if (distinct.has(model)) {
      throw gateError(
        `${GATE_MARKER} Duplicate model "${model}" already in the active quorum. ` +
          "Pick a different worker/model; duplicates do not count toward the quorum.",
      );
    }
  }

  args.prompt = injectPreamble(args.prompt, state, worker);

  if (state.solo) {
    logEvent({ event: "dispatch-solo", sessionID, worker, model, epoch: state.epoch });
    return;
  }

  state.dispatches.push({ agent: worker, model, ts: Date.now() });
  logEvent({
    event: "dispatch",
    sessionID,
    worker,
    model,
    epoch: state.epoch,
    dispatch: state.dispatches.length,
    distinct: distinctModels(state).size,
  });
}

function enforceGate(state, tool, sessionID) {
  if (state.solo) return;

  const distinct = distinctModels(state);
  const required = state.required ?? REQUIRED_ENGAGEMENT;
  const missing = [];
  if (!state.skillLoaded) missing.push("skill not loaded");
  if (!state.jevAttempted) missing.push("Jev not attempted");
  if (distinct.size < required) missing.push(`quorum ${distinct.size}/${required} distinct models`);
  if (missing.length === 0) return;

  state.blocked += 1;
  const detail =
    (state.dispatches || [])
      .map((dispatch) => `${dispatch.agent || "?"}=${dispatch.model || "unknown"}`)
      .join(", ") || "none";
  const next = [];
  if (!state.skillLoaded) next.push('call skill({name:"<closest>"})');
  if (!state.jevAttempted) {
    next.push('call jev_decide({state:"<raw evidence>"}) or run tools\\jev.ps1 -ViaProxy');
  }
  if (distinct.size < required) {
    next.push(
      `dispatch ${required - distinct.size} more background task(..., background=true) worker(s) on distinct models`,
    );
  }

  const message =
    `${GATE_MARKER} Blocked ${tool}: ${missing.join("; ")}. ` +
    `turn=${state.epoch} skill=${state.skillLoaded ? "yes" : "no"} ` +
    `jev=${state.jevAttempted ? "yes" : "no"} dispatches=${state.dispatches.length} [${detail}]. ` +
    `Next: ${next.join("; ")}, then retry. ` +
    "Override: [SOLO] in the operator prompt or CYBERSTRIKE_DISPATCH_GATE=off.";

  logEvent({
    event: "block",
    sessionID,
    tool,
    epoch: state.epoch,
    missing,
    dispatches: state.dispatches.length,
    distinct: distinct.size,
    required,
  });
  throw gateError(message);
}

const plugin = async function plugin(ctx) {
  if (!ACTIVE) return {};
  debug("fleet quorum gate loaded");

  return {
    "chat.params": async (input) => {
      if (input?.sessionID && input?.agent) {
        agentBySession.set(String(input.sessionID), String(input.agent));
      }
    },

    "chat.message": async (input, output) => {
      try {
        const sessionID = input?.sessionID;
        if (!sessionID) return;
        if (input?.agent) agentBySession.set(String(sessionID), String(input.agent));
        const agent = agentBySession.get(String(sessionID)) || String(input?.agent || "");
        if (!isBoss(agent)) return;

        const text = textOf(output?.parts);
        if (!text) return;
        if (
          isSyntheticMessage(output) ||
          isTaskResultEnvelope(text) ||
          SYNTHETIC_MARKERS.some((marker) => text.includes(marker))
        ) {
          logEvent({
            event: "synthetic-ignore",
            sessionID,
            agent,
            role: output?.message?.role || null,
            text: text.slice(0, 200),
          });
          return;
        }

        const state = stateFor(String(sessionID), agent);
        const messageID = String(output?.message?.id || input?.messageID || "");
        if (messageID && state.lastUserMsgId === messageID) return;

        state.epoch += 1;
        state.lastUserText = text;
        state.lastUserMsgId = messageID;
        state.required = requiredFor(text);
        state.solo = state.required === 0;
        state.skillLoaded = false;
        state.jevAttempted = false;
        state.dispatches = [];
        state.blocked = 0;

        logEvent({
          event: "turn-reset",
          sessionID,
          agent,
          epoch: state.epoch,
          solo: state.solo,
          text: text.slice(0, 200),
        });
      } catch (error) {
        debug(`chat.message error: ${error?.message}`);
      }
    },

    "tool.execute.before": async (input, output) => {
      try {
        const sessionID = input?.sessionID;
        if (!sessionID) return;
        const agent = agentBySession.get(String(sessionID)) || String(input?.agent || "");
        if (!isBoss(agent)) return;

        const state = stateFor(String(sessionID), agent);
        const tool = String(input?.tool || "");

        if (tool === "skill") {
          state.skillLoaded = true;
          logEvent({ event: "skill", sessionID, epoch: state.epoch });
          return;
        }

        if (tool === "jev_decide") {
          state.jevAttempted = true;
          logEvent({ event: "jev", sessionID, epoch: state.epoch });
          return;
        }

        if (tool === "task") {
          handleTask(state, output?.args, sessionID);
          return;
        }

        if (tool === "bash" || tool === "shell") {
          const command = String(output?.args?.command || output?.args?.cmd || "");
          if (/jev\.ps1/i.test(command)) {
            state.jevAttempted = true;
            logEvent({ event: "jev-fallback", sessionID, epoch: state.epoch });
            return;
          }
          if (isInfraCommand(command)) return;
          if (isMutatingCommand(command)) enforceGate(state, tool, sessionID);
          return;
        }

        if (tool === "edit" || tool === "write" || tool === "patch") {
          enforceGate(state, tool, sessionID);
        }
      } catch (error) {
        if (error?.__fleetQuorumGate) throw error;
        debug(`tool.execute.before error: ${error?.message}`);
      }
    },

    "experimental.chat.system.transform": async (input, output) => {
      try {
        if (!Array.isArray(output?.system)) return;
        const sessionID = input?.sessionID;
        if (!sessionID) return;
        const agent = agentBySession.get(String(sessionID)) || String(input?.agent || "");
        if (!isBoss(agent)) return;

        const state = stateFor(String(sessionID), agent);
        const distinct = distinctModels(state).size;
        const required = state.required ?? REQUIRED_ENGAGEMENT;
        const status =
          `${GATE_MARKER} skill=${state.skillLoaded ? "yes" : "no"} ` +
          `jev=${state.jevAttempted ? "yes" : "no"} ` +
          `dispatches=${state.dispatches.length} distinct=${distinct}/${required}` +
          `${state.solo ? " solo=yes" : ""}. ` +
          `Mutating tools are blocked until skill + Jev + ${required} background workers on ` +
          `${required} distinct models (2 = verification/config, 4 = engagement). ` +
          "task() is forced to background=true; duplicate models " +
          "are rejected while the quorum is unmet. Override: [SOLO], [QUORUM:N], or CYBERSTRIKE_DISPATCH_GATE=off.";

        const kept = output.system.filter(
          (entry) => !(typeof entry === "string" && entry.includes(GATE_MARKER)),
        );
        output.system.length = 0;
        output.system.push(...kept, status);
      } catch (error) {
        debug(`system.transform error: ${error?.message}`);
      }
    },
  };
};

plugin.WORKER_MODELS = WORKER_MODELS;
plugin.REQUIRED = REQUIRED;
plugin.requiredFor = requiredFor;
plugin.GATE_MARKER = GATE_MARKER;
plugin._reset = () => {
  sessions.clear();
  agentBySession.clear();
};

export default plugin;
