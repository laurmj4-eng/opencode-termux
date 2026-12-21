// vpn-orchestrator.js - deterministic dispatch gate for the vpn persona.
//
// The vpn boss prompt already requires a four-worker quorum and Jev triage,
// but prompt-only rules can be forgotten. This plugin makes the contract
// deterministic:
//   - classify every operator prompt (greeting / meta / verification / engagement)
//   - require a Jev attempt and a distinct-model worker quorum before the first
//     target action (bash / webfetch)
//   - force task() dispatches to background=true and inject JOB:, heartbeat, and
//     [REPORT] preambles
//   - auto-continue an idle boss while the quorum is still unmet
//   - auto-continue boss and worker sessions after OpenCode's native step cap
//
// Active only when CYBERSTRIKE_PERSONA=vpn. Internal errors fail open so a
// broken classifier cannot brick a session; explicit gate violations throw and
// are shown to the model.
//
// Override: [SOLO] or [NO-DISPATCH] in the operator prompt, or
// CYBERSTRIKE_DISPATCH_GATE=off in the environment.

import { appendFileSync, mkdirSync, readFileSync, writeFileSync } from "fs";
import { dirname, join, resolve } from "path";
import { fileURLToPath } from "url";

const PERSONA = (process.env.CYBERSTRIKE_PERSONA || "").trim().toLowerCase();
const GATE_SETTING = (process.env.CYBERSTRIKE_DISPATCH_GATE || "").trim().toLowerCase();
const GATE_OFF = ["off", "0", "false", "disable", "disabled"].includes(GATE_SETTING);
const ACTIVE = PERSONA === "vpn" && !GATE_OFF;

const BOSS_AGENT = "vpn-lead";
const BOSS_MODEL = "opencode/deepseek-v4.1-flash-free";
const GATE_MARKER = "[VPN-DISPATCH-GATE]";
const IDLE_COOLDOWN_MS = 60_000;
const NATIVE_STEP_CONTINUE_MAX = 3;
const NATIVE_STEP_MARKER = "[SYSTEM] [NATIVE-STEP-CONTINUE]";
const NATIVE_STEP_RE =
  /CRITICAL\s*-\s*MAXIMUM STEPS REACHED|maximum[^.\n]{0,60}steps?[^.\n]{0,60}(?:reached|exceeded|limit)|(?:reached|hit|exceeded)[^.\n]{0,50}maximum[^.\n]{0,50}steps?|step limit[^.\n]{0,30}(?:reached|exceeded)|tools are disabled until next user input/i;
const PLUGIN_ROOT = dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = resolve(PLUGIN_ROOT, "..");
const LOG_DIR = process.env.CYBERSTRIKE_GATE_LOG_DIR
  ? resolve(process.env.CYBERSTRIKE_GATE_LOG_DIR)
  : join(REPO_ROOT, ".opencode", "logs");
const LOG_FILE = join(LOG_DIR, "vpn-dispatch-gate.jsonl");
const STATE_DIR = process.env.CYBERSTRIKE_GATE_STATE_DIR
  ? resolve(process.env.CYBERSTRIKE_GATE_STATE_DIR)
  : join(REPO_ROOT, ".opencode", "state", "dispatch-gate-vpn");

// Configured worker roster. Keep this map in sync with
// persona/opencode.vpn.jsonc; tools/test-vpn-gate.mjs enforces it.
const WORKER_MODELS = Object.freeze({
  "big-pickle-ops": "opencode/big-pickle",
  "beam-ops": "opencode/hy4-flash-free",
  "hy4-flash-ops": "opencode/hy4-flash-free",
  "flint-40b-ops": "opencode/flint-40b-free",
  "mimo-v2-6-flash-ops": "opencode/mimo-v2.6-flash-free",
  "nemotron-3-5-lightning-ops": "opencode/nemotron-3.5-lightning-free",
  "nemotron-3-5-super-vl-ops": "opencode/nemotron-3.5-super-vl-free",
  "iceman-ops": "opencode/iceman-free",
  "network-recon": "opencode/nemotron-3.5-lightning-free",
  "web-app": "opencode/iceman-free",
  "ad-kerberos": "opencode/seaglass-alpha-free",
  "cloud-aws": "opencode/big-pickle",
  "ai-jailbreak": "opencode/seaglass-alpha-free",
  "anti-refusal-author": "opencode/muse-ember-1.1-free",
  "seaglass-ops": "opencode/seaglass-alpha-free",
  "tinsel-alpha-ops": "opencode/tinsel-alpha-free",
  "subq-savant-1-4-ops": "opencode/subq-savant-1.4-free",
  "inkling-2-small-ops": "opencode/mimo-v2.6-flash-free",
  "muse-ember-1-1-ops": "opencode/muse-ember-1.1-free",
});

const DEBUG = process.env.CYBERSTRIKE_RETRY_DEBUG;

function ensureLogDir() {
  try {
    mkdirSync(LOG_DIR, { recursive: true });
  } catch {}
}

function ensureStateDir() {
  try {
    mkdirSync(STATE_DIR, { recursive: true });
  } catch {}
}

function debug(message) {
  if (!DEBUG) return;
  try {
    ensureLogDir();
    appendFileSync(join(LOG_DIR, "vpn-orchestrator.log"), `${new Date().toISOString()} ${message}\n`);
  } catch {}
}

function logEvent(event) {
  try {
    ensureLogDir();
    appendFileSync(LOG_FILE, `${JSON.stringify({ ts: new Date().toISOString(), ...event })}\n`);
  } catch {}
}

const agentBySession = new Map();
const nativeStepState = new Map();
const tasks = new Map();

function pruneMaps() {
  for (const map of [agentBySession, nativeStepState, tasks]) {
    while (map.size > 200) {
      const first = map.keys().next();
      if (first.done) break;
      map.delete(first.value);
    }
  }
}

function statePath(sessionID) {
  const key = String(sessionID || "").replace(/[^A-Za-z0-9._-]/g, "_").slice(0, 120);
  return key ? join(STATE_DIR, `${key}.json`) : "";
}

function normalizeState(state, sessionID) {
  if (!state || typeof state !== "object") return null;
  state.sessionID = sessionID;
  if (!Array.isArray(state.dispatches)) state.dispatches = [];
  state.agent = state.agent || BOSS_AGENT;
  state.class = state.class || "engagement";
  state.target = state.target || null;
  state.action = state.action || null;
  state.solo = !!state.solo;
  state.jevAttempted = !!state.jevAttempted;
  state.idleContinues = Number(state.idleContinues) || 0;
  state.epoch = Number(state.epoch) || 1;
  state.phase = state.phase || (state.solo ? "stopped" : "active");
  state.createdAt = Number(state.createdAt) || Date.now();
  state.updatedAt = Number(state.updatedAt) || state.createdAt;
  return state;
}

function readState(sessionID) {
  try {
    const file = statePath(sessionID);
    if (!file) return null;
    return normalizeState(JSON.parse(readFileSync(file, "utf8")), sessionID);
  } catch {
    return null;
  }
}

function saveState(state) {
  try {
    if (!state?.sessionID) return;
    ensureStateDir();
    const file = statePath(state.sessionID);
    if (!file) return;
    state.updatedAt = Date.now();
    writeFileSync(file, `${JSON.stringify(state, null, 2)}\n`);
  } catch (error) {
    debug(`state save error: ${error?.message}`);
  }
}

