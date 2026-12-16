// Functional test for plugin/vpn-orchestrator.js.
// Proves the vpn persona gate classifies build intents, enforces the quorum on
// VPN tooling, and keeps the overlay/model map in sync.
// Run: node tools/test-vpn-gate.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

process.env.CYBERSTRIKE_PERSONA = "vpn";
delete process.env.CYBERSTRIKE_DISPATCH_GATE;

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const PROD_LOG = path.join(ROOT, ".opencode", "logs", "vpn-dispatch-gate.jsonl");
const PROD_LOG_SIZE = fs.existsSync(PROD_LOG) ? fs.statSync(PROD_LOG).size : -1;
const TEST_LOG_DIR = fs.mkdtempSync(path.join(os.tmpdir(), "vpn-gate-log-"));
const TEST_STATE_DIR = fs.mkdtempSync(path.join(os.tmpdir(), "vpn-gate-state-"));
process.env.CYBERSTRIKE_GATE_LOG_DIR = TEST_LOG_DIR;
process.env.CYBERSTRIKE_GATE_STATE_DIR = TEST_STATE_DIR;

const mod = await import("../plugin/vpn-orchestrator.js");
assert.deepEqual(Object.keys(mod), ["default"], "plugin exports only the default function");
const plugin = mod.default;
assert.equal(typeof plugin, "function", "default export must be a function");
const { classifyPrompt, requiredQuorum, WORKER_MODELS, GATE_MARKER } = plugin;
assert.equal(GATE_MARKER, "[VPN-DISPATCH-GATE]");

const hooks = await plugin({ client: undefined });
for (const hook of ["chat.message", "tool.execute.before", "experimental.chat.system.transform", "event"]) {
  assert.ok(hooks[hook], `${hook} hook missing`);
}

async function user(sessionID, text) {
  const output = { message: { role: "user" }, parts: [{ type: "text", text }] };
  await hooks["chat.message"]({ sessionID, agent: "vpn-lead" }, output);
  return output;
}

async function before(sessionID, tool, args) {
  const output = { args };
  await hooks["tool.execute.before"](
    { tool, sessionID, callID: `call_${Math.random().toString(36).slice(2)}` },
    output,
  );
  return output;
}

// ---- classification -------------------------------------------------------
const cases = [
  ["hi", "greeting"],
  ["plan the vpn rollout", "meta"],
  ["status of wireguard", "meta"],
  ["build a wireguard vpn for the TNT no-load pack", "engagement"],
  ["deploy wireguard on 203.0.113.10", "engagement"],
  ["validate the wireguard config", "verification"],
  ["create docs for openvpn", "meta"],
  ["read the ledger about https://kccmanagement.azurewebsites.net/login?expired=1&from=%2F, read it first", "meta"],
  ["https://example.test", "meta"],
  ["no need to dispatch a workers , the ledger is in my download folder ", "meta"],
];
for (const [text, expected] of cases) {
  assert.equal(classifyPrompt(text).class, expected, `class for: ${text}`);
}
assert.equal(classifyPrompt("deploy wireguard on 203.0.113.10").target, "203.0.113.10");
assert.equal(requiredQuorum("engagement"), 4);
assert.equal(requiredQuorum("verification"), 2);
assert.equal(requiredQuorum("meta"), 0);

// ---- gate blocks VPN tooling before the quorum ----------------------------
const s1 = "ses_vpn_engagement";
await user(s1, "build a wireguard vpn for the TNT no-load pack");
const system = [];
await hooks["experimental.chat.system.transform"]({ sessionID: s1, agent: "vpn-lead" }, { system });
assert.ok(system.join("\n").includes(GATE_MARKER), "system transform carries the vpn marker");
assert.ok(system.join("\n").includes("distinct=0/4"), "system transform reports the quorum");
let blocked = false;
try {
  await before(s1, "bash", { command: "wg genkey" });
} catch (error) {
  blocked = error?.__vpnGate === true;
}
assert.ok(blocked, "wg command is blocked before the 4-model quorum");

