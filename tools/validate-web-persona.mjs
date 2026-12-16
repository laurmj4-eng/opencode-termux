// Validates the default-persona senior web engineering pack:
//   1. every new SKILL.md has parseable frontmatter, a matching name, a usable
//      description, the required sections, and ASCII-only content
//   2. the default persona overlay registers the standards plugin and the skill path
//   3. both persona overlays register the role-stamp plugin, and the hacker
//      overlay registers neither web-dev-standards nor the default-persona-skills path
//
// Run: node tools/validate-web-persona.mjs
// Exit code 0 = all checks pass, 1 = at least one failure.

import { existsSync, readFileSync } from "fs";

const ROOT = "C:/xampp/htdocs/opencode-cli";
const SKILLS_DIR = "C:/Users/emili/.config/opencode/default-persona-skills";
const PLUGIN_MARKER = "web-dev-standards.js";
const ROLE_STAMP_MARKER = "role-stamp.js";
const HACKER_ORCHESTRATOR_MARKER = "hacker-orchestrator.js";
const SKILLS_MARKER = "default-persona-skills";

const PACK = [
  "backend-api-design",
  "database-design",
  "testing-strategy",
  "debugging-playbook",
  "web-performance",
  "web-accessibility",
  "typescript-senior",
  "react-nextjs-patterns",
  "web-security-hardening",
  "devops-deployment",
  "code-review-playbook",
  "refactoring-legacy-code",
];

const REQUIRED_SECTIONS = [
  "## When to use",
  "## Non-negotiable rules",
  "## Implementation checklist",
  "## Patterns",
  "## Anti-patterns",
  "## Verification",
];

const failures = [];

function pass(label, detail = "") {
  console.log(`PASS ${label}${detail ? " " + detail : ""}`);
}

function fail(label, reason) {
  console.log(`FAIL ${label}: ${reason}`);
  failures.push(`${label}: ${reason}`);
}