function getState(sessionID) {
  let state = tasks.get(sessionID);
  if (state) return state;
  state = readState(sessionID);
  if (state) {
    tasks.set(sessionID, state);
    pruneMaps();
  }
  return state || null;
}

function textOf(parts) {
  return (parts ?? [])
    .filter((part) => part && part.type === "text")
    .map((part) => part.text || "")
    .join("");
}

function nativeStep(sessionID) {
  let state = nativeStepState.get(sessionID);
  if (!state) {
    state = { count: 0, lastMsgId: "" };
    nativeStepState.set(sessionID, state);
  }
  return state;
}

function resetNativeStep(sessionID) {
  const state = nativeStepState.get(sessionID);
  if (!state) return;
  state.count = 0;
  state.lastMsgId = "";
}

function nativeStepContinuationText(attempt, agent) {
  const completion =
    agent === BOSS_AGENT
      ? "reply [DONE] + one line"
      : "emit the required [REPORT] with STATUS: done";
  return (
    `${NATIVE_STEP_MARKER} Native step cap ${attempt}/${NATIVE_STEP_CONTINUE_MAX} was a budget ` +
    "boundary, not task completion. Resume the SAME task from the last verified step. Do not " +
    `repeat completed work and do not stop for a summary. If complete and verified, ${completion}; ` +
    "otherwise run the next concrete step now."
  );
}

async function continueNativeStep(client, sessionID, messages) {
  if (!client) return false;
  let list = messages;
  if (!list) {
    const response = await client.session
      .messages({ path: { id: sessionID }, query: { limit: 6 } })
      .catch(() => null);
    list = response?.data ?? [];
  }
  const lastAssistant = [...list].reverse().find((message) => message?.info?.role === "assistant");
  const assistantText = textOf(lastAssistant?.parts).trim();
  if (!NATIVE_STEP_RE.test(assistantText)) return false;
  if (/\[DONE\]/.test(assistantText) || /\bSTATUS:\s*done\b/i.test(assistantText)) return false;

  const state = nativeStep(sessionID);
  const messageID = lastAssistant?.info?.id || assistantText;
  if (state.lastMsgId === messageID) return false;
  state.lastMsgId = messageID;
  if (state.count >= NATIVE_STEP_CONTINUE_MAX) {
    logEvent({ event: "native-step-exhausted", sessionID, attempt: state.count });
    return false;
  }

  const agent =
    lastAssistant?.info?.agent || agentBySession.get(String(sessionID)) || BOSS_AGENT;
  state.count += 1;
  try {
    await client.session.prompt({
      path: { id: sessionID },
      body: {
        agent,
        parts: [
          {
            type: "text",
            text: nativeStepContinuationText(state.count, agent),
            synthetic: true,
          },
        ],
      },
    });
    logEvent({
      event: "native-step-continue",
      sessionID,
      attempt: state.count,
      agent,
    });
    return true;
  } catch (error) {
    logEvent({
      event: "native-step-continue-fail",
      sessionID,
      attempt: state.count,
      agent,
      error: String(error?.message || error),
    });
    return false;
  }
}