// ---- command position: literals pass, execution blocks --------------------
const s2 = "ses_vpn_command_position";
await user(s2, "deploy wireguard on 203.0.113.10");
for (const command of ['echo "wg-quick up wg0"', "grep -n wg-quick README.md", "command -v wg-quick wg"]) {
  await before(s2, "bash", { command });
}
for (const command of [
  "wg-quick up wg0",
  'bash -c "wg-quick up wg0"',
  'echo "$(wg-quick up wg0)"',
  "sudo wg-quick up wg0",
  "timeout 30 wg-quick up wg0",
]) {
  let rejected = false;
  try {
    await before(s2, "bash", { command });
  } catch (error) {
    rejected = error?.__vpnGate === true;
  }
  assert.ok(rejected, `command position not enforced for: ${command}`);
}

// ---- V2 subagent tool is gated too ----------------------------------------
const s3 = "ses_vpn_subagent";
await user(s3, "deploy wireguard on 203.0.113.10");
const v2Workers = [];
const v2Models = new Set();
for (const [name, model] of Object.entries(WORKER_MODELS)) {
  if (v2Models.has(model)) continue;
  v2Models.add(model);
  v2Workers.push(name);
  if (v2Workers.length === 4) break;
}
assert.equal(v2Workers.length, 4, "need four distinct models for the quorum test");
for (const worker of v2Workers) {
  const out = await before(s3, "subagent", { agent: worker, prompt: "Target: 203.0.113.10" });
  assert.equal(out.args.background, undefined, `V2 subagent stays background-native (${worker})`);
  assert.ok(out.args.prompt.includes("JOB:"), `JOB for subagent ${worker}`);
}

