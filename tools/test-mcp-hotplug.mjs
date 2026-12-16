/**
 * Unit test for plugin/mcp-hotplug.js.
 *
 * Uses a mock opencode client, so it does not touch the live MCP server.
 * Run: node tools/test-mcp-hotplug.mjs
 */

import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import plugin from "../plugin/mcp-hotplug.js";

function makeClient(initial = {}) {
  const state = structuredClone(initial);
  return {
    state,
    mcp: {
      async status() {
        return { data: structuredClone(state) };
      },
      async add({ body }) {
        if (state[body.name] && state[body.name].registered) {
          throw new Error("MCP server already exists");
        }
        state[body.name] = { status: "disabled", registered: true };
        return { data: structuredClone(state) };
      },
      async connect({ path }) {
        if (!state[path.name]) throw new Error(`unknown server ${path.name}`);
        state[path.name] = { ...state[path.name], status: "connected" };
        return { data: true };
      },
      async disconnect({ path }) {
        if (!state[path.name]) throw new Error(`unknown server ${path.name}`);
        state[path.name] = { ...state[path.name], status: "disabled" };
        return { data: true };
      },
    },
  };
}

function toolCtx(dir) {
  return {
    sessionID: "test-session",
    messageID: "test-message",
    agent: "web-lead",
    directory: dir,
    worktree: dir,
    abort: new AbortController().signal,
    metadata() {},
    async ask() {},
  };
}

async function run(hooks, dir, args) {
  const raw = await hooks.tool.mcp_hotplug.execute(args, toolCtx(dir));
  return JSON.parse(raw);
}

const dir = mkdtempSync(join(tmpdir(), "mcp-hotplug-test-"));
const servers = {
  forma: {
    type: "local",
    command: ["npx", "-y", "-p", "forma-3d@0.4.2", "forma-3d-mcp"],
    enabled: false,
    timeout: 60000,
  },
};
const client = makeClient({ forma: { status: "disabled" } });
const hooks = await plugin({ client, directory: dir, worktree: dir });
hooks.config({ mcp: servers });

try {
  const list = await run(hooks, dir, { action: "list" });
  assert.equal(list.ok, true);
  assert.equal(list.servers.forma.status, "disabled");

  assert.equal((await run(hooks, dir, { action: "status", name: "forma" })).status, "disabled");
  assert.equal((await run(hooks, dir, { action: "status", name: "nope" })).status, "unknown");

  const enabled = await run(hooks, dir, { action: "enable", name: "forma" });
  assert.equal(enabled.ok, true);
  assert.equal(enabled.before, "disabled");
  assert.equal(enabled.after, "connected");

  const enabledAgain = await run(hooks, dir, { action: "enable", name: "forma" });
  assert.equal(enabledAgain.ok, true);
  assert.equal(enabledAgain.note, "already-connected");

  const disabled = await run(hooks, dir, { action: "disable", name: "forma" });
  assert.equal(disabled.ok, true);
  assert.equal(disabled.before, "connected");
  assert.equal(disabled.after, "disabled");

  const disabledAgain = await run(hooks, dir, { action: "disable", name: "forma" });
  assert.equal(disabledAgain.ok, true);
  assert.equal(disabledAgain.note, "already-disabled");

  const unknown = await run(hooks, dir, { action: "enable", name: "nope" });
  assert.equal(unknown.ok, false);
  assert.equal(unknown.code, "MCP_UNKNOWN_SERVER");

  const noName = await run(hooks, dir, { action: "status" });
  assert.equal(noName.ok, false);
  assert.equal(noName.code, "MCP_NAME_REQUIRED");

  // SDK error envelopes must surface as MCP_API_ERROR, not success.
  const healthyStatus = client.mcp.status;
  client.mcp.status = async () => ({ error: { message: "status exploded" } });
  const failedList = await run(hooks, dir, { action: "list" });
  assert.equal(failedList.ok, false);
  assert.equal(failedList.code, "MCP_API_ERROR");
  assert.match(failedList.message, /status exploded/);
  client.mcp.status = healthyStatus;

  // Duplicate add must not block connect (already-registered server case).
  client.mcp.add = async () => {
    throw new Error("MCP server already exists");
  };
  const duplicate = await run(hooks, dir, { action: "enable", name: "forma" });
  assert.equal(duplicate.ok, true);
  assert.equal(duplicate.after, "connected");
  assert.match(duplicate.add_error, /already exists/i);

  // Disconnect failure must surface a stable code and preserve state.
  client.mcp.disconnect = async () => {
    throw new Error("disconnect refused");
  };
  const failedDisable = await run(hooks, dir, { action: "disable", name: "forma" });
  assert.equal(failedDisable.ok, false);
  assert.equal(failedDisable.code, "MCP_DISABLE_FAILED");
  assert.equal(failedDisable.after, "connected");

  // Disconnect failure plus a status map that omits the name must also fail
  // closed; the old logic treated after=unknown as success.
  client.mcp.status = async () => ({ data: {} });
  const failedMissing = await run(hooks, dir, { action: "disable", name: "forma" });
  assert.equal(failedMissing.ok, false);
  assert.equal(failedMissing.code, "MCP_DISABLE_FAILED");
  assert.equal(failedMissing.after, "unknown");
  assert.match(failedMissing.disconnect_error, /refused/);

  console.log("PASS mcp-hotplug test: list, status, enable, disable, idempotency, unknown, no-name, duplicate-add, disconnect-failure, sdk-error-envelope, disconnect-missing-status");
} finally {
  rmSync(dir, { recursive: true, force: true });
}
