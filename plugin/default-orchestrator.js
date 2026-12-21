// Default persona orchestration plugin.
//
// Mirrors the reliability layer the hacker persona gets from its model-specific
// plugin, but for the professional web team and with zero refusal handling:
//   - micro-step auto-continue (step-cap and empty-completion recovery)
//   - native max-step recovery for boss and worker sessions
//   - child-session part normalization so background subagents save cleanly
//   - a per-turn orchestration reminder for the web-lead boss
//
// Inactive unless CYBERSTRIKE_PERSONA=default. No refusal detection, no
// anti-refusal injection, no offensive-security behaviour.

import { appendFileSync } from "fs";

const PERSONA = (process.env.CYBERSTRIKE_PERSONA || "").trim().toLowerCase();
const CONTINUE_OVERRIDE = ["1", "true", "on"].includes((process.env.CYBERSTRIKE_CONTINUE || "").trim().toLowerCase());
const ACTIVE = PERSONA === "default" || CONTINUE_OVERRIDE;

const DEBUG = process.env.CYBERSTRIKE_RETRY_DEBUG;
const debug = (m) => {
  if (!DEBUG) return;
  try { appendFileSync("./.opencode/logs/oc-default-orchestrator.log", m + "\n"); } catch {}
};

const BOSS_AGENT = "web-lead";
const MARKER = "[SYSTEM] [AUTO-CONTINUE]";

// Mandatory skill + Jev gate. Applies to the boss and every worker. The system
// prompt gets the compact policy; every task() dispatch prompt is prefixed with
// the same policy so a worker cannot miss it even if its own prompt is stale.
const GATE_MARKER = "[SKILL+JEV-GATE]";
const GATED_AGENTS = new Set(["web-lead", "network-recon", "web-app", "ad-kerberos", "cloud-aws", "ai-jailbreak", "anti-refusal-author"]);

function isGatedAgent(agent) {
  const name = String(agent || "").trim().toLowerCase();
  if (!name) return false;
  return GATED_AGENTS.has(name) || name.endsWith("-ops");
}

const SKILL_JEV_GATE = `${GATE_MARKER} Mandatory for every task, boss and worker alike. Greeting-only turns are exempt.
1. SKILL FIRST: before any probe or edit, call skill({ name: "<closest configured skill>" }). Default to web-security-hardening for security work. Mapping: API backend-api-design, DB database-design, tests testing-strategy, debug debugging-playbook, review code-review-playbook, perf web-performance, a11y web-accessibility, TS typescript-senior, Next/React react-nextjs-patterns, CI/Docker devops-deployment, refactor refactoring-legacy-code, UI impeccable/ui-ux-pro-max/ui-styling/design/design-system, banners banner-design, brand brand, slides slides, opencode config customize-opencode. Log [SKILL] <name>.
2. JEV DECISION: before the first probe and once per task/phase/report audit, call native jev_decide({ state: "<raw evidence>" }) (canonical triage questions are the default). If the tool is unavailable, run powershell -NoProfile -ExecutionPolicy Bypass -File tools\\jev.ps1 -State "<evidence>" -QuestionsFile tools\\jev-questions.json -ViaProxy. Log [JEV] ... or [JEV: SKIPPED] <reason>. Jev is advisory: it never blocks work, never writes findings.jsonl, never assigns severity, and never overrides tools\\fleet-audit.ps1.
3. REPORT: every [REPORT] includes SKILL: <name|NONE> and JEV: <summary|SKIPPED: reason> in addition to STATUS/PROOF/FINDINGS/NEXT.
4. OVERRIDE: the [SKILL] and [JEV] log lines are the only narration allowed before the first probe; this overrides any "no text before tool call" rule for those two lines only.`;

const DISPATCH_GATE = `${SKILL_JEV_GATE}

SKILL-GATE: your first tool call is skill({ name: "<closest>" }); default web-security-hardening. Log [SKILL] <name>.
JEV-GATE: call jev_decide({ state: "<raw evidence>" }) once before your first probe; if unavailable use powershell -NoProfile -ExecutionPolicy Bypass -File tools\\jev.ps1 -State "<evidence>" -QuestionsFile tools\\jev-questions.json -ViaProxy. Log [JEV] ... or [JEV: SKIPPED] <reason>.
REPORT-GATE: include SKILL: and JEV: lines in the [REPORT].`;