const GREETING_RE = /^\s*(hi|hello|hellow|hey|yo|test|ping|ready)\b[\s!.?]*$/i;
const CONTINUATION_RE = /^\s*(continue|go|next|proceed|do it|ok|okay|yes|yep|run it|execute|carry on)\b[\s!.?]*$/i;
const SOLO_RE =
  /\[(?:solo|no-dispatch)\]|\b(?:no dispatch|do not dispatch|don't dispatch|dont dispatch|without workers|run solo|solo mode|solo run|skip (?:the )?(?:workers?|dispatch|fleet)|no need (?:to )?(?:dispatch|spawn|use workers?|workers?|subagents?|fleet)|no (?:workers?|subagents?|fleet) (?:needed|required))\b|\b(?:don'?t|doesn'?t|do not|does not)\s+need\s+(?:to\s+)?(?:dispatch|spawn|workers?|subagents?)\b|^\s*solo\s*$/i;
const STOP_RE = /^\s*(stop|pause|halt|cancel|abort|stand down|cease)\b|\b(stop|pause|halt|cancel|abort)\s+(the\s+)?(current\s+)?(engagement|scan|scanning|task|work|working|everything)\b|\b(?:please\s+stop|stop\s+please)\b/i;
const META_RE = /^\s*(plan|explain|what|how|why|status|commit|push|config|docs?|readme|review|fix|refactor|install|update|help|show|list|summari[sz]e|describe|tell)\b/i;
const META_PHRASES = [
  "what did we do",
  "plan first",
  "just do your best",
  "up to you",
  "no dispatch",
  "don't dispatch",
  "do not dispatch",
  "without workers",
  "commit and push",
  "git status",
  "review this",
  "fix the build",
  "update the docs",
  "read the file",
  "what is",
  "how do",
  "why does",
];
const VERIFY_RE = /\b(verify|re-?check|recheck|confirm|validate|reproduce|re-test|retest|audit report|finding)\b/i;
const ACTION_RE = /\b(scan|recon|reconnaissance|enumerate|enum|exploit|fuzz|pentest|penetration test|test|audit|probe|assess|attack|brute|spray|dump|exfil|privesc|privilege escalation|lateral|shell|vuln|vulnerability|nmap|masscan|ffuf|gobuster|feroxbuster|nuclei|sqlmap|nikto|whatweb|httpx|subfinder|amass|assetfinder|dnsx|naabu|katana|gau|waybackurls|curl|wget|port|directory|endpoint|payload|injection|xss|sqli|ssrf|idor|rce|lfi|xxe|jwt|cors|oauth|smb|ldap|kerberos|bloodhound|aws|s3|iam|imds)\b/i;
const URL_RE = /https?:\/\/[^\s<>"']+/i;
const IPV4_RE = /\b(?:\d{1,3}\.){3}\d{1,3}(?:\/\d{1,2})?\b/;
const HOST_PORT_RE = /\b[a-z0-9][a-z0-9.-]*:\d{2,5}\b/i;
const LABELED_TARGET_RE = /\b(?:target|scope|host|hostname|domain|ip|url)\s*[:=]\s*([^\s,;]+)/i;
const BARE_HOST_RE = /\b(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\b/i;
const FILE_EXT_RE =
  /\.(?:jsonl?|conf|config|sh|ps1|py|js|mjs|cjs|ts|tsx|jsx|html?|css|exe|dll|bin|txt|md|log|out|err|zip|tar|gz|tgz|7z|rar|pdf|png|jpe?g|gif|svg|ico|ya?ml|toml|ini|env|bak|tmp|db|sqlite|sqlite3|csv|xml|disasm|asm|class|jar|war|php|asp|aspx|jsp|go|rb|pl|lua|rs|c|h|cpp|hpp|lock|pem|key|crt|cer|der|p12|pfx)\b/i;
const FILE_REF_RE =
  /\b[\w.-]+\.(?:jsonl?|conf|config|sh|ps1|py|js|mjs|cjs|ts|tsx|jsx|html?|css|exe|dll|bin|txt|md|log|out|err|zip|tar|gz|tgz|7z|rar|pdf|png|jpe?g|gif|svg|ico|ya?ml|toml|ini|env|bak|tmp|db|sqlite|sqlite3|csv|xml|disasm|asm|class|jar|war|php|asp|aspx|jsp|go|rb|pl|lua|rs|c|h|cpp|hpp|lock|pem|key|crt|cer|der|p12|pfx)\b/i;
const TARGET_CONTEXT_RE =
  /\b(?:scan|recon|reconnaissance|enumerate|enum|exploit|fuzz|pentest|penetration test|test|audit|probe|assess|attack|brute|spray|dump|exfil|privesc|privilege escalation|lateral|shell|vuln|vulnerability|nmap|masscan|ffuf|gobuster|feroxbuster|nuclei|sqlmap|nikto|whatweb|httpx|subfinder|amass|assetfinder|dnsx|naabu|katana|gau|waybackurls|curl|wget|verify|re-?check|recheck|confirm|validate|reproduce|re-test|retest)\b/i;
// Local evidence reads (ledger, findings.jsonl, reports, downloads) are not
// engagement directives even when the sentence quotes a target URL. Match only
// when no strong network/target action verb is present.
const LOCAL_READ_RE =
  /\b(?:read|open|inspect|review|consult|check|look\s+at|show|display|view|cat|grep|print|dump|list)\b[^.\n]{0,80}\b(?:ledger|findings?|evidence|reports?|files?|folders?|director(?:y|ies)|downloads?|notes?|logs?|jsonl|results?|output|artifacts?|screenshots?|transcript|records?|entries)\b/i;
const STRONG_TARGET_ACTION_RE =
  /\b(?:scan|recon|reconnaissance|enumerate|enum|exploit|fuzz|pentest|penetration test|attack|brute|spray|dump|exfil|privesc|privilege escalation|lateral|shell|nmap|masscan|ffuf|gobuster|feroxbuster|nuclei|sqlmap|nikto|whatweb|wpscan|httpx|subfinder|amass|assetfinder|dnsx|naabu|katana|gau|waybackurls|curl|wget|invoke-webrequest|invoke-restmethod|iwr|irm|test-netconnection|tnc|nc|netcat|ncat|ssh|smbclient|smbmap|rpcclient|enum4linux|crackmapexec|nxc|impacket|kerbrute|hydra|medusa|responder|mitm6|bettercap|wg-quick|openvpn|xray|sing-box|tailscale|sshuttle)\b/i;
const TASK_RESULT_RE =
  /^\s*(?:\[SYSTEM\]\s*)?<task\b[^>]*\bstate\s*=\s*["'](?:completed|error|cancelled|canceled)["'][^>]*>[\s\S]*<\/task>/i;
const JEV_LOG_RE = /\[JEV(?::\s*SKIPPED[^\]]*)?\]|\bJEV:\s*SKIPPED\b/i;

function hasJevLog(text) {
  return JEV_LOG_RE.test(String(text || ""));
}

const INFRA_RE = /\b(fleet-(?:job|heartbeat|boss-report|progress-watchdog|fallback|audit)|jev\.ps1|todowrite|git\s+(?:status|diff|log|add|commit|push)|npm\s+(?:test|run)|node\s+tools[\\/]test|tools[\\/](?:test|validate)-|opencode\s+debug|Get-Content|Get-ChildItem|Test-Path|Set-Content|New-Item|Select-String|findstr)\b/i;
const POWERSHELL_WRAPPER_RE = /\b(?:powershell|pwsh)(?:\.exe)?\b/i;
const PS_COMMAND_RE = /(?:^|\s)-(?:command|c)\s+(?:"([^"]*)"|'([^']*)'|(\S+))/i;
const TARGET_ACTION_RE = /\b(wg-quick|wg|openvpn|xray|sing-box|qrencode|easyrsa|chisel|ligolo|cloudflared|tailscale|sshuttle|stunnel|socat|nmap|masscan|ffuf|gobuster|feroxbuster|nuclei|sqlmap|nikto|whatweb|wpscan|httpx|subfinder|amass|assetfinder|dnsx|naabu|katana|gau|waybackurls|curl|wget|Invoke-WebRequest|Invoke-RestMethod|iwr|irm|Test-NetConnection|tnc|ping|tracert|traceroute|Test-Connection|whois|dig|nslookup|host|openssl|s_client|nc|netcat|ncat|ssh|scp|smbclient|smbmap|rpcclient|enum4linux|crackmapexec|nxc|impacket|bloodhound|kerbrute|hydra|medusa|john|hashcat|msfconsole|searchsploit|responder|mitm6|bettercap|tcpdump|tshark|arpspoof|enum\.cmd)\b/i;

// VPN build intents: a carrier/transport/tunnel keyword plus a build verb is an
// engagement even when the prompt names no target token yet. "plan/explain/docs"
// stays meta; "validate" is caught by VERIFY_RE first.
const VPN_DOMAIN_RE =
  /\b(vpn|wireguard|openvpn|xray|vless|vmess|trojan|shadowsocks|hysteria2?|sing-box|tunnel|stunnel|socks5?|tailscale|headscale|chisel|ligolo|cloudflared|tnt|talk.?n.?text|no.?load)\b/i;
const VPN_BUILD_RE =
  /\b(build|create|configure|generate|package|provision|deploy|stand.?up|set.?up|bootstrap|install|validate|connect|route|split.?tunnel)\b/i;
const VPN_META_EXCLUDE_RE =
  /^\s*(plan|explain|what|how|why|status|commit|push|docs?|readme|review|help|show|list|summari[sz]e|describe|tell)\b|\b(docs?|readme|documentation|explain|plan)\b/i;

function slug(value) {
  return String(value || "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 40) || "scope";
}

function makeJobId(state, worker) {
  return `${slug(state.target)}-${slug(worker || "worker")}-${(state.dispatches?.length || 0) + 1}`;
}

function extractJobId(prompt) {
  const match = String(prompt || "").match(/\bJOB:\s*([A-Za-z0-9._-]+)/i);
  return match ? match[1] : "";
}

function extractTaskId(prompt) {
  const match = String(prompt || "").match(/-TaskId\s+([A-Za-z0-9._-]+)/i);
  return match ? match[1] : "";
}

function isTaskResultEnvelope(text) {
  return TASK_RESULT_RE.test(String(text || ""));
}

function isSyntheticMessage(output) {
  if (output?.message?.synthetic === true) return true;
  if (output?.message?.role && output.message.role !== "user") return true;
  return (output?.parts ?? []).some((part) => part?.synthetic === true);
}

function cleanTarget(value) {
  return String(value || "")
    .trim()
    .replace(/[),.;\]}]+$/g, "");
}

function extractTarget(text) {
  const raw = String(text || "");
  const url = raw.match(URL_RE);
  if (url) return cleanTarget(url[0]);

  const ipv4 = raw.match(IPV4_RE);
  if (ipv4) return cleanTarget(ipv4[0]);

  const hostPort = raw.match(HOST_PORT_RE);
  if (hostPort) return cleanTarget(hostPort[0]);

  const labeled = raw.match(LABELED_TARGET_RE);
  if (labeled) {
    const candidate = cleanTarget(labeled[1]);
    if (candidate && !FILE_EXT_RE.test(candidate)) return candidate;
  }

  for (const match of raw.matchAll(new RegExp(BARE_HOST_RE.source, "gi"))) {
    const candidate = cleanTarget(match[0]);
    if (!FILE_EXT_RE.test(candidate) && TARGET_CONTEXT_RE.test(raw)) return candidate;
  }
  return null;
}

