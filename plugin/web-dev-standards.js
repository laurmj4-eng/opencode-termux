// Default persona web engineering standards plugin.
//
// Scope: this plugin is registered only by persona/opencode.default.jsonc, so the
// hacker and mobile-application personas never load it. As a second guard it is
// also a hard no-op unless CYBERSTRIKE_PERSONA=default.
//
// Purpose: put the senior web-engineering quality bar in front of the web-lead
// boss and every Ops worker, independent of whether a skill happens to be loaded.
// It appends one compact block to the system prompt and never rewrites or removes
// anything the runtime already injected.

import { appendFileSync } from "fs";

const PERSONA = (process.env.CYBERSTRIKE_PERSONA || "").trim().toLowerCase();
const ACTIVE = PERSONA === "default";

const DEBUG = process.env.CYBERSTRIKE_RETRY_DEBUG;
const debug = (message) => {
  if (!DEBUG) return;
  try {
    appendFileSync("./.opencode/logs/oc-web-dev-standards.log", message + "\n");
  } catch {}
};

const MARKER = "[WEB-DEV-STANDARDS]";
const MAX_SESSIONS = 200;
const agentBySession = new Map();

function isWebAgent(agent) {
  const name = String(agent || "").trim().toLowerCase();
  if (!name) return false;
  if (name === "web-lead" || name === "build" || name === "plan") return true;
  return name.endsWith("-ops");
}

function remember(sessionID, agent) {
  if (!sessionID || !agent) return;
  agentBySession.set(String(sessionID), String(agent));
  while (agentBySession.size > MAX_SESSIONS) {
    const first = agentBySession.keys().next();
    if (first.done) break;
    agentBySession.delete(first.value);
  }
}

const STANDARDS = `${MARKER} Senior web engineering bar. Apply unless overridden.

Done: prove each behavior change with a command you ran (test/lint/typecheck/build/manual); report the exact command + raw result; leave the tree runnable (no placeholders, no ownerless TODOs).
Boundaries: validate external input with zod/valibot; typed errors = stable code + HTTP status + requestId (never 200 with {error:true}); server-side authn/authz per object; parameterized SQL only.
Data: multi-writes in a transaction (state isolation + deadlock retry); index every query path + EXPLAIN; paginate with a hard max (keyset for large/infinite); expand/contract migrations.
Frontend: semantic HTML, keyboard reachable + visible focus; loading/empty/error/success states; abort on unmount; Next.js Server Components default, "use client" smallest leaf; reserve image/embed space (no CLS), lazy below fold, eager LCP.
Perf/security: LCP<=2.5s, INP<=200ms, CLS<=0.1; CSP, HSTS, X-Content-Type-Options, Referrer-Policy, Permissions-Policy; HttpOnly+Secure+SameSite cookies; never log secrets/tokens/PII; allowlist outbound URLs.
Review: diff only, no drive-by refactors; every fix/branch ships a test; if a check cannot run, name the command and the exact blocker.`;

export default async function plugin() {
  if (!ACTIVE) return {};
  debug("web-dev-standards loaded");

  return {
    "chat.params": async (input) => {
      remember(input?.sessionID, input?.agent);
    },

    "chat.message": async (input) => {
      remember(input?.sessionID, input?.agent);
    },

    "experimental.chat.system.transform": async (input, output) => {
      if (!Array.isArray(output?.system)) return;
      const sessionID = input?.sessionID;
      const agent = agentBySession.get(String(sessionID)) || input?.agent;
      if (!isWebAgent(agent)) return;
      if (output.system.some((entry) => typeof entry === "string" && entry.includes(MARKER))) return;
      output.system.push(STANDARDS);
      debug(`standards injected for ${sessionID} (${agent})`);
    },
  };
}
