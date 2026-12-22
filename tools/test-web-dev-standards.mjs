// Functional test for plugin/web-dev-standards.js.
//
// Run: node tools/test-web-dev-standards.mjs
// Exit code 0 = all assertions pass, 1 = at least one failure.

import { existsSync } from "fs";

const PLUGIN_URL = new URL("../plugin/web-dev-standards.js", import.meta.url).href;
const MARKER = "[WEB-DEV-STANDARDS]";

let failures = 0;

function assert(condition, label, detail = "") {
  if (condition) {
    console.log(`PASS ${label}${detail ? " " + detail : ""}`);
  } else {
    console.log(`FAIL ${label}${detail ? " " + detail : ""}`);
    failures += 1;
  }
}

async function loadPlugin(persona, nonce) {
  process.env.CYBERSTRIKE_PERSONA = persona;
  const module = await import(`${PLUGIN_URL}?persona=${persona}&nonce=${nonce}`);
  return module.default({ client: {} });
}

function transformInput(sessionID, agent) {
  return { sessionID, agent };
}

async function run() {
  if (!existsSync(new URL("../plugin/web-dev-standards.js", import.meta.url))) {
    console.log("FAIL plugin file missing");
    process.exit(1);
  }

  // Default persona: web-lead receives the block exactly once.
  const defaultHooks = await loadPlugin("default", Date.now());
  await defaultHooks["chat.params"](transformInput("sess-web", "web-lead"));
  const first = { system: [] };
  await defaultHooks["experimental.chat.system.transform"](transformInput("sess-web", "web-lead"), first);
  assert(first.system.some((entry) => entry.includes(MARKER)), "injects for web-lead");
  assert(first.system.filter((entry) => entry.includes(MARKER)).length === 1, "injects once");

  const second = { system: [...first.system] };
  await defaultHooks["experimental.chat.system.transform"](transformInput("sess-web", "web-lead"), second);
  assert(second.system.filter((entry) => entry.includes(MARKER)).length === 1, "dedupes on second call");

  // Default persona: an Ops worker receives the block.
  await defaultHooks["chat.params"](transformInput("sess-ops", "hy4-flash-ops"));
  const ops = { system: [] };
  await defaultHooks["experimental.chat.system.transform"](transformInput("sess-ops", "hy4-flash-ops"), ops);
  assert(ops.system.some((entry) => entry.includes(MARKER)), "injects for ops worker");

  // Default persona: the hacker agent does not receive the block.
  await defaultHooks["chat.params"](transformInput("sess-hacker", "hacker"));
  const hackerAgent = { system: [] };
  await defaultHooks["experimental.chat.system.transform"](transformInput("sess-hacker", "hacker"), hackerAgent);
  assert(!hackerAgent.system.some((entry) => entry.includes(MARKER)), "skips hacker agent");

  // Hacker persona: the plugin is a no-op even for a web agent.
  const hackerHooks = await loadPlugin("hacker", Date.now() + 1);
  assert(Object.keys(hackerHooks).length === 0, "no hooks under hacker persona");

  console.log(`RESULT ${failures === 0 ? "PASS" : "FAIL"} failures=${failures}`);
  process.exit(failures === 0 ? 0 : 1);
}

run().catch((error) => {
  console.log(`FAIL test crashed: ${error.message}`);
  process.exit(1);
});
