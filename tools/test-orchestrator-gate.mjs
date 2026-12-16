import assert from "node:assert/strict";

process.env.CYBERSTRIKE_PERSONA = "default";

const { default: plugin } = await import("../plugin/default-orchestrator.js");
const hooks = await plugin({ client: undefined });

assert.ok(hooks["tool.execute.before"], "tool.execute.before hook missing");
assert.ok(
  hooks["experimental.chat.system.transform"],
  "experimental.chat.system.transform hook missing",
);

const args = {
  description: "Probe",
  prompt: "Target: https://example.test",
  subagent_type: "web-app",
  background: true,
};
const output = { args };
await hooks["tool.execute.before"](
  { tool: "task", sessionID: "ses_test", callID: "call_1" },
  output,
);

assert.match(output.args.prompt, /^\[SKILL\+JEV-GATE\]/);
assert.ok(output.args.prompt.includes("SKILL-GATE:"));
assert.ok(output.args.prompt.includes("JEV-GATE:"));
assert.ok(output.args.prompt.includes("REPORT-GATE:"));
assert.ok(output.args.prompt.includes("Target: https://example.test"));
assert.ok(output.args.prompt.includes("SKILL: <name|NONE>"));

await hooks["tool.execute.before"](
  { tool: "task", sessionID: "ses_test", callID: "call_2" },
  output,
);
const occurrences = output.args.prompt.split("[SKILL+JEV-GATE]").length - 1;
assert.equal(occurrences, 1, "gate must not be injected twice");

const bossSystem = { system: [] };
await hooks["experimental.chat.system.transform"](
  { sessionID: "ses_boss", agent: "web-lead" },
  bossSystem,
);
assert.ok(bossSystem.system.some((s) => s.includes("[SKILL+JEV-GATE]")));
assert.ok(bossSystem.system.some((s) => s.includes("[WEB-LEAD-ORCHESTRATION]")));

const workerSystem = { system: [] };
await hooks["experimental.chat.system.transform"](
  { sessionID: "ses_worker", agent: "web-app" },
  workerSystem,
);
assert.ok(workerSystem.system.some((s) => s.includes("[SKILL+JEV-GATE]")));
assert.ok(!workerSystem.system.some((s) => s.includes("[WEB-LEAD-ORCHESTRATION]")));

const nonGatedSystem = { system: [] };
await hooks["experimental.chat.system.transform"](
  { sessionID: "ses_explore", agent: "explore" },
  nonGatedSystem,
);
assert.ok(!nonGatedSystem.system.some((s) => s.includes("[SKILL+JEV-GATE]")));

const emptyArgs = { prompt: "" };
await hooks["tool.execute.before"](
  { tool: "task", sessionID: "ses_test" },
  { args: emptyArgs },
);
assert.equal(emptyArgs.prompt, "", "empty prompt must not be mutated");

// ---- native OpenCode max-step recovery (boss and worker sessions) ----------
const nativeText =
  "Maximum steps for this agent have been reached. The maximum number of steps allowed " +
  "for this task has been reached. Tools are disabled until next user input.";
const nativePrompts = [];
let nativeConversation = null;
const nativeClient = {
  session: {
    messages: async () => nativeConversation,
    prompt: async (args) => {
      nativePrompts.push(args);
      return {};
    },
  },
};
const nativeHooks = await plugin({ client: nativeClient });

function setNativeConversation(id, agent = "web-app", text = nativeText) {
  nativeConversation = {
    data: [
      { info: { role: "user", id: "usr_" + id }, parts: [{ type: "text", text: "finish it" }] },
      { info: { role: "assistant", id, agent }, parts: [{ type: "text", text }] },
    ],
  };
}

const nativeSession = "ses_native_step";
setNativeConversation("msg_native_1");
await nativeHooks.event({ event: { type: "session.idle", properties: { sessionID: nativeSession } } });
assert.equal(nativePrompts.length, 1, "native max-step sends a continuation");
assert.match(nativePrompts[0].body.parts[0].text, /Native step cap 1\/3/);
assert.equal(nativePrompts[0].body.agent, "web-app");

await nativeHooks.event({ event: { type: "session.idle", properties: { sessionID: nativeSession } } });
assert.equal(nativePrompts.length, 1, "same native message is deduped");

setNativeConversation("msg_native_2");
await nativeHooks.event({ event: { type: "session.idle", properties: { sessionID: nativeSession } } });
setNativeConversation("msg_native_3");
await nativeHooks.event({ event: { type: "session.idle", properties: { sessionID: nativeSession } } });
assert.equal(nativePrompts.length, 3, "native continuations are capped at three");

setNativeConversation("msg_native_4");
await nativeHooks.event({ event: { type: "session.idle", properties: { sessionID: nativeSession } } });
assert.equal(nativePrompts.length, 3, "fourth native max-step does not continue");

await nativeHooks["chat.message"](
  { sessionID: nativeSession, agent: "web-app" },
  { message: { role: "user" }, parts: [{ type: "text", text: "new task" }] },
);
setNativeConversation("msg_native_5");
await nativeHooks.event({ event: { type: "session.idle", properties: { sessionID: nativeSession } } });
assert.equal(nativePrompts.length, 4, "a real user message resets the native cap");

setNativeConversation("msg_native_done", "web-app", "[DONE] Maximum steps for this agent have been reached.");
await nativeHooks.event({ event: { type: "session.idle", properties: { sessionID: nativeSession } } });
assert.equal(nativePrompts.length, 4, "DONE wins over native max-step recovery");

const nativeAgentSession = "ses_native_agent_steps";
setNativeConversation("msg_native_agent_steps", "web-app", "Maximum agent steps reached before the tool calls could run.");
await nativeHooks.event({ event: { type: "session.idle", properties: { sessionID: nativeAgentSession } } });
assert.equal(nativePrompts.length, 5, "the API's 'maximum agent steps' wording is detected");

console.log(
  "PASS orchestrator gate: dispatch preamble + system injection + no duplicate + native max-step recovery",
);
