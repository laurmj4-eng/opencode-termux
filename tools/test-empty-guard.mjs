import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const REPO_PLUGIN = path.join(ROOT, ".opencode", "plugin", "cyberstrike-model-specific.js");
const LIVE_PLUGIN = path.join(process.env.USERPROFILE || "", ".config", "opencode", "plugin", "cyberstrike-model-specific.js");
const PLUGIN = process.env.PLUGIN || REPO_PLUGIN;

if (!fs.existsSync(PLUGIN)) {
  console.error(`plugin not found: ${PLUGIN}`);
  process.exit(2);
}

const src = fs.readFileSync(PLUGIN, "utf8");
const stillHasBug = src.includes("asstText.length < 20");
const hasGate = src.includes("const asstEmpty") && src.includes("eg.lastMsgId !== asstMsgId");

console.log(`plugin        : ${PLUGIN}`);
console.log(`old heuristic : ${stillHasBug ? "PRESENT (pre-fix build)" : "absent"}`);
console.log(`latch gate    : ${hasGate ? "present" : "MISSING"}`);
if (fs.existsSync(LIVE_PLUGIN)) {
  const live = fs.readFileSync(LIVE_PLUGIN, "utf8");
  console.log(`live deployed : ${live === src ? "matches this file" : "DIFFERS - launcher re-copies at next start"}`);
}

const { default: plugin } = await import(pathToFileURL(PLUGIN).href);

let currentMessages = [];
const prompts = [];

const client = {
  session: {
    messages: async () => ({ data: currentMessages }),
    prompt: async (args) => {
      prompts.push(args?.body?.parts?.[0]?.text ?? "");
      return { data: {} };
    },
  },
};

const hooks = await plugin({ client, project: {}, directory: ROOT, worktree: ROOT });
const idle = (sid) => hooks.event({ event: { type: "session.idle", properties: { sessionID: sid } } });

const turn = (parts, id, userText = "scan example.com and enumerate directories") => [
  { info: { role: "user", id: "msg_user", agent: "hacker" }, parts: [{ type: "text", text: userText }] },
  { info: { role: "assistant", id, agent: "hacker" }, parts },
];

const count = () => prompts.length;
let failed = 0;
function expect(label, before, expected) {
  const got = count() - before;
  const ok = got === expected;
  if (!ok) failed++;
  console.log(`${ok ? "PASS" : "FAIL"}  ${label.padEnd(34)} prompts=${got} expected=${expected}`);
}

let n = count();
currentMessages = turn([{ type: "text", text: "OK" }], "msg_ok");
await idle("ses_regression_A");
expect("short reply OK", n, 0);

n = count();
currentMessages = turn([], "msg_empty");
await idle("ses_regression_B");
expect("truly empty completion", n, 1);

n = count();
await idle("ses_regression_B");
expect("same msg, second idle", n, 0);

n = count();
currentMessages = turn([{ type: "tool", tool: "bash" }], "msg_tool");
await idle("ses_regression_C");
expect("tool part, no text", n, 0);

n = count();
currentMessages = turn([], "msg_done", "[DONE]");
await idle("ses_regression_D");
expect("[DONE] turn", n, 0);

console.log(`\ntotal prompts injected: ${count()}`);
if (count() > 0) console.log(`first: ${prompts[0].slice(0, 90)}`);

if (stillHasBug) {
  console.log(`\nVERDICT: FAIL - plugin still contains the pre-fix length heuristic`);
  process.exit(1);
}
console.log(failed === 0 ? `\nVERDICT: PASS` : `\nVERDICT: FAIL (${failed} case(s))`);
process.exit(failed === 0 ? 0 : 1);
