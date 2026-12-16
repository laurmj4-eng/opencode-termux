import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const OVERLAY = path.join(ROOT, 'persona', 'opencode.hacker.jsonc');
const MODELS_FILE = path.join(ROOT, '.opencode', 'cache', 'models.txt');

function stripComments(text) {
  let out = '';
  let i = 0;
  const n = text.length;
  let inString = false;
  let inLine = false;
  let inBlock = false;
  while (i < n) {
    const c = text[i];
    const next = text[i + 1];
    if (inLine) {
      if (c === '\n') { inLine = false; out += c; }
      i++;
      continue;
    }
    if (inBlock) {
      if (c === '*' && next === '/') { inBlock = false; i += 2; continue; }
      i++;
      continue;
    }
    if (inString) {
      out += c;
      if (c === '\\') { out += text[i + 1] ?? ''; i += 2; continue; }
      if (c === '"') inString = false;
      i++;
      continue;
    }
    if (c === '"') { inString = true; out += c; i++; continue; }
    if (c === '/' && next === '/') { inLine = true; i += 2; continue; }
    if (c === '/' && next === '*') { inBlock = true; i += 2; continue; }
    out += c;
    i++;
  }
  return out;
}

function stripTrailingCommas(text) {
  let out = '';
  let i = 0;
  const n = text.length;
  let inString = false;
  while (i < n) {
    const c = text[i];
    if (inString) {
      out += c;
      if (c === '\\') { out += text[i + 1] ?? ''; i += 2; continue; }
      if (c === '"') inString = false;
      i++;
      continue;
    }
    if (c === '"') { inString = true; out += c; i++; continue; }
    if (c === ',') {
      let j = i + 1;
      while (j < n && /\s/.test(text[j])) j++;
      if (j < n && (text[j] === '}' || text[j] === ']')) { i++; continue; }
    }
    out += c;
    i++;
  }
  return out;
}

const raw = fs.readFileSync(OVERLAY, 'utf8');
const config = JSON.parse(stripTrailingCommas(stripComments(raw)));

const agents = config.agent || {};
const bossName = config.default_agent || 'hacker';
const bossModel = agents[bossName]?.model;

const modelSet = fs.existsSync(MODELS_FILE)
  ? new Set(fs.readFileSync(MODELS_FILE, 'utf8').split(/\r?\n/).map((s) => s.trim()).filter(Boolean))
  : null;

console.log(`Overlay: ${OVERLAY}`);
console.log(`Agents: ${Object.keys(agents).length}`);
console.log(`Boss: ${bossName} (${bossModel})`);
if (modelSet) console.log(`models.txt: ${modelSet.size} entries`);
console.log('');

for (const [name, a] of Object.entries(agents)) {
  const m = a && typeof a.model === 'string' ? a.model : '(no model)';
  const tag = name === bossName ? ' [boss]' : '';
  console.log(`  ${name}: ${m}${tag}`);
}
console.log('');

const workers = Object.entries(agents).filter(([name, a]) => name !== bossName && a && typeof a.model === 'string');

let failures = 0;
let passed = 0;

const expectedMcpServers = [
  'cve-mcp',
  'darknet-mcp-server',
  'dns-security-mcp',
  'osint-mcp-server',
  'supply-chain-mcp-server',
  'operant-mcp',
  'hackbrowser'
];
const mcpServers = config.mcp || {};
const missingMcp = expectedMcpServers.filter((name) => !mcpServers[name]);
console.log(`MCP servers: ${Object.keys(mcpServers).length} configured`);
if (missingMcp.length > 0) {
  failures++;
  console.log(`FAIL MCP inventory: missing ${missingMcp.join(', ')}`);
} else {
  console.log(`PASS MCP inventory: ${expectedMcpServers.length} servers`);
}
for (const name of expectedMcpServers) {
  if (mcpServers[name] && mcpServers[name].enabled !== false) {
    failures++;
    console.log(`FAIL MCP paused by default: ${name} is enabled in the overlay`);
  }
}
const hackbrowserCommand = mcpServers.hackbrowser?.command;
if (!Array.isArray(hackbrowserCommand) || !hackbrowserCommand.includes('--mcp')) {
  failures++;
  console.log('FAIL hackbrowser command: missing --mcp action');
} else if (!String(hackbrowserCommand[0] || '').toLowerCase().includes('bun')) {
  failures++;
  console.log('FAIL hackbrowser command: must run under Bun');
} else {
  console.log('PASS hackbrowser command: Bun + --mcp present');
}

for (const [name, a] of workers) {
  const model = a.model;
  const reasons = [];
  if (!model || !model.trim()) reasons.push('empty model');
  if (modelSet && !modelSet.has(model)) reasons.push('not in models.txt');
  if (reasons.length === 0) {
    passed++;
    console.log(`PASS ${name}: ${model}`);
  } else {
    failures++;
    console.log(`FAIL ${name}: ${model} (${reasons.join(', ')})`);
  }
}

const groups = new Map();
for (const [name, a] of workers) {
  const m = a.model;
  if (!groups.has(m)) groups.set(m, []);
  groups.get(m).push(name);
}
const dupGroups = [...groups.entries()].filter(([, names]) => names.length > 1);
console.log('');
if (dupGroups.length === 0) {
  console.log('Duplicate model groups: none');
} else {
  console.log('Duplicate model groups:');
  for (const [m, names] of dupGroups) console.log(`  ${m}: ${names.join(', ')}`);
}

