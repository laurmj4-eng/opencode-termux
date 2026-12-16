// node --test plugin/fleet-telemetry.test.mjs
// P1.4 telemetry plugin contract tests. All sinks point at temp dirs; the live
// piso-evidence/fleet tree is never touched.

import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import plugin from "./fleet-telemetry.js";

const EVENT_ID_RE = /^[A-Za-z0-9._:-]+$/;

function tempDir() {
  return mkdtempSync(join(tmpdir(), "fleet-telemetry-"));
}

function useDir(dir, persona = "default") {
  process.env.FLEET_TELEMETRY_DIR = dir;
  process.env.CYBERSTRIKE_PERSONA = persona;
}

function lines(dir) {
  const raw = readFileSync(join(dir, "telemetry.jsonl"), "utf8");
  return raw.split("\n").filter(Boolean).map((line) => JSON.parse(line));
}

test("inert unless persona is default or hacker", async () => {
  useDir(tempDir(), "worker");
  const hooks = await plugin();
  assert.deepEqual(hooks, {});

  useDir(tempDir(), "hacker");
  const hackerHooks = await plugin();
  assert.equal(typeof hackerHooks.event, "function");
  assert.equal(typeof hackerHooks["tool.execute.before"], "function");
  assert.equal(typeof hackerHooks["tool.execute.after"], "function");
});

test("session.idle emits one canonical telemetry.event", async () => {
  const dir = tempDir();
  try {
    useDir(dir);
    const hooks = await plugin();
    await hooks.event({ event: { type: "session.idle", properties: { sessionID: "sess-1" } } });

    const records = lines(dir);
    assert.equal(records.length, 1);
    const rec = records[0];
    assert.equal(rec.event, "telemetry.event");
    assert.match(rec.event_id, EVENT_ID_RE);
    assert.ok(rec.event_id.startsWith("telemetry-sess-1-event-"));
    assert.ok(!Number.isNaN(Date.parse(rec.ts)));
    assert.equal(rec.data.session_id, "sess-1");
    assert.equal(rec.data.hook, "event");
    assert.equal(rec.data.status, "idle");
    assert.equal(rec.data.duration_ms, 0);
    assert.deepEqual(rec.data.args_redacted, {});
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("before and after emit one event each with redaction and duration", async () => {
  const dir = tempDir();
  try {
    useDir(dir);
    const hooks = await plugin();
    const long = "x".repeat(260);
    await hooks["tool.execute.before"](
      { tool: "bash", sessionID: "sess-2", callID: "call-9" },
      { args: { command: long, api_token: "SUPERSECRET", nested: { password: "hunter2" } } },
    );
    await hooks["tool.execute.after"](
      { tool: "bash", sessionID: "sess-2", callID: "call-9", args: { command: "echo ok" } },
      { title: "bash", output: "ok", metadata: {} },
    );

    const records = lines(dir);
    assert.equal(records.length, 2);
    for (const rec of records) {
      assert.equal(rec.event, "telemetry.event");
      assert.match(rec.event_id, EVENT_ID_RE);
      assert.equal(rec.data.session_id, "sess-2");
      assert.equal(rec.data.call_id, "call-9");
    }
    assert.equal(records[0].data.hook, "tool.execute.before");
    assert.equal(records[0].data.status, "before");
    assert.equal(records[0].data.args_redacted.api_token, "[REDACTED]");
    assert.equal(records[0].data.args_redacted.nested.password, "[REDACTED]");
    assert.equal(records[0].data.args_redacted.command.length, 200);
    assert.equal(records[1].data.hook, "tool.execute.after");
    assert.equal(records[1].data.status, "ok");
    assert.ok(records[1].data.duration_ms >= 0);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("idle + before + after emit three lines", async () => {
  const dir = tempDir();
  try {
    useDir(dir);
    const hooks = await plugin();
    await hooks.event({ event: { type: "session.idle", properties: { sessionID: "sess-3" } } });
    await hooks["tool.execute.before"]({ tool: "read", sessionID: "sess-3", callID: "c1" }, { args: {} });
    await hooks["tool.execute.after"]({ tool: "read", sessionID: "sess-3", callID: "c1", args: {} }, {});
    assert.equal(lines(dir).length, 3);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("malformed input never throws", async () => {
  const dir = tempDir();
  try {
    useDir(dir);
    const hooks = await plugin();
    const circular = {};
    circular.self = circular;
    await hooks.event(null);
    await hooks.event({ event: { type: "session.idle", properties: null } });
    await hooks["tool.execute.before"](null, null);
    await hooks["tool.execute.before"]({ tool: "x", sessionID: "s", callID: "c" }, { args: circular });
    await hooks["tool.execute.after"](undefined, undefined);
    assert.ok(true);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
