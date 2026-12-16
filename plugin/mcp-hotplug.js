/**
 * mcp_hotplug - enable/disable MCP servers in the running opencode server
 * without restarting the CLI.
 *
 * opencode loads `mcp` config at startup, but its HTTP API exposes:
 *   GET  /mcp                  -> status map
 *   POST /mcp                  -> add a server { name, config }
 *   POST /mcp/{name}/connect   -> connect
 *   POST /mcp/{name}/disconnect-> disconnect
 *
 * This plugin wraps those calls in a native tool. It only toggles servers that
 * are already defined in the merged `mcp` config; it never accepts a raw
 * command from the model.
 */

import { appendFileSync, mkdirSync } from "fs";
import { join } from "path";
import { tool } from "@opencode-ai/plugin";

const TOOL_NAME = "mcp_hotplug";
const LOG_DIR = ".opencode/logs";
const LOG_FILE = "mcp-hotplug.jsonl";

function rootOf(ctx, toolCtx) {
  return ctx?.directory || ctx?.worktree || toolCtx?.directory || process.cwd();
}

function log(ctx, toolCtx, entry) {
  try {
    const dir = join(rootOf(ctx, toolCtx), LOG_DIR);
    mkdirSync(dir, { recursive: true });
    appendFileSync(join(dir, LOG_FILE), JSON.stringify({ ts: new Date().toISOString(), ...entry }) + "\n");
  } catch {
    /* logging must never break a tool call */
  }
}

function dataOf(res) {
  if (res && typeof res === "object" && "error" in res && res.error) {
    const err = res.error;
    const message = typeof err === "string" ? err : err.message || JSON.stringify(err);
    throw new Error(message);
  }
  return res && typeof res === "object" && "data" in res ? res.data : res;
}

function statusOf(data, name) {
  const entry = data && typeof data === "object" ? data[name] : undefined;
  return entry && typeof entry === "object" && typeof entry.status === "string" ? entry.status : "unknown";
}

function result(payload) {
  return JSON.stringify(payload, null, 2);
}

function fail(code, message, extra = {}) {
  return result({ ok: false, code, message, ...extra });
}

export default async function mcpHotplug(ctx) {
  let servers = {};

  return {
    config(cfg) {
      if (cfg && cfg.mcp && typeof cfg.mcp === "object" && !Array.isArray(cfg.mcp)) {
        servers = cfg.mcp;
      }
    },

    tool: {
      [TOOL_NAME]: tool({
        description:
          "List, inspect, enable, or disable an MCP server in the running opencode server without restarting the CLI. " +
          "Only servers already defined in the merged mcp config can be enabled. " +
          "Use action=list first; enable/disable require name.",
        args: {
          action: tool.schema
            .enum(["list", "status", "enable", "disable"])
            .describe("list all MCP servers; status one; enable (add + connect) or disable (disconnect) one"),
          name: tool.schema
            .string()
            .optional()
            .describe("MCP server name from the merged mcp config (required for status/enable/disable)"),
        },

        async execute(args, toolCtx) {
          const action = args.action;
          const name = args.name;
          const started = Date.now();

          try {
            if (action === "list") {
              const res = await ctx.client.mcp.status();
              const data = dataOf(res) || {};
              log(ctx, toolCtx, { action, ok: true, servers: Object.keys(data) });
              return result({ ok: true, action, servers: data, elapsed_ms: Date.now() - started });
            }

            if (!name) {
              return fail("MCP_NAME_REQUIRED", "name is required for status, enable, and disable");
            }

            const statusRes = await ctx.client.mcp.status();
            const beforeMap = dataOf(statusRes) || {};
            const before = statusOf(beforeMap, name);

            if (action === "status") {
              log(ctx, toolCtx, { action, name, status: before });
              return result({ ok: true, action, name, status: before, elapsed_ms: Date.now() - started });
            }

            const config = servers[name];
            if (!config || typeof config !== "object") {
              log(ctx, toolCtx, { action, name, ok: false, code: "MCP_UNKNOWN_SERVER" });
              return fail("MCP_UNKNOWN_SERVER", `No MCP server named '${name}' in the merged mcp config`, {
                name,
                known: Object.keys(servers),
              });
            }

            if (action === "enable") {
              if (before === "connected") {
                log(ctx, toolCtx, { action, name, before, after: before, note: "already-connected" });
                return result({ ok: true, action, name, before, after: before, note: "already-connected" });
              }

              let addData = null;
              let addError = null;
              try {
                const addRes = await ctx.client.mcp.add({
                  body: { name, config: { ...config, enabled: true } },
                });
                addData = dataOf(addRes);
              } catch (e) {
                addError = e && e.message ? e.message : String(e);
              }

              let connectData = null;
              let connectError = null;
              try {
                connectData = dataOf(await ctx.client.mcp.connect({ path: { name } }));
              } catch (e) {
                connectError = e && e.message ? e.message : String(e);
              }

              const afterMap = dataOf(await ctx.client.mcp.status()) || {};
              const after = statusOf(afterMap, name);
              const ok = after === "connected";

              log(ctx, toolCtx, {
                action,
                name,
                before,
                after,
                ok,
                add_error: addError,
                add_status: addData ? statusOf(addData, name) : null,
                connect_error: connectError,
              });

              return result({
                ok,
                action,
                name,
                before,
                after,
                add: addData ? statusOf(addData, name) : null,
                add_error: addError,
                connect: connectData,
                connect_error: connectError,
                elapsed_ms: Date.now() - started,
                ...(ok ? {} : { code: "MCP_ENABLE_FAILED" }),
              });
            }

            if (action === "disable") {
              if (before === "disabled") {
                log(ctx, toolCtx, { action, name, before, after: before, note: "already-disabled" });
                return result({ ok: true, action, name, before, after: before, note: "already-disabled" });
              }

              let disconnectData = null;
              let disconnectError = null;
              try {
                disconnectData = dataOf(await ctx.client.mcp.disconnect({ path: { name } }));
              } catch (e) {
                disconnectError = e && e.message ? e.message : String(e);
              }

              const afterMap = dataOf(await ctx.client.mcp.status()) || {};
              const after = statusOf(afterMap, name);
              // A failed disconnect must never be reported as success, even when
              // the server is absent from the status map.
              const ok = !disconnectError && (after === "disabled" || after === "unknown");

              log(ctx, toolCtx, {
                action,
                name,
                before,
                after,
                ok,
                disconnect_error: disconnectError,
              });

              return result({
                ok,
                action,
                name,
                before,
                after,
                disconnect: disconnectData,
                disconnect_error: disconnectError,
                elapsed_ms: Date.now() - started,
                ...(ok ? {} : { code: "MCP_DISABLE_FAILED" }),
              });
            }

            return fail("MCP_UNKNOWN_ACTION", `Unsupported action '${action}'`, { action });
          } catch (e) {
            const message = e && e.message ? e.message : String(e);
            log(ctx, toolCtx, { action, name, ok: false, code: "MCP_API_ERROR", error: message });
            return fail("MCP_API_ERROR", message, { action, name });
          }
        },
      }),
    },
  };
}
