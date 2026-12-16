import plugin from "../plugin/jev-decide.ts";

const hooks = await plugin();
const tool = hooks.tool.jev_decide;
console.log(`tools=${Object.keys(hooks.tool).join(",")}`);

const out = await tool.execute(
  { state: "verify native jev_decide wiring for default persona gate" },
  {
    sessionID: "ses_test",
    messageID: "msg_test",
    agent: "web-lead",
    directory: process.cwd(),
    worktree: process.cwd(),
    abort: new AbortController().signal,
    metadata: () => {},
    ask: async () => {},
  },
);

console.log(out);
if (typeof out !== "string" || !out.startsWith("Jev ")) {
  throw new Error("native jev_decide did not return a Jev answer");
}
console.log("PASS native jev_decide");
