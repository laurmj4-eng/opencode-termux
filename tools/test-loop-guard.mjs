import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

process.env.CYBERSTRIKE_PERSONA = (process.env.CYBERSTRIKE_PERSONA || "hacker").trim();

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const REPO_PLUGIN = path.join(ROOT, ".opencode", "plugin", "cyberstrike-unified.js");
const LIVE_PLUGIN = path.join(process.env.USERPROFILE || "", ".config", "opencode", "plugin", "cyberstrike-unified.js");
const PLUGIN = process.env.PLUGIN || REPO_PLUGIN;

if (!fs.existsSync(PLUGIN)) {
  console.error(`plugin not found: ${PLUGIN}`);
  process.exit(2);
}

const src = fs.readFileSync(PLUGIN, "utf8");
const hasGuard = src.includes("function guardLoop") && src.includes("BLOCK_THRESHOLD");

console.log(`plugin      : ${PLUGIN}`);
console.log(`guardLoop   : ${hasGuard ? "present" : "MISSING"}`);
if (fs.existsSync(LIVE_PLUGIN)) {
  console.log(`live deployed: ${fs.readFileSync(LIVE_PLUGIN, "utf8") === src ? "matches this file" : "DIFFERS - launcher re-copies at next start"}`);
}

const { default: plugin } = await import(pathToFileURL(PLUGIN).href);

const hooks = await plugin({
  client: { session: { messages: async () => ({ data: [] }), prompt: async () => ({}) } },
  project: {},
  directory: ROOT,
  worktree: ROOT,
});

const before = hooks["tool.execute.before"];
let failed = 0;

async function call(tool, args) {
  try {
    await before({ tool, sessionID: "ses_loop_test", callID: `call_${Math.random().toString(36).slice(2)}` }, { args });
    return false;
  } catch (e) {
    return String(e.message || e).includes("[LOOP-BLOCKED]");
  }
}

function check(label, got, want) {
  const ok = got === want;
  if (!ok) failed++;
  console.log(`${ok ? "PASS" : "FAIL"}  ${label.padEnd(46)} blocked=${got} expected=${want}`);
}

// 1. Same command repeated: 3 allowed, 4th blocked.
const cmd = { command: "nmap -sV -p 445 10.0.0.5" };
const seq = [];
for (let i = 0; i < 4; i++) seq.push(await call("bash", cmd));
check("same command x4 -> blocks on 4th", seq.join(","), "false,false,false,true");

// 2. Exempt tools are never blocked, no matter how often they repeat.
let exemptBlocked = 0;
for (let i = 0; i < 6; i++) exemptBlocked += (await call("write", { filePath: "C:/tmp/repeat.txt", content: "x" })) ? 1 : 0;
check("write x6 -> never blocked", exemptBlocked, 0);

// 3. Interleaved A/B/C: each is blocked on its own 4th occurrence.
const keys = [
  { command: "curl.exe -s https://probe.example/one" },
  { command: "curl.exe -s https://probe.example/two" },
  { command: "curl.exe -s https://probe.example/three" },
];
const order = [0, 1, 2, 0, 1, 2, 0, 1, 2, 0, 1, 2];
let firstBlockedAt = -1;
let blockCount = 0;
for (let i = 0; i < order.length; i++) {
  const blocked = await call("bash", keys[order[i]]);
  if (blocked) {
    blockCount++;
    if (firstBlockedAt === -1) firstBlockedAt = i + 1;
  }
}
check("interleaved A/B/C -> 3 blocks", blockCount, 3);
check("interleaved -> first block on call", firstBlockedAt, 10);

// 4. Distinct targets are never conflated.
let distinctBlocked = 0;
for (let i = 0; i < 4; i++) {
  distinctBlocked += (await call("bash", { command: `curl.exe -s https://probe.example/distinct-${i}` })) ? 1 : 0;
}
check("4 distinct URLs -> no block", distinctBlocked, 0);

console.log(hasGuard ? "" : "\nVERDICT: FAIL - guardLoop not found in this build");
if (!hasGuard) process.exit(1);
console.log(failed === 0 ? "VERDICT: PASS" : `VERDICT: FAIL (${failed} case(s))`);
process.exit(failed === 0 ? 0 : 1);
