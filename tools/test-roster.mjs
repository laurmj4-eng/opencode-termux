// Validates the single fleet roster against the overlay, routing matrix, and
// boss prompt fallback table.
//
// Run: node tools/test-roster.mjs
// Exit code 0 = all checks pass, 1 = at least one failure.

import fs from 'node:fs';
import path from 'node:path';
import {
  ROOT,
  REQUIRED_ROUTING,
  loadRoster,
  loadOverlay,
  validateRoster,
  resolveQuorum,
  resolveFallback,
} from './roster.mjs';

let failures = 0;
let passes = 0;

function pass(label, detail = '') {
  passes++;
  console.log(`PASS ${label}${detail ? ' ' + detail : ''}`);
}

function fail(label, reason) {
  failures++;
  console.log(`FAIL ${label}: ${reason}`);
}

function deepEqual(a, b) {
  return JSON.stringify(a) === JSON.stringify(b);
}

const roster = loadRoster(ROOT);
const validation = validateRoster(roster, { root: ROOT, checkFiles: true });
if (validation.ok) {
  pass('roster validation', `workers=${roster.workers.length} distinctModels=${validation.models.size}`);
} else {
  for (const error of validation.errors) fail('roster validation', error);
}
for (const warning of validation.warnings) console.log(`WARN ${warning}`);

const noWorkerPrompt = JSON.parse(JSON.stringify(roster));
delete noWorkerPrompt.workers[0].prompt;
const noWorkerPromptResult = validateRoster(noWorkerPrompt, { root: ROOT, checkFiles: false });
if (!noWorkerPromptResult.ok && noWorkerPromptResult.errors.some((error) => error.includes('prompt is missing'))) {
  pass('worker prompt is required');
} else {
  fail('worker prompt is required', 'worker without prompt was accepted');
}

const noBossPrompt = JSON.parse(JSON.stringify(roster));
delete noBossPrompt.boss.prompt;
const noBossPromptResult = validateRoster(noBossPrompt, { root: ROOT, checkFiles: false });
if (!noBossPromptResult.ok && noBossPromptResult.errors.includes('boss.prompt is missing')) {
  pass('boss prompt is required');
} else {
  fail('boss prompt is required', 'boss without prompt was accepted');
}

const tooManyFallbacks = JSON.parse(JSON.stringify(roster));
tooManyFallbacks.workers[0].fallback = ['hy4-flash-ops', 'flint-v1-1-ops', 'mimo-v2-6-flash-ops', 'iceman-ops'];
const tooManyFallbacksResult = validateRoster(tooManyFallbacks, { root: ROOT, checkFiles: false });
if (!tooManyFallbacksResult.ok && tooManyFallbacksResult.errors.some((error) => error.includes('more than 3 candidates'))) {
  pass('fallback candidate bound is enforced');
} else {
  fail('fallback candidate bound is enforced', 'four-hop chain was accepted');
}

const overlay = loadOverlay(ROOT);
const agents = overlay.agent || {};
const bossName = roster.boss.name;
const boss = agents[bossName];

if (overlay.default_agent === bossName) pass('overlay default_agent', bossName);
else fail('overlay default_agent', `expected ${bossName}, got ${overlay.default_agent}`);

if (boss && boss.model === roster.boss.model) pass('overlay boss model', roster.boss.model);
else fail('overlay boss model', `expected ${roster.boss.model}, got ${boss?.model}`);

const bossPrompt = String(boss?.prompt || '');
if (bossPrompt.includes(roster.boss.prompt)) pass('overlay boss prompt', roster.boss.prompt);
else fail('overlay boss prompt', `expected ${roster.boss.prompt}, got ${bossPrompt}`);

const workerNames = new Set(roster.workers.map((worker) => worker.name));
for (const worker of roster.workers) {
  const agent = agents[worker.name];
  if (!agent) {
    fail(`overlay worker ${worker.name}`, 'missing from agent map');
    continue;
  }
  if (agent.model !== worker.model) {
    fail(`overlay model ${worker.name}`, `expected ${worker.model}, got ${agent.model}`);
  } else {
    pass(`overlay model ${worker.name}`, worker.model);
  }
  if (agent.description !== worker.description) {
    fail(`overlay description ${worker.name}`, 'does not match roster');
  }
  if (!String(agent.prompt || '').includes(worker.prompt)) {
    fail(`overlay prompt ${worker.name}`, `does not reference ${worker.prompt}`);
  }
  if (!fs.existsSync(path.join(ROOT, worker.prompt))) {
    fail(`prompt file ${worker.name}`, `${worker.prompt} not found`);
  }
}