// ---- overlay + model map --------------------------------------------------
function stripComments(text) {
  return text
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .replace(/(^|[^:"'])\/\/.*$/gm, "$1");
}
function stripTrailingCommas(text) {
  return text.replace(/,\s*([}\]])/g, "$1");
}
const overlay = path.join(ROOT, "persona", "opencode.vpn.jsonc");
const config = JSON.parse(stripTrailingCommas(stripComments(fs.readFileSync(overlay, "utf8"))));
assert.equal(config.default_agent, "vpn-lead", "default_agent is vpn-lead");
assert.equal(config.username, "vpn", "username is vpn");
assert.ok(
  (config.plugin || []).some((entry) => String(entry).includes("vpn-orchestrator.js")),
  "overlay loads the vpn gate",
);
assert.ok(
  (config.instructions || []).some((entry) => String(entry).includes("vpn-deliverable-mandate.md")),
  "overlay loads the vpn deliverable mandate for boss + workers",
);
const skillPaths = (Array.isArray(config.skills) ? config.skills : config.skills?.paths || []).map(
  (entry) => String(entry).replace(/\\/g, "/"),
);
assert.ok(
  skillPaths.some((entry) => entry.endsWith("/.opencode/skills-vpn")),
  "overlay registers the vpn-only skill shelf",
);
assert.ok(
  !skillPaths.some((entry) => /\/\.opencode\/skills\/?$/.test(entry)),
  "overlay must not register the full shared skill shelf",
);
const curatedSkills = [
  "enterprise-vpn-attack",
  "network-assassin",
  "recon",
  "payload-mutator",
  "evasion-expert",
  "scope",
  "security-reporting",
  "cloud-audit",
  "container-security",
  "offensive-linux-privesc",
];
for (const name of curatedSkills) {
  assert.ok(
    skillPaths.some((entry) => entry.endsWith(`/.opencode/skills/${name}`)),
    `curated skill missing: ${name}`,
  );
}
const builderSkill = path.join(ROOT, ".opencode", "skills-vpn", "vpn-config-builder", "SKILL.md");
assert.ok(fs.existsSync(builderSkill), "vpn-config-builder skill file exists");
assert.match(
  fs.readFileSync(builderSkill, "utf8"),
  /^---\r?\nname: vpn-config-builder\r?\n/,
  "vpn-config-builder frontmatter name matches folder",
);
const installedSkills = [
  "3x-ui-setup",
  "homelab-wireguard-vpn",
  "networking",
  "routeros-vpn",
  "tailscale-vpn-coexist",
  "vpn",
  "vpnopsnyx",
  "vpn-setup",
  "vpn-tunnel-forensics",
  "wireguard",
  "x-ui-deploy",
];
const shelf = path.join(ROOT, ".opencode", "skills-vpn");
for (const name of installedSkills) {
  const skillFile = path.join(shelf, name, "SKILL.md");
  assert.ok(fs.existsSync(skillFile), `installed skill missing: ${name}`);
  assert.match(
    fs.readFileSync(skillFile, "utf8"),
    new RegExp(`^---\\r?\\nname: ${name}\\r?\\n`),
    `installed skill frontmatter mismatch: ${name}`,
  );
}
const shelfDirs = fs
  .readdirSync(shelf, { withFileTypes: true })
  .filter((entry) => entry.isDirectory() && fs.existsSync(path.join(shelf, entry.name, "SKILL.md")))
  .map((entry) => entry.name)
  .sort();
assert.deepEqual(
  shelfDirs,
  ["3x-ui-setup", "homelab-wireguard-vpn", "networking", "routeros-vpn", "tailscale-vpn-coexist", "vpn", "vpn-config-builder", "vpn-setup", "vpn-tunnel-forensics", "vpnopsnyx", "wireguard", "x-ui-deploy"].sort(),
  "vpn shelf contains exactly the curated skills",
);
const mcp = config.mcp || {};
assert.equal(mcp["dns-security-mcp"]?.type, "local", "dns mcp is local");
assert.equal(mcp["dns-security-mcp"]?.enabled, false, "dns mcp is paused by default");
assert.ok(
  (mcp["dns-security-mcp"]?.command || []).some((entry) => String(entry).includes("dns-security-mcp")),
  "dns mcp command is wired",
);
assert.equal(mcp.fetch?.type, "local", "fetch mcp is local");
assert.equal(mcp.fetch?.enabled, false, "fetch mcp is paused by default");
assert.ok(
  (mcp.fetch?.command || []).some((entry) => String(entry).includes("mcp-server-fetch")),
  "fetch mcp command is wired",
);
const launcher = fs.readFileSync(path.join(ROOT, "opencode.sh"), "utf8");
assert.match(launcher, /MCP_NAMES=\(dns-security-mcp fetch\)/, "launcher supports vpn MCP opt-in");
assert.match(launcher, /-MCPOnly dns,fetch/, "launcher documents vpn MCP opt-in");
for (const banned of [
  "cve-mcp",
  "darknet-mcp-server",
  "osint-mcp-server",
  "supply-chain-mcp-server",
  "operant-mcp",
  "badchars-hackbrowser-mcp",
]) {
  assert.equal(mcp[banned], undefined, `hacker MCP leaked into vpn overlay: ${banned}`);
}
assert.equal(config.permission?.["dns-security-mcp_*"], "allow", "dns mcp permission");
assert.equal(config.permission?.["fetch_*"], "allow", "fetch mcp permission");
assert.equal(config.agent?.["vpn-lead"]?.mode, "primary", "vpn-lead is primary");
assert.ok(
  String(config.agent?.["vpn-lead"]?.prompt || "").includes("agent/vpn-lead.md"),
  "vpn-lead prompt is wired",
);
assert.equal(WORKER_MODELS?.["vpn-lead"], undefined, "boss is not a worker");
for (const [name, agent] of Object.entries(config.agent || {})) {
  if (["title", "compaction", "vpn-lead"].includes(name)) continue;
  if (!agent || typeof agent.model !== "string") continue;
  assert.equal(WORKER_MODELS[name], agent.model, `model map drift: ${name}`);
}
for (const [name, model] of Object.entries(WORKER_MODELS)) {
  assert.ok(config.agent?.[name], `worker missing from overlay: ${name}`);
  assert.equal(config.agent[name].model, model, `model drift: ${name}`);
}

const gateLog = path.join(TEST_LOG_DIR, "vpn-dispatch-gate.jsonl");
assert.ok(fs.existsSync(gateLog), "gate events written to the isolated log");
assert.ok(fs.readFileSync(gateLog, "utf8").includes('"event":"classify"'), "classify event logged");
const prodLogSizeAfter = fs.existsSync(PROD_LOG) ? fs.statSync(PROD_LOG).size : -1;
assert.equal(prodLogSizeAfter, PROD_LOG_SIZE, "test must not write the production gate log");

fs.rmSync(TEST_LOG_DIR, { recursive: true, force: true });
fs.rmSync(TEST_STATE_DIR, { recursive: true, force: true });

console.log("PASS vpn dispatch gate: classification + quorum + overlay + map sync");