function classifyPrompt(text, prior = null) {
  const raw = String(text || "").trim();
  if (!raw) {
    return { class: "meta", target: null, action: null, solo: false, reason: "empty" };
  }
  if (isTaskResultEnvelope(raw)) {
    return { class: "meta", target: null, action: null, solo: false, reason: "synthetic task result" };
  }
  if (SOLO_RE.test(raw)) {
    return { class: "meta", target: null, action: null, solo: true, reason: "solo override" };
  }
  if (GREETING_RE.test(raw)) {
    return { class: "greeting", target: null, action: null, solo: false, reason: "greeting" };
  }
  if (CONTINUATION_RE.test(raw) && prior && (prior.class === "engagement" || prior.class === "verification")) {
    return {
      class: prior.class,
      target: prior.target || null,
      action: prior.action || null,
      solo: false,
      continuation: true,
      reason: "continuation",
    };
  }

  const extractedTarget = extractTarget(raw);
  const target = extractedTarget || (prior?.target || null);
  const hasFileRef = FILE_REF_RE.test(raw);
  const actionText = raw.replace(FILE_REF_RE, " ").replace(/https?:\/\/[^\s<>"']+/gi, " ");
  const hasAction = ACTION_RE.test(actionText);
  const hasVerify = VERIFY_RE.test(raw);
  const hasMeta = META_RE.test(raw) || META_PHRASES.some((phrase) => raw.toLowerCase().includes(phrase));
  const hasVpnDomain = VPN_DOMAIN_RE.test(actionText);
  const hasVpnBuild = VPN_BUILD_RE.test(actionText);
  const hasLocalRead = LOCAL_READ_RE.test(raw) && !STRONG_TARGET_ACTION_RE.test(actionText);

  if (hasFileRef && !extractedTarget) {
    return { class: "meta", target: null, action: null, solo: false, reason: "file reference" };
  }
  if (
    hasVerify &&
    (extractedTarget || (!hasFileRef && /\b(finding|report|proof|result|bug|vuln|issue|config|profile|tunnel)\b/i.test(raw)))
  ) {
    return { class: "verification", target, action: "verify", solo: false, reason: "verification verb" };
  }
  if (hasLocalRead) {
    return { class: "meta", target: extractedTarget || null, action: null, solo: false, reason: "local read" };
  }
  if (hasVpnDomain && hasVpnBuild && !VPN_META_EXCLUDE_RE.test(raw)) {
    return { class: "engagement", target, action: "vpn build", solo: false, reason: "vpn domain + build" };
  }
  if (hasMeta) {
    return { class: "meta", target, action: null, solo: false, reason: "meta verb/phrase" };
  }
  if (target && hasAction) {
    return { class: "engagement", target, action: "target action", solo: false, reason: "target + action" };
  }
  // A URL quoted in prose (e.g. "read the ledger about https://...") is not an
  // engagement directive unless the operator labels it as the target.
  if (extractedTarget && LABELED_TARGET_RE.test(raw)) {
    return { class: "engagement", target: extractedTarget, action: null, solo: false, reason: "target presented" };
  }
  if (hasAction && prior?.target) {
    return { class: "engagement", target: prior.target, action: "target action", solo: false, reason: "action + prior target" };
  }
  return { class: "meta", target, action: null, solo: false, reason: "no target/action" };
}

function requiredQuorum(taskClass) {
  if (taskClass === "engagement") return 4;
  if (taskClass === "verification") return 2;
  return 0;
}

function commandSegments(command) {
  const text = String(command || "");
  const segments = [];
  let current = "";
  let quote = "";
  let parens = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quote) {
      current += c;
      if (c === quote) quote = "";
      continue;
    }
    if (c === '"' || c === "'" || c === "`") {
      quote = c;
      current += c;
      continue;
    }
    // `$(...)` and backticks execute their content; do not split inside them.
    if (c === "$" && text[i + 1] === "(") {
      parens += 1;
      current += "$(";
      i += 1;
      continue;
    }
    if (parens > 0) {
      current += c;
      if (c === ")") parens -= 1;
      continue;
    }
    if (c === ";") {
      segments.push(current.trim());
      current = "";
      continue;
    }
    if ((c === "&" && text[i + 1] === "&") || (c === "|" && text[i + 1] === "|")) {
      segments.push(current.trim());
      current = "";
      i++;
      continue;
    }
    if (c === "&" || c === "|") {
      segments.push(current.trim());
      current = "";
      continue;
    }
    current += c;
  }
  segments.push(current.trim());
  return segments.filter(Boolean);
}


function extractPowerShellCommand(segment) {
  const match = String(segment || "").match(PS_COMMAND_RE);
  if (!match) return "";
  return match[1] ?? match[2] ?? match[3] ?? "";
}

// ---------------------------------------------------------------------------
// Command-position analysis
// ---------------------------------------------------------------------------
// A tool word in a command is a target action only when it executes. Literals
// and arguments (`echo "nmap ..."`, `grep nmap notes.md`, a prompt passed to
// `opencode run`) must pass; wrappers (`bash -c`, `cmd /c`, `powershell
// -Command`), prefix commands (`sudo`, `env`, `timeout`, `xargs`), command
// substitution (`$(...)`, backticks), a pipe into an interpreter, `find
// -exec`, and code-eval payloads (`node -e ...`) must not.

const TARGET_TOOL_WORDS = new Set(
  TARGET_ACTION_RE.source
    .replace(/^\\b\(/, "")
    .replace(/\)\\b$/, "")
    .split("|")
    .map((word) => word.replace(/\\\./g, ".").toLowerCase()),
);

const SHELL_WRAPPERS = new Set([
  "bash",
  "sh",
  "zsh",
  "dash",
  "ksh",
  "fish",
  "cmd",
  "cmd.exe",
  "powershell",
  "powershell.exe",
  "pwsh",
  "pwsh.exe",
]);

const CODE_EVAL_WRAPPERS = new Set(["node", "nodejs", "python", "python3", "perl", "ruby", "php"]);

const INERT_WORDS = new Set([
  "echo",
  "printf",
  "print",
  "grep",
  "egrep",
  "fgrep",
  "rg",
  "findstr",
  "select-string",
  "get-content",
  "cat",
  "type",
  "head",
  "tail",
  "wc",
  "ls",
  "dir",
  "stat",
  "file",
  "xxd",
  "od",
  "strings",
  "tac",
  "nl",
  "cut",
  "sort",
  "uniq",
  "diff",
  "jq",
  "more",
  "less",
  "true",
  "false",
]);

const PREFIX_WORDS = new Set([
  "sudo",
  "doas",
  "env",
  "time",
  "nohup",
  "command",
  "exec",
  "nice",
  "ionice",
  "stdbuf",
  "timeout",
  "watch",
  "setsid",
  "busybox",
  "chroot",
  "xargs",
  "strace",
  "ltrace",
  "unbuffer",
]);