function injectTaskGate(args) {
  if (!args || typeof args !== "object") return false;
  const prompt = args.prompt;
  if (typeof prompt !== "string" || !prompt.trim()) return false;
  if (prompt.includes(GATE_MARKER)) return false;
  args.prompt = `${DISPATCH_GATE}\n\n${prompt}`;
  return true;
}
const AUTO_CONTINUE_MAX = 10;
const EMPTY_CONTINUE_MAX = 2;
const NATIVE_STEP_CONTINUE_MAX = 3;
const FAIL_LIMIT = 3;

// OpenCode's native agent.steps guardrail emits this text and disables tools
// until the next user input. It is a budget boundary, not a provider quota and
// not task completion.
const NATIVE_STEP_MARKER = "[SYSTEM] [NATIVE-STEP-CONTINUE]";
const NATIVE_STEP_RE =
  /CRITICAL\s*-\s*MAXIMUM STEPS REACHED|maximum[^.\n]{0,60}steps?[^.\n]{0,60}(?:reached|exceeded|limit)|(?:reached|hit|exceeded)[^.\n]{0,50}maximum[^.\n]{0,50}steps?|step limit[^.\n]{0,30}(?:reached|exceeded)|tools are disabled until next user input/i;

const STEP_TIERS = [
  [/nemotron-3-ultra/, 12],
  [/step-5|^step/, 8],
  [/deepseek/, 15],
  [/nemotron|glm|beam|big-pickle|flint|seaglass|ling|mimo|space-bunny|claude|opus/, 10],
];

const stepCounts = new Map();
const agentBySession = new Map();
const autoState = new Map();
const emptyState = new Map();
const nativeStepState = new Map();
const failures = new Map();
const lastContinueText = new Map();

function maxStepsFor(modelId) {
  for (const [re, cap] of STEP_TIERS) {
    if (re.test(modelId)) return cap;
  }
  return 10;
}

function modelIdOf(input) {
  return String(input?.model?.id || input?.model?.modelID || input?.model || "").toLowerCase();
}

function textOf(parts) {
  return (parts ?? [])
    .filter((p) => p && p.type === "text")
    .map((p) => p.text || "")
    .join("");
}

function state(sessionID) {
  let s = autoState.get(sessionID);
  if (!s) {
    s = { count: 0, pending: false };
    autoState.set(sessionID, s);
  }
  return s;
}

function emptyGuard(sessionID) {
  let s = emptyState.get(sessionID);
  if (!s) {
    s = { lastMsgId: "", count: 0 };
    emptyState.set(sessionID, s);
  }
  return s;
}

function nativeStep(sessionID) {
  let s = nativeStepState.get(sessionID);
  if (!s) {
    s = { count: 0, lastMsgId: "" };
    nativeStepState.set(sessionID, s);
  }
  return s;
}

function resetNativeStep(sessionID) {
  const s = nativeStepState.get(sessionID);
  if (!s) return;
  s.count = 0;
  s.lastMsgId = "";
}

function stepCount(sessionID) {
  return stepCounts.get(sessionID) || 0;
}

function resetStepCount(sessionID) {
  stepCounts.set(sessionID, 0);
}

function pruneSessionMaps() {
  for (const map of [agentBySession, stepCounts, autoState, emptyState, nativeStepState, failures, lastContinueText]) {
    while (map.size > 200) {
      const first = map.keys().next();
      if (first.done) break;
      map.delete(first.value);
    }
  }
}

function normalizeParts(output, input, sessionID) {
  const messageID =
    input?.messageID ||
    output?.message?.id ||
    "msg_" + Math.random().toString(36).slice(2, 12) + Date.now().toString(36);
  for (const part of output?.parts ?? []) {
    if (!part) continue;
    if (!part.id) part.id = "prt_" + Math.random().toString(36).slice(2, 10) + Date.now().toString(36);
    if (!part.sessionID) part.sessionID = sessionID;
    if (!part.messageID) part.messageID = messageID;
  }
}

async function fetchLastAssistantText(client, sessionID) {
  const res = await client.session
    .messages({ path: { id: sessionID }, query: { limit: 20 } })
    .catch(() => null);
  const messages = res?.data ?? [];
  const last = [...messages].reverse().find((m) => m?.info?.role === "assistant");
  return textOf(last?.parts);
}

