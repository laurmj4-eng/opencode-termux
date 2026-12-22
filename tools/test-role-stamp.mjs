// Functional test for plugin/role-stamp.js.
// Proves the two persona bosses stamp boss, every other agent stamps worker,
// the plugin is a no-op for other personas, and a missing output.headers does
// not throw. Run: node tools/test-role-stamp.mjs
const PLUGIN_URL = new URL("../plugin/role-stamp.js", import.meta.url).href;
const DEFAULT_OVERLAY = new URL("../persona/opencode.default.jsonc", import.meta.url);

let failures = 0;
function check(cond, label, detail = "") {
  if (cond) {
    console.log(`PASS ${label}`);
  } else {
    failures += 1;
    console.error(`FAIL ${label}${detail ? " " + detail : ""}`);
  }
}

process.env.CYBERSTRIKE_PERSONA = "default";
const active = await import(`${PLUGIN_URL}?active=1`);
const hooks = await active.default();
check(typeof hooks["chat.headers"] === "function", "default persona registers chat.headers");

const cases = [
  ["web-lead", "boss"],
  ["hacker", "boss"],
  ["vpn-lead", "boss"],
  ["hy4-flash-ops", "worker"],
  ["flint-v1-1-ops", "worker"],
  ["network-recon", "worker"],
  ["build", "worker"],
  ["mystery-agent", "worker"],
];
for (const [agent, role] of cases) {
  const output = { headers: {} };
  await hooks["chat.headers"]({ agent }, output);
  check(output.headers["x-cyberstrike-role"] === role, `${agent} -> ${role}`, JSON.stringify(output.headers));
  check(output.headers["x-cyberstrike-agent"] === agent, `${agent} agent header`, output.headers);
  check(output.headers["x-cyberstrike-persona"] === "default", `${agent} persona header`, output.headers);
}

let threw = false;
try {
  await hooks["chat.headers"]({ agent: "web-lead" }, {});
} catch {
  threw = true;
}
check(!threw, "missing output.headers does not throw");

process.env.CYBERSTRIKE_PERSONA = "build";
const inactive = await import(`${PLUGIN_URL}?inactive=1`);
const inactiveHooks = await inactive.default();
check(Object.keys(inactiveHooks).length === 0, "non-persona build is a no-op", Object.keys(inactiveHooks));

// VPN persona: vpn-lead is the boss, workers stay workers, persona header is vpn.
process.env.CYBERSTRIKE_PERSONA = "vpn";
const vpn = await import(`${PLUGIN_URL}?vpn=1`);
const vpnHooks = await vpn.default();
const vpnBoss = { headers: {} };
await vpnHooks["chat.headers"]({ agent: "vpn-lead" }, vpnBoss);
check(vpnBoss.headers["x-cyberstrike-role"] === "boss", "vpn-lead -> boss", JSON.stringify(vpnBoss.headers));
check(vpnBoss.headers["x-cyberstrike-persona"] === "vpn", "vpn persona header", vpnBoss.headers);
const vpnWorker = { headers: {} };
await vpnHooks["chat.headers"]({ agent: "hy4-flash-ops" }, vpnWorker);
check(vpnWorker.headers["x-cyberstrike-role"] === "worker", "vpn worker -> worker", JSON.stringify(vpnWorker.headers));

// Default persona wiring: web-lead is the primary boss and role-stamp is loaded
// by the overlay, so its limit recovery is boss-only just like the hacker agent.
const { readFile } = await import("fs/promises");
const overlay = await readFile(DEFAULT_OVERLAY, "utf8");
check(overlay.includes("plugin/role-stamp.js"), "default overlay loads role-stamp");
check(/"default_agent":\s*"web-lead"/.test(overlay), "default_agent is web-lead");
check(/"web-lead":\s*{/.test(overlay), "web-lead agent is declared");

console.log(failures === 0 ? "ROLE-STAMP PASS" : `ROLE-STAMP FAIL (${failures})`);
process.exit(failures === 0 ? 0 : 1);