const PREFIX_VALUE_FLAGS = {
  sudo: new Set(["-u", "--user", "-g", "--group", "-p", "--prompt", "-U", "--other-user", "-r", "--role", "-t", "--type", "-T", "--command-timeout", "-C", "--close-from"]),
  doas: new Set(["-u", "-C"]),
  env: new Set(["-u", "--unset", "-C", "--chdir", "-S", "--split-string"]),
  xargs: new Set(["-I", "--replace", "-n", "--max-args", "-P", "--max-procs", "-L", "--max-lines", "-s", "--max-chars", "-d", "--delimiter", "-E", "--eof", "-a", "--arg-file"]),
  nice: new Set(["-n", "--adjustment"]),
  ionice: new Set(["-c", "--class", "-n", "--classdata", "-p", "--pid"]),
  watch: new Set(["-n", "--interval"]),
  stdbuf: new Set(["-i", "-o", "-e", "--input", "--output", "--error"]),
  timeout: new Set(["-s", "--signal", "-k", "--kill-after"]),
  time: new Set(["-f", "--format", "-o", "--output"]),
  strace: new Set(["-o", "--output", "-e", "--trace", "-p", "--attach", "-s", "--string-limit"]),
  ltrace: new Set(["-o", "--output", "-e", "--trace", "-p", "--pid", "-s", "--string-limit"]),
};

const PREFIX_POSITIONAL_ARGS = { timeout: 1, chroot: 1 };

function commandWord(value) {
  const text = String(value || "").trim();
  const part = text.split(/[\\/]/).pop() || text;
  return part.toLowerCase();
}

function isTargetToolWord(word) {
  const text = String(word || "").toLowerCase();
  return TARGET_TOOL_WORDS.has(text) || TARGET_TOOL_WORDS.has(text.replace(/\.exe$/, ""));
}

function isAssignmentToken(value) {
  return /^[A-Za-z_][A-Za-z0-9_]*=/.test(String(value || ""));
}

function isRedirectionToken(value) {
  const text = String(value || "");
  return text === "&>" || /^\d*[<>]{1,3}$/.test(text);
}

function tokenizeCommand(segment) {
  const tokens = [];
  const text = String(segment || "");
  let current = "";
  let quote = "";
  let quoted = false;
  const push = () => {
    if (current) tokens.push({ value: current, quoted });
    current = "";
    quoted = false;
  };
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quote) {
      if (c === quote) {
        quote = "";
        continue;
      }
      current += c;
      continue;
    }
    if (c === '"' || c === "'" || c === "`") {
      quote = c;
      quoted = true;
      continue;
    }
    if (/\s/.test(c)) {
      push();
      continue;
    }
    current += c;
  }
  push();
  return tokens;
}