function parseFrontmatter(text) {
  if (!text.startsWith("---")) return null;
  const end = text.indexOf("\n---", 3);
  if (end === -1) return null;
  const raw = text.slice(3, end).trim();
  const meta = {};
  for (const line of raw.split(/\r?\n/)) {
    const match = line.match(/^([A-Za-z0-9_-]+):\s*(.*)$/);
    if (!match) continue;
    meta[match[1]] = match[2].replace(/^["']|["']$/g, "").trim();
  }
  return { meta, body: text.slice(end + 4) };
}

function checkSkill(name) {
  const path = `${SKILLS_DIR}/${name}/SKILL.md`;
  if (!existsSync(path)) {
    fail(name, `missing ${path}`);
    return;
  }
  const text = readFileSync(path, "utf8");
  const parsed = parseFrontmatter(text);
  if (!parsed) {
    fail(name, "frontmatter block not found or not terminated");
    return;
  }
  if (parsed.meta.name !== name) {
    fail(name, `frontmatter name is "${parsed.meta.name}"`);
    return;
  }
  const description = parsed.meta.description || "";
  if (description.length < 60) {
    fail(name, `description too short (${description.length} chars)`);
    return;
  }
  if (!/^Use when /i.test(description)) {
    fail(name, "description must start with \"Use when\"");
    return;
  }
  const missing = REQUIRED_SECTIONS.filter((section) => !text.includes(section));
  if (missing.length > 0) {
    fail(name, `missing sections: ${missing.join(", ")}`);
    return;
  }
  if (text.length < 2500) {
    fail(name, `body too short (${text.length} chars)`);
    return;
  }
  if (!/^[\x00-\x7F]*$/s.test(text)) {
    fail(name, "contains non-ASCII characters");
    return;
  }
  pass(name, `len=${text.length}`);
}

function parseJsonc(path) {
  const text = readFileSync(path, "utf8");
  const stripped = text
    .split(/\r?\n/)
    .filter((line) => !/^\s*\/\//.test(line))
    .join("\n");
  return JSON.parse(stripped);
}

function checkDefaultOverlay() {
  const path = `${ROOT}/persona/opencode.default.jsonc`;
  let config;
  try {
    config = parseJsonc(path);
  } catch (error) {
    fail("default-overlay", `JSON parse failed: ${error.message}`);
    return;
  }
  pass("default-overlay", "json parse ok");

  const autoAllow = [
    "read",
    "glob",
    "grep",
    "list",
    "edit",
    "bash",
    "skill",
    "todowrite",
    "webfetch",
    "websearch",
  ];
  const permission = config.permission ?? {};
  for (const key of autoAllow) {
    if (permission[key] !== "allow") {
      fail("default-overlay", `permission.${key} is not "allow"`);
    } else {
      pass("default-overlay", `permission.${key}=allow`);
    }
  }
  if (permission.external_directory?.["*"] !== "allow") {
    fail("default-overlay", 'permission.external_directory["*"] is not "allow"');
  } else {
    pass("default-overlay", 'permission.external_directory["*"]=allow');
  }

  if (config.default_agent !== "web-lead") {
    fail("default-overlay", `default_agent is "${config.default_agent}"`);
  } else {
    pass("default-overlay", "default_agent=web-lead");
  }

  const plugin = Array.isArray(config.plugin) ? config.plugin : [];
  if (!plugin.some((entry) => String(entry).includes(PLUGIN_MARKER))) {
    fail("default-overlay", "web-dev-standards plugin not registered");
  } else {
    pass("default-overlay", "web-dev-standards registered");
  }
  if (!plugin.some((entry) => String(entry).includes(ROLE_STAMP_MARKER))) {
    fail("default-overlay", "role-stamp plugin not registered");
  } else {
    pass("default-overlay", "role-stamp registered");
  }
  if (plugin.some((entry) => String(entry).includes(HACKER_ORCHESTRATOR_MARKER))) {
    fail("default-overlay", "hacker-orchestrator plugin leaked into default config");
  } else {
    pass("default-overlay", "hacker-orchestrator absent");
  }

  const paths = config?.skills?.paths ?? [];
  if (!paths.some((entry) => String(entry).includes(SKILLS_MARKER))) {
    fail("default-overlay", "default-persona-skills path not registered");
  } else {
    pass("default-overlay", "default-persona-skills registered");
  }

  for (const command of ["review", "ship"]) {
    if (!config?.command?.[command]) {
      fail("default-overlay", `command "${command}" missing`);
    } else {
      pass("default-overlay", `command ${command} present`);
    }
  }
}

function checkHackerOverlay() {
  const path = `${ROOT}/persona/opencode.hacker.jsonc`;
  let config;
  try {
    config = parseJsonc(path);
  } catch (error) {
    fail("hacker-overlay", `JSON parse failed: ${error.message}`);
    return;
  }
  pass("hacker-overlay", "json parse ok");

  if (config.default_agent !== "hacker") {
    fail("hacker-overlay", `default_agent is "${config.default_agent}"`);
  } else {
    pass("hacker-overlay", "default_agent=hacker");
  }

  const plugin = Array.isArray(config.plugin) ? config.plugin : [];
  if (plugin.some((entry) => String(entry).includes(PLUGIN_MARKER))) {
    fail("hacker-overlay", "web-dev-standards plugin leaked into hacker config");
  } else {
    pass("hacker-overlay", "web-dev-standards absent");
  }
  if (!plugin.some((entry) => String(entry).includes(ROLE_STAMP_MARKER))) {
    fail("hacker-overlay", "role-stamp plugin not registered");
  } else {
    pass("hacker-overlay", "role-stamp registered");
  }
  if (!plugin.some((entry) => String(entry).includes(HACKER_ORCHESTRATOR_MARKER))) {
    fail("hacker-overlay", "hacker-orchestrator plugin not registered");
  } else {
    pass("hacker-overlay", "hacker-orchestrator registered");
  }

  const paths = config?.skills?.paths ?? [];
  if (paths.some((entry) => String(entry).includes(SKILLS_MARKER))) {
    fail("hacker-overlay", "default-persona-skills path leaked into hacker config");
  } else {
    pass("hacker-overlay", "default-persona-skills absent");
  }
}

console.log("== skill pack ==");
for (const name of PACK) checkSkill(name);

console.log("\n== persona overlays ==");
checkDefaultOverlay();
checkHackerOverlay();

console.log(`\nRESULT ${failures.length === 0 ? "PASS" : "FAIL"} failures=${failures.length}`);
process.exit(failures.length === 0 ? 0 : 1);