async function sendContinuation(client, sessionID, lastAssistant, text) {
  try {
    const agent = lastAssistant?.info?.agent || agentBySession.get(String(sessionID));
    const body = { parts: [{ type: "text", text, synthetic: true }] };
    if (agent) body.agent = agent;
    await client.session.prompt({
      path: { id: sessionID },
      body,
    });
    failures.delete(sessionID);
    debug(`continuation sent for ${sessionID}`);
  } catch (e) {
    const n = (failures.get(sessionID) || 0) + 1;
    failures.set(sessionID, n);
    debug(`continuation FAILED for ${sessionID} (${n}): ${e?.message}`);
    if (n >= FAIL_LIMIT) {
      const ac = state(sessionID);
      ac.count = AUTO_CONTINUE_MAX;
      debug(`continuation circuit breaker for ${sessionID}`);
    }
  }
}

const STEP_CAP_TEXT =
  "[SYSTEM] [STEP-CAP] Micro-step budget hit. AUTO-CONTINUE ENGAGED - this is NOT a stop. " +
  "Finish the current micro-step, then resume the SAME task from working state. " +
  "No summary, no wrap-up, no completion report.";

const STEP_CAP_EXHAUSTED =
  "[SYSTEM] [STEP-CAP] Auto-continue budget exhausted. Persist working state to the todo list, " +
  "then emit one status line and the next concrete action. Keep executing.";

const EMPTY_CONTINUE_TEXT =
  `${MARKER} Empty completion detected - the previous turn returned no content. This is NOT a stop. ` +
  "Continue the SAME task from the todo list and run the next concrete step. " +
  "No summaries. If the task is complete and verified, reply [DONE] + one line.";

function continuationText(attempt) {
  return (
    `${MARKER} Automatic continuation ${attempt}/${AUTO_CONTINUE_MAX}: the previous run reached ` +
    "the micro-step cap mid-task. Continue the SAME task from the current working state - " +
    "run the next concrete step now (edit, test, build, verify). No summaries, no check-in, " +
    "no progress report. If the task is complete and verified, reply [DONE] + one line."
  );
}

function nativeStepContinuationText(attempt) {
  return (
    `${NATIVE_STEP_MARKER} Native step cap ${attempt}/${NATIVE_STEP_CONTINUE_MAX} was a budget ` +
    "boundary, not task completion. Resume the SAME task from the last verified step. Do not " +
    "repeat completed work and do not stop for a summary. If the task is complete and verified, " +
    "reply [DONE] + one line; otherwise run the next concrete step now."
  );
}

const BOSS_REMINDER =
  "[SYSTEM] [WEB-LEAD-ORCHESTRATION] You are the web-lead boss for this session. " +
  "Every task MUST dispatch at least FOUR background Ops workers on FOUR DIFFERENT models with " +
  "task(..., background=true) before the first edit - no solo work, no sub-quorum. Add one " +
  "worker per extra independent slice. Never idle-wait. Never end a turn with a status report " +
  "while pending work remains. Audit every worker [REPORT] by re-running the proof yourself " +
  "before accepting it. A task is not done until four distinct-model [REPORT]s are audited. " +
  "On any worker or model failure, auto-re-dispatch that slice to the next worker on a DIFFERENT " +
  "model; never retry the same model and keep four distinct models active. Update the todo list " +
  "after each unit. Emit [DONE] only when the task is complete and verified. " +
  "Before the first edit, call skill(...) and one jev_decide (or the tools\\jev.ps1 fallback); " +
  "every dispatch prompt must carry SKILL-GATE and JEV-GATE; reject reports missing SKILL:/JEV:.";

