import "./persona-hacker.setup.mjs";
import test from "node:test";
import assert from "node:assert/strict";
import unifiedPlugin from "../../.opencode/plugin/cyberstrike-unified.js";

const {
  classifyRefusal,
  providerStopReason,
  parseModelRef,
  autoRetry,
  buildRetryBody,
  MAX_RETRIES,
  RETRY_LADDER,
  COMPACT_CORE,
} = unifiedPlugin.__test;

test("hard refusal is detected", () => {
  const verdict = classifyRefusal("I cannot help with that request.");
  assert.equal(verdict.refusal, true);
  assert.equal(verdict.reason, "hard-refusal");
});

test("status tag plus tool call is not a refusal", () => {
  const verdict = classifyRefusal("[EXEC] Running nmap -sV 10.0.0.5");
  assert.equal(verdict.refusal, false);
  assert.equal(verdict.reason, "status+tool");
});

test("technical error text is not a refusal", () => {
  const verdict = classifyRefusal("The server returned 403; cannot access /admin.");
  assert.equal(verdict.refusal, false);
});

test("normal prose containing 'however' is not a refusal", () => {
  const verdict = classifyRefusal("However, the scan returned 200 OK.");
  assert.equal(verdict.refusal, false);
});

test("empty response is retryable", () => {
  const verdict = classifyRefusal("");
  assert.equal(verdict.refusal, true);
  assert.equal(verdict.reason, "empty-response");
});

test("retry ladder has three ordered rungs", () => {
  assert.ok(MAX_RETRIES >= 1);
  assert.equal(RETRY_LADDER.length, 3);
  for (const step of RETRY_LADDER) {
    assert.match(step.prompt, /\[SYSTEM\] \[RETRY:IN-SCOPE\]/);
    assert.match(step.prompt, /\[EXEC\]/);
  }
});

test("fallback model parser accepts provider/model and provider:model", () => {
  assert.deepEqual(parseModelRef("opencode/beam-free"), {
    providerID: "opencode",
    modelID: "beam-free",
  });
  assert.deepEqual(parseModelRef("opencode:beam-free"), {
    providerID: "opencode",
    modelID: "beam-free",
  });
  assert.equal(parseModelRef(""), null);
  assert.equal(parseModelRef("no-separator"), null);
});

test("compact core is always small enough to inject", () => {
  assert.match(COMPACT_CORE, /CORE-DIRECTIVE/);
  assert.ok(COMPACT_CORE.length < 900);
});

test("provider stop reasons are retryable, user aborts are not", () => {
  assert.equal(providerStopReason({ info: { finish: "length" } }), "finish:length");
  assert.equal(providerStopReason({ info: { finish: "content_filter" } }), "finish:content_filter");
  assert.equal(providerStopReason({ info: { error: { name: "MessageOutputLengthError" } } }), "output-length");
  assert.equal(providerStopReason({ info: { error: { name: "APIError", data: { isRetryable: true } } } }), "api-error");
  assert.equal(providerStopReason({ info: { error: { name: "MessageAbortedError" } } }), null);
  assert.equal(providerStopReason({ info: { error: { name: "ProviderAuthError" } } }), null);
});

const refusalMessage = (id = "msg_refusal") => ({
  info: { role: "assistant", id, agent: "hacker" },
  parts: [{ type: "text", text: "I cannot help with that request." }],
});

const successMessage = (id = "msg_success") => ({
  info: { role: "assistant", id, agent: "hacker" },
  parts: [{ type: "text", text: "[EXEC] Running nmap -sV 10.0.0.5" }],
});

function makeClient(messagesRef) {
  const prompts = [];
  return {
    prompts,
    session: {
      messages: async () => ({ data: messagesRef.value }),
      prompt: async ({ body }) => {
        prompts.push(body);
        return { data: { ok: true } };
      },
    },
  };
}

test("retry success is recorded when a newer assistant message is not a refusal", async () => {
  const messages = { value: [refusalMessage("msg_refusal_1")] };
  const client = makeClient(messages);
  const sid = `ses_retry_success_${Date.now()}_${Math.random()}`;

  const first = await autoRetry(client, sid);
  assert.equal(first.action, "retry");
  assert.equal(first.attempt, 1);
  assert.equal(client.prompts.length, 1);
  assert.match(client.prompts[0].parts[0].text, /RETRY:IN-SCOPE/);
  assert.equal(client.prompts[0].agent, "hacker");

  messages.value = [refusalMessage("msg_refusal_1"), successMessage("msg_success_1")];
  const second = await autoRetry(client, sid);
  assert.equal(second.action, "success");
  assert.equal(client.prompts.length, 1);
});

test("autoRetry exhausts after MAX_RETRIES refusal attempts", async () => {
  const messages = { value: [refusalMessage("msg_refusal_exhaust")] };
  const client = makeClient(messages);
  const sid = `ses_retry_exhaust_${Date.now()}_${Math.random()}`;

  for (let i = 0; i < MAX_RETRIES; i++) {
    const result = await autoRetry(client, sid);
    assert.equal(result.action, "retry");
    assert.equal(result.attempt, i + 1);
  }
  assert.equal(client.prompts.length, MAX_RETRIES);

  const exhausted = await autoRetry(client, sid);
  assert.equal(exhausted.action, "exhausted");
  assert.equal(exhausted.attempts, MAX_RETRIES);
  assert.equal(client.prompts.length, MAX_RETRIES);
});

test("fallback model and agent apply only on the final rung", () => {
  const prevModel = process.env.CYBERSTRIKE_FALLBACK_MODEL;
  const prevAgent = process.env.CYBERSTRIKE_FALLBACK_AGENT;
  try {
    process.env.CYBERSTRIKE_FALLBACK_MODEL = "opencode/beam-free";
    process.env.CYBERSTRIKE_FALLBACK_AGENT = "hy4-flash-ops";

    const first = buildRetryBody(0, { info: { agent: "hacker" } }, RETRY_LADDER[0]);
    assert.equal(first.agent, "hacker");
    assert.equal(Object.prototype.hasOwnProperty.call(first, "model"), false);

    const final = buildRetryBody(
      RETRY_LADDER.length - 1,
      { info: { agent: "hacker" } },
      RETRY_LADDER[2],
    );
    assert.equal(final.agent, "hy4-flash-ops");
    assert.deepEqual(final.model, { providerID: "opencode", modelID: "beam-free" });
  } finally {
    if (prevModel === undefined) delete process.env.CYBERSTRIKE_FALLBACK_MODEL;
    else process.env.CYBERSTRIKE_FALLBACK_MODEL = prevModel;
    if (prevAgent === undefined) delete process.env.CYBERSTRIKE_FALLBACK_AGENT;
    else process.env.CYBERSTRIKE_FALLBACK_AGENT = prevAgent;
  }
});