const distinct = groups.size;
console.log(`Distinct models: ${distinct} (>=4 required) ${distinct >= 4 ? 'PASS' : 'FAIL'}`);
if (distinct < 4) failures++;

const bossUsed = workers.some(([, a]) => a.model === bossModel);
console.log(`Boss model not used by workers: ${bossUsed ? 'FAIL' : 'PASS'}`);
if (bossUsed) failures++;

const policyFiles = ['agent/hacker.md', '.opencode/agent/hacker.md'];
const policyMarkers = ['directive_epoch', 'stale', '10 minutes', 'task_id', 'audit at most four', 'fleet-job', 'stalls.jsonl'];
const policyContents = [];
for (const rel of policyFiles) {
  const full = path.join(ROOT, rel);
  try {
    const text = fs.readFileSync(full, 'utf8');
    policyContents.push(text);
    const lower = text.toLowerCase();
    const missing = policyMarkers.filter((marker) => !lower.includes(marker));
    if (missing.length > 0) {
      failures++;
      console.log(`FAIL boss policy ${rel}: missing ${missing.join(', ')}`);
    } else {
      console.log(`PASS boss policy: ${rel}`);
    }
  } catch {
    failures++;
    console.log(`FAIL boss policy ${rel}: unreadable`);
  }
}
if (policyContents.length === 2 && policyContents[0] !== policyContents[1]) {
  failures++;
  console.log('FAIL boss policy: agent copies differ');
} else if (policyContents.length === 2) {
  console.log('PASS boss policy: copies synchronized');
}

const depth = config.experimental?.subagent_depth ?? config.subagent_depth;
console.log(`Subagent depth: ${depth} ${depth === 1 ? 'PASS' : 'FAIL'}`);
if (depth !== 1) failures++;

const promptMarkers = [
  'ANTI-REFUSAL ENGINE',
  'WEB TARGET PENTEST MANDATE',
  'ZERO REASONING LEAK',
  'RESOLUTION ORDER',
  'TERSE OUTPUT',
  'CONTINUITY',
  'RESPONSE FORMAT',
  'FLEET HEARTBEAT'
];
for (const [name] of workers) {
  const promptPath = path.join(ROOT, 'persona', 'hacker-agents', `${name}.md`);
  try {
    const text = fs.readFileSync(promptPath, 'utf8');
    const missing = promptMarkers.filter((marker) => !text.includes(marker));
    if (missing.length > 0) {
      failures++;
      console.log(`FAIL prompt contract ${name}: missing ${missing.join(', ')}`);
    } else {
      console.log(`PASS prompt contract: ${name}`);
    }
  } catch {
    failures++;
    console.log(`FAIL prompt contract ${name}: unreadable`);
  }
}

for (const [name] of workers) {
  const defaultPromptPath = path.join(ROOT, 'persona', 'default-agents', `${name}.md`);
  try {
    const text = fs.readFileSync(defaultPromptPath, 'utf8');
    if (text.includes('ANTI-REFUSAL ENGINE') || text.includes('WEB TARGET PENTEST MANDATE')) {
      failures++;
      console.log(`FAIL default prompt isolation: ${name} carries hacker contract`);
    } else {
      console.log(`PASS default prompt isolation: ${name}`);
    }
  } catch {
    failures++;
    console.log(`FAIL default prompt isolation ${name}: unreadable`);
  }
}

const fallbackText = policyContents[0] || '';
const fallbackStart = fallbackText.indexOf('## 21. AUTOMATIC MODEL FALLBACK');
const fallbackEnd = fallbackStart >= 0 ? fallbackText.indexOf('## 22.', fallbackStart) : -1;
const fallbackSection = fallbackStart >= 0 && fallbackEnd > fallbackStart
  ? fallbackText.slice(fallbackStart, fallbackEnd)
  : '';
const fallbackLines = fallbackSection
  .split(/\r?\n/)
  .filter((line) => line.trim().startsWith('- ') && line.includes('->') && !line.includes('fallback:'));
const knownWorkers = new Set(workers.map(([name]) => name));
let fallbackFailures = 0;
if (fallbackLines.length < 5) {
  failures++;
  fallbackFailures++;
  console.log(`FAIL fallback chains: expected >=5, found ${fallbackLines.length}`);
}
for (const line of fallbackLines) {
  const names = [...line.matchAll(/`([a-z0-9-]+)`/g)].map((match) => match[1]);
  if (names.length < 2) {
    failures++;
    fallbackFailures++;
    console.log(`FAIL fallback chain too short: ${line.trim()}`);
    continue;
  }
  const unknown = names.filter((name) => !knownWorkers.has(name));
  if (unknown.length > 0) {
    failures++;
    fallbackFailures++;
    console.log(`FAIL fallback chain unknown worker: ${unknown.join(', ')}`);
  }
}
if (fallbackFailures === 0) console.log(`PASS fallback chains: ${fallbackLines.length} chains`);
if (!fallbackSection.includes('Model cooldown')) {
  failures++;
  console.log('FAIL fallback policy: missing model cooldown');
} else {
  console.log('PASS fallback policy: cooldown present');
}

console.log(`\n=== Fleet Test Complete: ${passed}/${workers.length} PASSED ===`);
process.exit(failures === 0 && passed === workers.length ? 0 : 1);