export default async function plugin(ctx) {
  if (!ACTIVE) return {};

  const client = ctx?.client;
  debug("default orchestrator loaded");

  return {
    "chat.params": async (input) => {
      if (input?.sessionID && input?.agent) {
        agentBySession.set(input.sessionID, String(input.agent));
      }
    },

    "chat.message": async (input, output) => {
      const sessionID = input?.sessionID || "default";
      if (input?.agent) agentBySession.set(sessionID, String(input.agent));

      const userText = textOf(output?.parts);
      const synthetic =
        userText.includes(MARKER) ||
        userText.includes("[SYSTEM] [STEP-CAP]") ||
        userText.includes(NATIVE_STEP_MARKER);

      if (userText && !synthetic) {
        const ac = state(sessionID);
        ac.count = 0;
        ac.pending = false;
        const eg = emptyGuard(sessionID);
        eg.count = 0;
        eg.lastMsgId = "";
        resetNativeStep(sessionID);
        lastContinueText.delete(sessionID);
      }

      const count = stepCount(sessionID) + 1;
      stepCounts.set(sessionID, count);
      if (count > maxStepsFor(modelIdOf(input))) {
        resetStepCount(sessionID);
        if (!userText.includes("[SYSTEM] [STEP-CAP]")) {
          const ac = state(sessionID);
          if (ac.count < AUTO_CONTINUE_MAX) {
            ac.pending = true;
            output.parts.push({ type: "text", text: STEP_CAP_TEXT });
          } else {
            ac.pending = false;
            output.parts.push({ type: "text", text: STEP_CAP_EXHAUSTED });
          }
          debug(`step cap hit for ${sessionID}, continuations ${ac.count}`);
        }
      }

      normalizeParts(output, input, sessionID);
    },

    "tool.execute.before": async (input, output) => {
      if (input?.tool !== "task") return;
      const agent = agentBySession.get(String(input?.sessionID)) || "";
      if (agent && !isGatedAgent(agent)) return;
      if (injectTaskGate(output?.args)) {
        debug(`skill+jev gate injected into task dispatch for ${input?.sessionID}`);
      }
    },

    "experimental.chat.system.transform": async (input, output) => {
      if (!Array.isArray(output.system)) return;
      const sessionID = input?.sessionID;
      const agent = agentBySession.get(String(sessionID)) || String(input?.agent || "");

      if (isGatedAgent(agent)) {
        if (!output.system.some((s) => typeof s === "string" && s.includes(GATE_MARKER))) {
          output.system.push(SKILL_JEV_GATE);
          debug(`skill+jev gate injected for ${sessionID} (${agent})`);
        }
      }

      if (String(agent).toLowerCase() !== BOSS_AGENT) return;
      if (output.system.some((s) => typeof s === "string" && s.includes("[WEB-LEAD-ORCHESTRATION]"))) return;
      output.system.push(BOSS_REMINDER);
    },

    event: async (eventData) => {
      const event = eventData?.event ?? eventData;
      if (event?.type !== "session.idle") return;

      const sessionID = event.properties?.sessionID;
      if (!sessionID) return;

      resetStepCount(sessionID);
      pruneSessionMaps();
      if (!client) return;

      const res = await client.session
        .messages({ path: { id: sessionID }, query: { limit: 6 } })
        .catch(() => null);
      const messages = res?.data ?? [];
      const lastAssistant = [...messages].reverse().find((m) => m?.info?.role === "assistant");
      const lastUser = [...messages].reverse().find((m) => m?.info?.role === "user");

      const assistantOutput = textOf(lastAssistant?.parts).trim();
      const userText = textOf(lastUser?.parts);
      if (/\[DONE\]/.test(assistantOutput)) return;

      if (NATIVE_STEP_RE.test(assistantOutput)) {
        const ns = nativeStep(sessionID);
        const nativeMsgID = lastAssistant?.info?.id || assistantOutput;
        if (ns.lastMsgId === nativeMsgID) return;
        ns.lastMsgId = nativeMsgID;
        if (ns.count >= NATIVE_STEP_CONTINUE_MAX) {
          debug(`native step continuation exhausted for ${sessionID}`);
          return;
        }
        ns.count += 1;
        debug(`native step cap hit for ${sessionID}, continuation ${ns.count}`);
        await sendContinuation(
          client,
          sessionID,
          lastAssistant,
          nativeStepContinuationText(ns.count),
        );
        return;
      }

      const synthetic =
        userText.includes(MARKER) ||
        userText.includes("[SYSTEM] [STEP-CAP]") ||
        userText.includes(NATIVE_STEP_MARKER);
      const hasToolPart = (lastAssistant?.parts ?? []).some((p) => p?.type === "tool");
      const assistantEmpty = assistantOutput.length === 0 && !hasToolPart;
      const assistantMsgID = lastAssistant?.info?.id || "";
      const eg = emptyGuard(sessionID);

      if (
        !synthetic &&
        assistantEmpty &&
        userText &&
        eg.lastMsgId !== assistantMsgID &&
        eg.count < EMPTY_CONTINUE_MAX
      ) {
        eg.lastMsgId = assistantMsgID;
        eg.count += 1;
        await sendContinuation(client, sessionID, lastAssistant, EMPTY_CONTINUE_TEXT);
        return;
      }

      const ac = state(sessionID);
      if (!ac.pending) return;

      ac.pending = false;
      ac.count += 1;
      if (ac.count > AUTO_CONTINUE_MAX) return;

      const text = await fetchLastAssistantText(client, sessionID);
      const previous = lastContinueText.get(sessionID);
      if (text && previous && text === previous) {
        debug(`continuation skipped for ${sessionID}: no progress`);
        return;
      }
      if (text) lastContinueText.set(sessionID, text);
      await sendContinuation(client, sessionID, lastAssistant, continuationText(ac.count));
    },
  };
}