const extraAgents = Object.keys(agents).filter((name) => name !== bossName && name !== 'title' && name !== 'compaction' && !workerNames.has(name));
if (extraAgents.length === 0) pass('overlay worker set', `${workerNames.size} workers`);
else fail('overlay worker set', `unexpected agents: ${extraAgents.join(', ')}`);

const routing = JSON.parse(fs.readFileSync(path.join(ROOT, 'persona', 'routing-matrix.json'), 'utf8'));
if (deepEqual(routing, roster.routing)) pass('routing matrix', `${Object.keys(routing).length} target types`);
else fail('routing matrix', 'does not match persona/roster.json');

for (const type of REQUIRED_ROUTING) {
  try {
    const quorum = resolveQuorum(roster, type);
    const quorumModels = new Set(quorum.map((worker) => worker.model));
    const bossInQuorum = quorum.some((worker) => worker.model === roster.boss.model);
    const distinct = quorumModels.size === quorum.length;
    if (quorum.length === roster.quorum_size && distinct && !bossInQuorum) {
      pass(`quorum ${type}`, quorum.map((worker) => worker.name).join(','));
    } else {
      fail(`quorum ${type}`, `n=${quorum.length} distinct=${distinct} bossInQuorum=${bossInQuorum}`);
    }
  } catch (error) {
    fail(`quorum ${type}`, error.message);
  }
}

for (const worker of roster.workers) {
  try {
    const hops = resolveFallback(roster, worker.name);
    const models = new Set([worker.model, ...hops.map((hop) => hop.model)]);
    const badBoss = [worker, ...hops].some((entry) => entry.model === roster.boss.model);
    if (hops.length > 0 && models.size === hops.length + 1 && !badBoss) {
      pass(`fallback ${worker.name}`, hops.map((hop) => hop.name).join(' -> '));
    } else {
      fail(`fallback ${worker.name}`, `models=${models.size} hops=${hops.length} badBoss=${badBoss}`);
    }
  } catch (error) {
    fail(`fallback ${worker.name}`, error.message);
  }
}

function parseFallbackTable(text) {
  const start = text.indexOf('## 21. AUTOMATIC MODEL FALLBACK');
  const end = start >= 0 ? text.indexOf('## 22.', start) : -1;
  if (start < 0 || end <= start) return null;
  const section = text.slice(start, end);
  const table = new Map();
  const duplicates = [];
  for (const line of section.split(/\r?\n/)) {
    if (!line.trim().startsWith('- ') || !line.includes('->')) continue;
    const names = [...line.matchAll(/`([a-z0-9-]+)`/g)].map((match) => match[1]);
    if (names.length < 2) continue;
    if (table.has(names[0])) duplicates.push(names[0]);
    table.set(names[0], names);
  }
  return { table, duplicates };
}

// The default-persona launcher relocates .opencode/agent to agent-disabled.
// Validate the canonical source plus whichever project copy is currently live.
const fallbackCopies = ['agent/hacker.md', '.opencode/agent/hacker.md', '.opencode/agent-disabled/hacker.md']
  .filter((rel) => fs.existsSync(path.join(ROOT, rel)));
if (fallbackCopies.length === 0) {
  fail('fallback table', 'no hacker prompt copy found');
}
for (const rel of fallbackCopies) {
  const text = fs.readFileSync(path.join(ROOT, rel), 'utf8');
  const parsed = parseFallbackTable(text);
  if (!parsed) {
    fail(`fallback table ${rel}`, 'section not found');
    continue;
  }
  if (parsed.duplicates.length > 0) {
    fail(`fallback table ${rel}`, `duplicate worker: ${[...new Set(parsed.duplicates)].join(', ')}`);
  } else {
    pass(`fallback table ${rel}`, `${parsed.table.size} chains`);
  }
  for (const worker of roster.workers) {
    const expected = [worker.name, ...worker.fallback];
    const actual = parsed.table.get(worker.name);
    if (!actual) fail(`fallback table ${rel} ${worker.name}`, 'missing');
    else if (!deepEqual(actual, expected)) fail(`fallback table ${rel} ${worker.name}`, `expected ${expected.join(' -> ')}, got ${actual.join(' -> ')}`);
  }
  for (const name of parsed.table.keys()) {
    if (!workerNames.has(name)) fail(`fallback table ${rel} ${name}`, 'unknown worker');
  }
}

console.log(`\nRESULT ${failures === 0 ? 'PASS' : 'FAIL'} failures=${failures} passes=${passes}`);
process.exit(failures === 0 ? 0 : 1);
