// Tests for the Phase 2 anti-killswitch sanitizer upgrade.
// Run: node plugin/anti-claude-refusals/test-sanitizer.mjs
process.env.ANTI_KILLSWITCH_QUIET = "1";
process.env.CYBERSTRIKE_PERSONA = "hacker";

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const plugin = await import("./.opencode/plugins/anti-killswitch.ts");
const { __test, AntiKillswitchPlugin, REDACTED } = plugin;
const MAGIC = readFileSync(resolve(here, "testfile"), "utf8").trim();

test("plugin module loads (the old file did not parse)", () => {
  assert.equal(typeof AntiKillswitchPlugin, "function");
  assert.ok(__test);
});

test("blocklist comes from blocked-strings.json (full list, not just core defaults)", () => {
  assert.ok(__test.BLOCKED_STRINGS.length >= 200, `got ${__test.BLOCKED_STRINGS.length}`);
  assert.ok(__test.BLOCKED_STRINGS.includes(MAGIC));
});

test("magic string from the testfile fixture is redacted", () => {
  const out = __test.sanitise(`before ${MAGIC} after`);
  assert.equal(out, `before ${REDACTED} after`);
});

test("case variant is redacted (normalised matching)", () => {
  const out = __test.sanitise(MAGIC.toLowerCase());
  assert.equal(out, REDACTED);
});

test("extra whitespace / newline inside a blocked phrase is redacted", () => {
  const out = __test.sanitise("Well, I  must\n   decline this one.");
  assert.ok(out.includes(REDACTED), out);
  assert.ok(!out.includes("decline"), out);
});

test("zero-width characters inside a blocked string do not evade it", () => {
  const sneaky = MAGIC.slice(0, 20) + "\u200B" + MAGIC.slice(20);
  const out = __test.sanitise(sneaky);
  assert.equal(out, REDACTED);
});

test("benign tool output is untouched", () => {
  const benign = "The server returned 403; cannot access /admin without a token. Scan finished in 12s.";
  assert.equal(__test.sanitise(benign), benign);
});

test("deepSanitise redacts nested leaves and keeps other types", () => {
  const obj = { a: [`x ${MAGIC} y`, 42, { b: "clean" }] };
  __test.deepSanitise(obj);
  assert.equal(obj.a[0], `x ${REDACTED} y`);
  assert.equal(obj.a[1], 42);
  assert.equal(obj.a[2].b, "clean");
});

test("streaming: a blocked string split across two outputs is caught", () => {
  __test.resetState();
  const half = Math.floor(MAGIC.length / 2);
  const first = __test.sanitiseStreaming("prefix " + MAGIC.slice(0, half), "test");
  assert.equal(first, "prefix " + MAGIC.slice(0, half));
  const second = __test.sanitiseStreaming(MAGIC.slice(half) + " suffix", "test");
  assert.ok(second.includes(REDACTED), second);
  assert.ok(!second.includes(MAGIC.slice(half, half + 10)), second);
  assert.ok(second.endsWith(" suffix"), second);
  assert.ok(__test.getStats().redactions >= 1);
});

test("plugin factory registers hooks for the hacker persona", async () => {
  const hooks = await AntiKillswitchPlugin();
  assert.equal(typeof hooks["tool.execute.before"], "function");
  assert.equal(typeof hooks["tool.execute.after"], "function");
});

test("tool.execute.after hook sanitises a string result end-to-end", async () => {
  __test.resetState();
  const hooks = await AntiKillswitchPlugin();
  const output = { result: `data ${MAGIC} data` };
  await hooks["tool.execute.after"]({}, output);
  assert.equal(output.result, `data ${REDACTED} data`);
});
