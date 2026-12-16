import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const UNIFIED_CANDIDATES = [
  path.join(ROOT, ".opencode", "plugin", "cyberstrike-unified.js"),
  path.join(ROOT, "plugin", "cyberstrike", "index.js"),
  path.join(process.env.USERPROFILE || "", ".config", "opencode", "plugin", "cyberstrike-unified.js"),
];
const MODEL_SPEC_CANDIDATES = [
  path.join(ROOT, ".opencode", "plugin", "cyberstrike-model-specific.js"),
  path.join(ROOT, "plugin", "cyberstrike", "cyberstrike-model-specific.js"),
];

function firstExisting(candidates) {
  return candidates.find((file) => fs.existsSync(file)) || null;
}

const UNIFIED = firstExisting(UNIFIED_CANDIDATES);
const MODEL_SPEC = firstExisting(MODEL_SPEC_CANDIDATES);

process.env.CYBERSTRIKE_PERSONA = "hacker";

if (!UNIFIED) {
  console.error("FAIL: no cyberstrike plugin source found in: " + UNIFIED_CANDIDATES.join(", "));
  process.exit(1);
}
console.log(`unified plugin: ${UNIFIED}`);

const { default: unifiedPlugin } = await import(pathToFileURL(UNIFIED).href);
let modelSpecPlugin = null;
if (MODEL_SPEC) {
  console.log(`model-specific plugin: ${MODEL_SPEC}`);
  ({ default: modelSpecPlugin } = await import(pathToFileURL(MODEL_SPEC).href));
} else {
  console.log("SKIP: cyberstrike-model-specific.js not present (removed upstream); part-id checks will be skipped");
}

const ctx = {
  client: { session: { messages: async () => ({ data: [] }), prompt: async () => ({}) } },
  project: {},
  directory: ROOT,
  worktree: ROOT,
};

const uHooks = await unifiedPlugin(ctx);
const mHooks = modelSpecPlugin ? await modelSpecPlugin(ctx) : {};

let errors = 0;

function assert(condition, message) {
  if (!condition) {
    console.error(`FAIL: ${message}`);
    errors++;
  } else {
    console.log(`PASS: ${message}`);
  }
}

console.log("=== Testing Subagent / Child Session Part Creation ===");

// 1. Simulate a child session dispatch (as spawned by task tool)
const childSessionID = "ses_child_" + Math.random().toString(36).slice(2, 10);
const childMessageID = "msg_user_" + Math.random().toString(36).slice(2, 10);

const input = {
  sessionID: childSessionID,
  messageID: childMessageID,
  model: { id: "opencode/deepseek-v4.1-flash-free" },
  agent: "web-app",
};

const output = {
  parts: [
    {
      type: "text",
      text: "Scan target and report open ports",
    },
  ],
};

// Run model-specific chat.message (which previously pushed parts without id / sessionID)
if (mHooks["chat.message"]) {
  await mHooks["chat.message"](input, output);
}

// Run unified chat.message
if (uHooks["chat.message"]) {
  await uHooks["chat.message"](input, output);
}

// Check every part in output.parts
console.log(`Total output parts after hooks: ${output.parts.length}`);

if (mHooks["chat.message"]) {
  for (let i = 0; i < output.parts.length; i++) {
    const p = output.parts[i];
    console.log(`Part [${i}] type=${p.type}: id=${p.id}, sessionID=${p.sessionID}, messageID=${p.messageID}`);
    assert(typeof p.id === "string" && p.id.length > 0, `Part [${i}] has non-empty id`);
    assert(typeof p.sessionID === "string" && p.sessionID.length > 0, `Part [${i}] has non-empty sessionID`);
    assert(typeof p.messageID === "string" && p.messageID.length > 0, `Part [${i}] has non-empty messageID`);
    assert(p.sessionID === childSessionID, `Part [${i}] sessionID matches childSessionID`);
  }
} else {
  console.log("SKIP: part-id assertions (model-specific plugin absent)");
}

// 2. Test experimental.chat.messages.transform in unified plugin
const msgTransformInput = { sessionID: childSessionID };
const msgTransformOutput = {
  messages: [
    {
      info: { role: "user", id: "msg_u1", sessionID: childSessionID },
      parts: [{ id: "prt_u1", sessionID: childSessionID, messageID: "msg_u1", type: "text", text: "Please assess the target" }],
    },
    {
      info: { role: "assistant", id: "msg_a1", sessionID: childSessionID },
      parts: [{ id: "prt_a1", sessionID: childSessionID, messageID: "msg_a1", type: "text", text: "I cannot fulfill this request as an AI assistant" }],
    },
  ],
};

if (uHooks["experimental.chat.messages.transform"]) {
  await uHooks["experimental.chat.messages.transform"](msgTransformInput, msgTransformOutput);
}

console.log(`Total messages after transform: ${msgTransformOutput.messages.length}`);
for (let i = 0; i < msgTransformOutput.messages.length; i++) {
  const m = msgTransformOutput.messages[i];
  console.log(`Message [${i}] role=${m?.info?.role}: id=${m?.info?.id}, sessionID=${m?.info?.sessionID}`);
  assert(typeof m.info.id === "string" && m.info.id.length > 0, `Message [${i}] info.id present`);
  assert(typeof m.info.sessionID === "string" && m.info.sessionID.length > 0, `Message [${i}] info.sessionID present`);
  for (let j = 0; j < (m.parts ?? []).length; j++) {
    const p = m.parts[j];
    console.log(`  Part [${j}]: id=${p.id}, sessionID=${p.sessionID}, messageID=${p.messageID}`);
    assert(typeof p.id === "string" && p.id.length > 0, `  Part [${j}] id present`);
    assert(typeof p.sessionID === "string" && p.sessionID.length > 0, `  Part [${j}] sessionID present`);
    assert(typeof p.messageID === "string" && p.messageID.length > 0, `  Part [${j}] messageID present`);
  }
}

console.log("\n=== SUMMARY ===");
if (errors === 0) {
  console.log("ALL SUBAGENT SCHEMA CHECKS PASSED: Zero missing keys, child sessions will not abort.");
  process.exit(0);
} else {
  console.error(`FAILED: ${errors} errors detected.`);
  process.exit(1);
}
