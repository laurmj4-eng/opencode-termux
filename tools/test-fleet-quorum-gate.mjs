import assert from "node:assert/strict";

process.env.CYBERSTRIKE_PERSONA = "default";
delete process.env.CYBERSTRIKE_DISPATCH_GATE;

const mod = await import("../plugin/fleet-quorum-gate.js");
const plugin = mod.default;
assert.equal(typeof plugin, "function", "default export must be a function");
const hooks = await plugin({ client: undefined });
assert.ok(hooks["chat.params"], "chat.params hook missing");
assert.ok(hooks["chat.message"], "chat.message hook missing");
assert.ok(hooks["tool.execute.before"], "tool.execute.before hook missing");
assert.ok(hooks["experimental.chat.system.transform"], "system transform hook missing");

async function user(sessionID, text, agent = "web-lead") {
  const output = { message: { role: "user" }, parts: [{ type: "text", text }] };
  await hooks["chat.message"]({ sessionID, agent }, output);
  return output;
}

async function system(sessionID, agent = "web-lead") {
  const output = { system: [] };
  await hooks["experimental.chat.system.transform"]({ sessionID, agent }, output);
  return output.system.join("\n");
}

async function before(sessionID, tool, args, agent = "web-lead") {
  const output = { args };
  await hooks["tool.execute.before"]({ tool, sessionID, agent, callID: `call_${Math.random().toString(36).slice(2)}` }, output);
  return output;
}

let sessionCounter = 0;
function newSession(prefix) {
  sessionCounter += 1;
  return `${prefix}-${Date.now()}-${sessionCounter}`;
}

const workers = [
  "big-pickle-ops",
  "flint-v1-1-ops",
  "mimo-v2-6-flash-ops",
  "nemotron-3-5-lightning-ops",
];

// 1. edit blocked before any dispatch.
const s1 = newSession("quorum-edit-blocked");
await user(s1, "build the gate");
await assert.rejects(
  () => before(s1, "edit", { filePath: "test.txt", content: "x" }),
  /FLEET-QUORUM-GATE/,
);

// 2. dispatch four distinct workers forces background and unlocks edit.
const s2 = newSession("quorum-dispatch-4");
await user(s2, "build the gate");
for (const worker of workers) {
  const out = await before(s2, "task", { subagent_type: worker, prompt: "build the gate", background: false });
  assert.equal(out.args.background, true, `background forced for ${worker}`);
}
await before(s2, "skill", { name: "customize-opencode" });
await before(s2, "jev_decide", {});
await before(s2, "edit", { filePath: "test.txt", content: "x" });

// 3. duplicate model before quorum is rejected.
const s3 = newSession("quorum-duplicate");
await user(s3, "build the gate");
await before(s3, "task", { subagent_type: "big-pickle-ops", prompt: "build the gate", background: false });
await assert.rejects(
  () => before(s3, "task", { subagent_type: "big-pickle-ops", prompt: "build the gate", background: false }),
  /FLEET-QUORUM-GATE/,
);

// 4. read-only bash allowed before quorum; mutating bash blocked.
const s4 = newSession("quorum-bash");
await user(s4, "build the gate");
await before(s4, "bash", { command: "Get-Content notes.txt" });
await assert.rejects(
  () => before(s4, "bash", { command: "Set-Content notes.txt" }),
  /FLEET-QUORUM-GATE/,
);
await assert.rejects(
  () => before(s4, "bash", { command: "Get-Content notes.txt > out.txt" }),
  /FLEET-QUORUM-GATE/,
);

// 5. task result envelope does not reset an earned quorum.
const s5 = newSession("quorum-task-result");
await user(s5, "build the gate");
for (const worker of workers) {
  await before(s5, "task", { subagent_type: worker, prompt: "build the gate", background: false });
}
await before(s5, "skill", { name: "customize-opencode" });
await before(s5, "jev_decide", {});
await user(s5, '<task id="t1" state="completed">done</task>');
await before(s5, "edit", { filePath: "test.txt", content: "x" });

// 6. [SOLO] bypasses the gate for that turn.
const s6 = newSession("quorum-solo");
await user(s6, "[SOLO] build the gate");
await before(s6, "edit", { filePath: "test.txt", content: "x" });

// 7. non-boss agents are not gated.
const s7 = newSession("quorum-nonboss");
await user(s7, "build the gate", "web-app");
await before(s7, "edit", { filePath: "test.txt", content: "x" });

// 8. boss system transform carries a quorum status line.
const s8 = newSession("quorum-system");
await user(s8, "build the gate");
const sys = await system(s8, "web-lead");
assert.ok(sys.includes("FLEET-QUORUM-GATE"));
assert.ok(sys.includes("dispatches="));

// 9. unknown worker before quorum is rejected.
const s9 = newSession("quorum-unknown");
await user(s9, "build the gate");
await assert.rejects(
  () => before(s9, "task", { subagent_type: "unknown-worker", prompt: "build the gate", background: false }),
  /FLEET-QUORUM-GATE/,
);

// 10. boss agent dispatch is rejected.
const s10 = newSession("quorum-boss");
await user(s10, "build the gate");
await assert.rejects(
  () => before(s10, "task", { subagent_type: "web-lead", prompt: "build the gate", background: false }),
  /FLEET-QUORUM-GATE/,
);

console.log("PASS fleet quorum gate test: edit-block, four-distinct, duplicate, bash, task-result, solo, non-boss, system, unknown, boss");