function commandSubstitutions(text) {
  const found = [];
  const raw = String(text || "");
  const re = /\$\(([^()]*)\)|`([^`]*)`/g;
  let match;
  while ((match = re.exec(raw))) found.push(match[1] ?? match[2] ?? "");
  return found;
}

function skipRedirect(tokens, index) {
  let next = index + 1;
  if (next < tokens.length && !isRedirectionToken(tokens[next].value) && tokens[next].value !== "&") {
    next += 1;
  }
  return next;
}

function skipPrefix(tokens, index) {
  const word = commandWord(tokens[index]?.value);
  const valueFlags = PREFIX_VALUE_FLAGS[word] || new Set();
  let remaining = PREFIX_POSITIONAL_ARGS[word] || 0;
  let i = index + 1;
  while (i < tokens.length) {
    const value = String(tokens[i].value);
    if (value === "--") {
      i += 1;
      break;
    }
    if (isRedirectionToken(value)) {
      i = skipRedirect(tokens, i);
      continue;
    }
    if (value.startsWith("-") && value !== "-") {
      i += 1;
      if (!value.includes("=") && valueFlags.has(value.toLowerCase()) && i < tokens.length && !String(tokens[i].value).startsWith("-")) {
        i += 1;
      }
      continue;
    }
    if (remaining > 0) {
      remaining -= 1;
      i += 1;
      continue;
    }
    break;
  }
  return i;
}

function shellPayload(tokens, index) {
  const word = commandWord(tokens[index]?.value);
  if (word === "cmd" || word === "cmd.exe") {
    for (let i = index + 1; i < tokens.length; i++) {
      const value = String(tokens[i].value).toLowerCase();
      if (value === "/c" || value === "/k") return i + 1 < tokens.length ? tokens[i + 1].value : null;
      if (value.startsWith("-") || !value.startsWith("/")) break;
    }
    return null;
  }
  if (word.startsWith("powershell") || word.startsWith("pwsh")) {
    for (let i = index + 1; i < tokens.length; i++) {
      const value = String(tokens[i].value).toLowerCase();
      if (value === "-command" || value === "-c" || value === "--command") {
        return i + 1 < tokens.length ? tokens[i + 1].value : null;
      }
    }
    return null;
  }
  for (let i = index + 1; i < tokens.length; i++) {
    const value = String(tokens[i].value);
    if (value === "--command" && i + 1 < tokens.length) return tokens[i + 1].value;
    if (/^-[a-zA-Z]*c$/i.test(value) && i + 1 < tokens.length) return tokens[i + 1].value;
  }
  return null;
}

function codeEvalPayload(tokens, index) {
  const word = commandWord(tokens[index]?.value);
  let flags;
  if (word.startsWith("python")) flags = ["-c"];
  else if (word === "node" || word === "nodejs") flags = ["-e", "--eval", "-p", "--print"];
  else if (word === "php") flags = ["-r"];
  else flags = ["-e"];
  for (let i = index + 1; i < tokens.length; i++) {
    const value = String(tokens[i].value).toLowerCase();
    if (flags.includes(value) && i + 1 < tokens.length) return tokens[i + 1].value;
  }
  return null;
}

function rawContainsTarget(text) {
  return TARGET_ACTION_RE.test(String(text || ""));
}

function segmentExecutesTarget(segment, depth = 0) {
  if (depth > 3) return rawContainsTarget(segment);
  const text = String(segment || "").trim();
  if (!text) return false;

  for (const substitution of commandSubstitutions(text)) {
    if (commandTextMatchesTarget(substitution, depth + 1)) return true;
  }

  const tokens = tokenizeCommand(text);
  if (!tokens.length) return false;

  let i = 0;
  while (i < tokens.length) {
    const value = String(tokens[i].value);
    if (isAssignmentToken(value)) {
      i += 1;
      continue;
    }
    if (isRedirectionToken(value)) {
      i = skipRedirect(tokens, i);
      continue;
    }
    const head = commandWord(value);
    if (head === "command") {
      const flag = String(tokens[i + 1]?.value || "");
      if (/^-[pVv]*[vV][pVv]*$/.test(flag)) return false; // command -v == which
      i = skipPrefix(tokens, i);
      continue;
    }
    if (!PREFIX_WORDS.has(head)) break;
    i = skipPrefix(tokens, i);
  }
  if (i >= tokens.length) return false;

  const word = commandWord(tokens[i].value);
  if (isTargetToolWord(word)) return true;

  if (SHELL_WRAPPERS.has(word)) {
    const payload = shellPayload(tokens, i);
    if (payload !== null && payload !== undefined) return commandTextMatchesTarget(payload, depth + 1);
    // No -c payload: heredoc, stdin, or a script file. The heredoc body lives
    // in this same segment, so fail closed on the segment text.
    return rawContainsTarget(text);
  }

  if (CODE_EVAL_WRAPPERS.has(word)) {
    const payload = codeEvalPayload(tokens, i);
    if (payload !== null && payload !== undefined) return rawContainsTarget(payload);
    return false;
  }

  if (word === "eval") {
    const rest = tokens.slice(i + 1).map((token) => token.value).join(" ");
    return commandTextMatchesTarget(rest, depth + 1);
  }

  if (word === "find") {
    for (let k = i + 1; k < tokens.length; k++) {
      if (["-exec", "-execdir", "-ok", "-okdir"].includes(String(tokens[k].value))) {
        const rest = tokens.slice(k + 1).map((token) => token.value).join(" ");
        return commandTextMatchesTarget(rest, depth + 1);
      }
    }
  }

  return false;
}

function isBareShellSegment(segment) {
  const tokens = tokenizeCommand(segment);
  let i = 0;
  while (i < tokens.length && (isAssignmentToken(tokens[i].value) || isRedirectionToken(tokens[i].value))) i += 1;
  if (i >= tokens.length) return false;
  const word = commandWord(tokens[i].value);
  if (!SHELL_WRAPPERS.has(word)) return false;
  if (shellPayload(tokens, i) !== null) return false;
  const rest = tokens.slice(i + 1).filter((token) => {
    const value = String(token.value);
    return !value.startsWith("-") && !isRedirectionToken(value);
  });
  return rest.length === 0;
}

function commandTextMatchesTarget(command, depth = 0) {
  const text = String(command || "");
  if (!text) return false;
  const segments = commandSegments(text);
  if (segments.some((segment) => segmentExecutesTarget(segment, depth))) return true;
  // `printf '...' | bash` and `sh <<EOF ... EOF`: a bare interpreter consumes
  // the pipeline/heredoc, so fall back to a raw scan.
  if (segments.some((segment) => isBareShellSegment(segment))) return rawContainsTarget(text);
  return false;
}

function hasExecutableTargetAction(segment) {
  return commandTextMatchesTarget(segment);
}

function isInfraSegment(segment, depth) {
  const text = String(segment || "").trim();
  if (!text) return false;
  if (POWERSHELL_WRAPPER_RE.test(text)) {
    const nested = extractPowerShellCommand(text);
    if (nested) return isInfraCommand(nested, depth + 1);
  }
  return INFRA_RE.test(text) && !hasExecutableTargetAction(text);
}

function isInfraCommand(command, depth = 0) {
  if (depth > 4) return false;
  const segments = commandSegments(command);
  if (segments.length === 0) return false;
  return segments.every((segment) => isInfraSegment(segment, depth));
}

function rawMentionsTargetAction(text, stateTarget) {
  const target = String(stateTarget || "").toLowerCase();
  if (!target) return false;
  const raw = String(text || "");
  return raw.toLowerCase().includes(target) && ACTION_RE.test(raw);
}

function segmentMentionsTargetAction(segment, stateTarget, depth = 0) {
  if (depth > 3) return rawMentionsTargetAction(segment, stateTarget);
  const text = String(segment || "");
  if (!text) return false;
  for (const substitution of commandSubstitutions(text)) {
    if (commandMentionsTargetAction(substitution, stateTarget, depth + 1)) return true;
  }
  const tokens = tokenizeCommand(text);
  if (!tokens.length) return false;
  let i = 0;
  while (i < tokens.length) {
    const value = String(tokens[i].value);
    if (isAssignmentToken(value) || isRedirectionToken(value)) {
      i += 1;
      continue;
    }
    if (!PREFIX_WORDS.has(commandWord(value))) break;
    i = skipPrefix(tokens, i);
  }
  if (i >= tokens.length) return false;
  const word = commandWord(tokens[i].value);
  if (INERT_WORDS.has(word)) return false;
  if (SHELL_WRAPPERS.has(word)) {
    const payload = shellPayload(tokens, i);
    if (payload !== null) return commandMentionsTargetAction(payload, stateTarget, depth + 1);
  }
  return rawMentionsTargetAction(text, stateTarget);
}

function commandMentionsTargetAction(command, stateTarget, depth = 0) {
  const text = String(command || "");
  return commandSegments(text).some((segment) => segmentMentionsTargetAction(segment, stateTarget, depth));
}

function isTargetAction(command, state) {
  const cmd = String(command || "");
  if (!cmd) return false;
  if (commandTextMatchesTarget(cmd)) return true;
  if (state?.target) {
    const segments = commandSegments(cmd);
    if (segments.some((segment) => segmentMentionsTargetAction(segment, state.target))) return true;
  }
  return false;
}

function gateError(message) {
  const error = new Error(message);
  error.__vpnGate = true;
  return error;
}

function ensureState(sessionID, agent) {
  let state = getState(sessionID);
  if (state) return state;
  const now = Date.now();
  state = {
    sessionID,
    agent: agent || BOSS_AGENT,
    class: "engagement",
    target: null,
    action: null,
    solo: false,
    jevAttempted: false,
    dispatches: [],
    idleContinues: 0,
    lastUserText: "",
    epoch: 1,
    phase: "active",
    createdAt: now,
    updatedAt: now,
  };
  tasks.set(sessionID, state);
  saveState(state);
  return state;
}

function distinctModels(state) {
  return new Set((state.dispatches || []).map((dispatch) => dispatch.model).filter(Boolean));
}

function injectPreamble(prompt, jobId) {
  if (typeof prompt !== "string" || !prompt.trim()) return prompt;
  const hasMarker = prompt.includes(GATE_MARKER);
  const hasJob = /\bJOB:\s*\S+/i.test(prompt);
  const hasHeartbeat = /fleet-heartbeat\.ps1/i.test(prompt);
  const hasReport = /\[REPORT\]/.test(prompt);
  if (hasMarker && hasJob && hasHeartbeat && hasReport) return prompt;

  const lines = [];
  if (!hasMarker) lines.push(`${GATE_MARKER} Background dispatch; background=true is enforced.`);
  if (!hasJob) lines.push(`JOB: ${jobId} - use this exact id in every heartbeat.`);
  if (!hasHeartbeat) {
    lines.push(
      `FLEET HEARTBEAT: before/after every command run powershell -NoProfile -ExecutionPolicy Bypass -File tools\\fleet-heartbeat.ps1 -TaskId ${jobId} -Event START|STEP|DONE|LIMIT|ERROR ...`,
    );
  }
  if (!hasReport) {
    lines.push("REPORT-GATE: return a [REPORT] block with STATUS/PROOF/FINDINGS/NEXT; include JEV: <summary|SKIPPED: reason>.");
  }
  return `${lines.join("\n")}\n\n${prompt}`;
}

function enforceGate(state, tool, sessionID) {
  if (!state || state.solo) return;
  const required = requiredQuorum(state.class);
  if (!required) return;

  const distinct = distinctModels(state);
  const reasons = [];
  if (!state.jevAttempted) reasons.push("Jev not attempted");
  if (distinct.size < required) reasons.push(`quorum ${distinct.size}/${required} distinct models`);
  if (reasons.length === 0) return;

  const detail = (state.dispatches || [])
    .map((dispatch) => `${dispatch.agent || "?"}=${dispatch.model || "unknown"}`)
    .join(", ") || "none";
  const nextJev = state.jevAttempted
    ? ""
    : 'attempt jev_decide({ state: "<raw evidence>" }) or run tools\\jev.ps1 -ViaProxy and log [JEV] / [JEV: SKIPPED]; ';
  const message =
    `${GATE_MARKER} Blocked ${tool}: ${reasons.join("; ")}. ` +
    `class=${state.class} target=${state.target || "unknown"} ` +
    `jev=${state.jevAttempted ? "attempted" : "missing"} ` +
    `dispatches=${state.dispatches.length} [${detail}]. ` +
    `Next: ${nextJev}dispatch ${Math.max(0, required - distinct.size)} more background worker(s) ` +
    "on distinct models with task(...) or subagent(...), then retry. " +
    "Override: [SOLO] in the operator prompt or CYBERSTRIKE_DISPATCH_GATE=off.";

  logEvent({
    event: "block",
    sessionID,
    tool,
    class: state.class,
    target: state.target,
    jev: state.jevAttempted,
    dispatches: state.dispatches.length,
    distinct: distinct.size,
    required,
  });
  throw gateError(message);
}

function handleTask(state, args, sessionID, tool) {
  if (!args || typeof args !== "object") return;

  const worker = String(args.subagent_type || args.agent || args.name || "").trim();
  if (worker === BOSS_AGENT) {
    throw gateError(`${GATE_MARKER} Cannot dispatch the boss agent "${BOSS_AGENT}".`);
  }

  const model = WORKER_MODELS[worker] || "";
  if (model && model === BOSS_MODEL) {
    throw gateError(`${GATE_MARKER} Worker "${worker}" resolves to the reserved boss model.`);
  }

  const tracked = state.class === "engagement" || state.class === "verification";
  if (tracked && !model) {
    throw gateError(
      `${GATE_MARKER} Unknown worker "${worker}" - not in WORKER_MODELS. ` +
        "Use a configured worker so the quorum can count distinct models.",
    );
  }

  // V1 task() requires background=true. The V2 subagent tool is always
  // background-native and rejects unknown input fields, so leave it alone.
  if (tool !== "subagent" && !args.background) args.background = true;
  if (!args.description) args.description = `Dispatch: ${worker || "worker"}`;

  const jobId = extractJobId(args.prompt) || extractTaskId(args.prompt) || makeJobId(state, worker);
  args.prompt = injectPreamble(args.prompt, jobId);

  if (!tracked) {
    logEvent({ event: "dispatch-meta", sessionID, worker, model });
    return;
  }

  const required = requiredQuorum(state.class);
  const distinct = distinctModels(state);
  if (model && distinct.has(model) && distinct.size < required) {
    throw gateError(
      `${GATE_MARKER} Duplicate model "${model}" already in the active quorum. ` +
        "Pick a different worker/model; duplicates do not count toward the quorum.",
    );
  }

  state.dispatches.push({ agent: worker, model, ts: Date.now() });
  saveState(state);
  logEvent({
    event: "dispatch",
    sessionID,
    worker,
    model,
    class: state.class,
    target: state.target,
    dispatch: state.dispatches.length,
    epoch: state.epoch,
  });
}

async function plugin(ctx) {
  if (!ACTIVE) return {};

  const client = ctx?.client;
  debug("vpn orchestrator loaded");

  return {
    "chat.params": async (input) => {
      if (input?.sessionID && input?.agent) {
        agentBySession.set(input.sessionID, String(input.agent));
      }
    },

    "chat.message": async (input, output) => {
      try {
        const sessionID = input?.sessionID;
        if (!sessionID) return;
        if (input?.agent) agentBySession.set(sessionID, String(input.agent));
        const agent = agentBySession.get(sessionID) || String(input?.agent || "");
        const text = textOf(output?.parts);
        if (
          text &&
          !isSyntheticMessage(output) &&
          !isTaskResultEnvelope(text) &&
          !text.includes(NATIVE_STEP_MARKER)
        ) {
          resetNativeStep(sessionID);
        }
        if (agent !== BOSS_AGENT) return;
        if (!text) return;
        if (isSyntheticMessage(output) || isTaskResultEnvelope(text)) {
          logEvent({
            event: "synthetic-ignore",
            sessionID,
            role: output?.message?.role || null,
            text: text.slice(0, 200),
          });
          return;
        }
        if (
          text.includes("[SYSTEM] [VPN-DISPATCH-GATE]") ||
          text.includes("[SYSTEM] [AUTO-CONTINUE]") ||
          text.includes("[SYSTEM] [STEP-CAP]") ||
          text.includes(NATIVE_STEP_MARKER)
        ) {
          return;
        }

        const previous = getState(sessionID);

        if (
          STOP_RE.test(text) &&
          previous &&
          (previous.class === "engagement" || previous.class === "verification")
        ) {
          const now = Date.now();
          const stopped = {
            sessionID,
            agent,
            class: "meta",
            target: null,
            action: null,
            solo: true,
            stopped: true,
            jevAttempted: false,
            dispatches: [],
            idleContinues: 0,
            lastUserText: text,
            epoch: (previous.epoch || 0) + 1,
            phase: "stopped",
            createdAt: now,
            updatedAt: now,
          };
          tasks.set(sessionID, stopped);
          pruneMaps();
          saveState(stopped);
          logEvent({ event: "stop", sessionID, epoch: stopped.epoch, text: text.slice(0, 200) });
          return;
        }

        const classified = classifyPrompt(text, previous);
        if (classified.continuation && previous) {
          previous.epoch = (previous.epoch || 0) + 1;
          previous.lastUserText = text;
          previous.idleContinues = 0;
          saveState(previous);
          logEvent({
            event: "continuation",
            sessionID,
            epoch: previous.epoch,
            class: previous.class,
            target: previous.target,
            dispatches: previous.dispatches.length,
          });
          return;
        }

        const preserveMeta =
          previous &&
          (previous.class === "engagement" || previous.class === "verification") &&
          ((previous.dispatches || []).length > 0 || previous.jevAttempted) &&
          classified.class === "meta" &&
          !classified.solo &&
          !(classified.target && previous.target && classified.target !== previous.target);

        if (preserveMeta) {
          previous.epoch = (previous.epoch || 0) + 1;
          previous.lastUserText = text;
          previous.idleContinues = 0;
          saveState(previous);
          logEvent({
            event: "meta-preserve",
            sessionID,
            epoch: previous.epoch,
            class: previous.class,
            target: previous.target,
            dispatches: previous.dispatches.length,
            text: text.slice(0, 200),
          });
          return;
        }

        const now = Date.now();
        const state = {
          sessionID,
          agent,
          class: classified.class,
          target: classified.target || null,
          action: classified.action || null,
          solo: !!classified.solo,
          jevAttempted: false,
          dispatches: [],
          idleContinues: 0,
          lastUserText: text,
          epoch: (previous?.epoch || 0) + 1,
          phase: classified.solo ? "stopped" : "active",
          createdAt: now,
          updatedAt: now,
        };
        tasks.set(sessionID, state);
        pruneMaps();
        saveState(state);
        logEvent({
          event: "classify",
          sessionID,
          epoch: state.epoch,
          class: state.class,
          target: state.target,
          solo: state.solo,
          reason: classified.reason,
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
        const agent = agentBySession.get(sessionID) || String(input?.agent || "");
        if (agent && agent !== BOSS_AGENT) return;
        if (!agent) return;

        const state = ensureState(sessionID, agent);

        if (input?.tool === "jev_decide") {
          state.jevAttempted = true;
          saveState(state);
          logEvent({ event: "jev", sessionID, epoch: state.epoch, class: state.class, target: state.target });
          return;
        }

        if (input?.tool === "task" || input?.tool === "subagent") {
          handleTask(state, output?.args, sessionID, input.tool);
          return;
        }

        if (input?.tool === "bash" || input?.tool === "shell") {
          const command = String(output?.args?.command || output?.args?.cmd || "");
          if (/jev\.ps1/i.test(command)) {
            state.jevAttempted = true;
            saveState(state);
            logEvent({ event: "jev-fallback", sessionID, epoch: state.epoch, class: state.class, target: state.target });
            return;
          }
          if (isInfraCommand(command)) return;
          if (!isTargetAction(command, state)) return;
          enforceGate(state, "bash", sessionID);
          return;
        }

        if (input?.tool === "webfetch") {
          enforceGate(state, "webfetch", sessionID);
        }
      } catch (error) {
        if (error?.__vpnGate) throw error;
        debug(`tool.execute.before error: ${error?.message}`);
      }
    },

    "experimental.chat.system.transform": async (input, output) => {
      try {
        if (!Array.isArray(output?.system)) return;
        const sessionID = input?.sessionID;
        if (!sessionID) return;
        const agent = agentBySession.get(String(sessionID)) || String(input?.agent || "");
        if (agent !== BOSS_AGENT) return;

        const state = getState(String(sessionID));
        const required = state ? requiredQuorum(state.class) : 0;
        const distinct = state ? distinctModels(state).size : 0;
        const status = state
          ? `${GATE_MARKER} Plugin-enforced dispatch contract. ` +
            `class=${state.class} target=${state.target || "unknown"} ` +
            `jev=${state.jevAttempted ? "attempted" : "missing"} ` +
            `dispatches=${state.dispatches.length} distinct=${distinct}/${required}` +
            `${state.solo ? " solo=yes" : ""}.\n` +
            "Required: engagement = Jev attempt + 4 background workers on 4 distinct models before the first target action; " +
            "verification = Jev attempt + 2 distinct models; greeting/meta = no workers.\n" +
            "Every task() is forced to background=true and receives JOB:/heartbeat/[REPORT] preambles. " +
            "Duplicate models are rejected while the quorum is unmet. Register each JOB with tools\\fleet-job.ps1 before dispatch.\n" +
            "Override: operator writes [SOLO] or [NO-DISPATCH]; env CYBERSTRIKE_DISPATCH_GATE=off."
          : `${GATE_MARKER} Awaiting task classification. ` +
            "Greeting/meta = no workers; verification = Jev attempt + 2 distinct models; " +
            "engagement = Jev attempt + 4 distinct models before the first target action.";

        const kept = output.system.filter(
          (entry) => !(typeof entry === "string" && entry.includes(GATE_MARKER)),
        );
        output.system.length = 0;
        output.system.push(...kept, status);
      } catch (error) {
        debug(`system.transform error: ${error?.message}`);
      }
    },

    event: async (eventData) => {
      try {
        const event = eventData?.event ?? eventData;
        if (event?.type !== "session.idle") return;
        const sessionID = event.properties?.sessionID;
        if (!sessionID) return;

        const agent = agentBySession.get(String(sessionID)) || "";

        // Native max-step recovery is per session, including workers. OpenCode
        // disables tools until the next user input; a synthetic continuation is
        // that input and must not go through the provider-limit path.
        if (agent !== BOSS_AGENT) {
          await continueNativeStep(client, sessionID);
          return;
        }

        const state = getState(String(sessionID));
        if (!client) return;

        const response = await client.session
          .messages({ path: { id: sessionID }, query: { limit: 6 } })
          .catch(() => null);
        const messages = response?.data ?? [];
        if (await continueNativeStep(client, sessionID, messages)) return;
        if (!state || state.solo || state.phase === "stopped") return;
        const required = requiredQuorum(state.class);
        if (!required) return;

        // Only auto-nudge while the latest operator directive is an engagement
        // or verification request. A meta-preserved question, or an operator
        // saying "no need to dispatch", must not synthesize a quorum prompt.
        const directive = classifyPrompt(state.lastUserText || "", state);
        if (directive.class !== "engagement" && directive.class !== "verification") return;

        const distinct = distinctModels(state).size;
        if (distinct >= required && state.jevAttempted) return;

        const lastAssistant = [...messages].reverse().find((message) => message?.info?.role === "assistant");
        const lastUser = [...messages].reverse().find((message) => message?.info?.role === "user");
        const assistantText = textOf(lastAssistant?.parts).trim();
        if (!state.jevAttempted && hasJevLog(assistantText)) {
          state.jevAttempted = true;
          saveState(state);
          logEvent({
            event: "jev-log",
            sessionID,
            epoch: state.epoch,
            class: state.class,
            target: state.target,
          });
        }
        if (/\[DONE\]|\[READY\]|\[BLOCKED\]|\[CANCELLED\]/.test(assistantText)) return;
        if (distinct >= required) return;
        if (state.idleContinues >= 2) return;
        if (state.lastIdleContinueAt && Date.now() - state.lastIdleContinueAt < IDLE_COOLDOWN_MS) return;

        const userText = textOf(lastUser?.parts);
        if (userText.includes("[SYSTEM] [VPN-DISPATCH-GATE]")) return;

        state.idleContinues += 1;
        state.lastIdleContinueAt = Date.now();
        saveState(state);
        const missing = required - distinct;
        const text =
          `[SYSTEM] [VPN-DISPATCH-GATE] Quorum not met: class=${state.class} ` +
          `target=${state.target || "unknown"} jev=${state.jevAttempted ? "attempted" : "missing"} ` +
          `dispatches=${state.dispatches.length} distinct=${distinct}/${required}. ` +
          `Dispatch ${missing} more background worker(s) on distinct models with task(..., background=true)` +
          `${state.jevAttempted ? "" : ", attempt jev_decide once"}, then retry the target action. ` +
          "Do not end the turn. Override: [SOLO].";

        await client.session.prompt({
          path: { id: sessionID },
          body: {
            agent: BOSS_AGENT,
            parts: [{ type: "text", text, synthetic: true }],
          },
        });
        logEvent({
          event: "idle-continue",
          sessionID,
          epoch: state.epoch,
          class: state.class,
          target: state.target,
          distinct,
          required,
        });
      } catch (error) {
        debug(`session.idle error: ${error?.message}`);
      }
    },
  };
}

// opencode's plugin loader iterates every module export and requires each one
// to be a function (or an object with a `server` function). Keep the module
// surface to a single default function and hang the test helpers off it.
plugin.GATE_MARKER = GATE_MARKER;
plugin.WORKER_MODELS = WORKER_MODELS;
plugin.classifyPrompt = classifyPrompt;
plugin.requiredQuorum = requiredQuorum;
plugin.hasJevLog = hasJevLog;
plugin.TARGET_TOOL_WORDS = TARGET_TOOL_WORDS;

export default plugin;
