// Machine-readable fleet roster: one source for worker names, models,
// fallback chains, and target-type quorums.
//
// Usage:
//   node tools/roster.mjs --check
//   node tools/roster.mjs --quorum Web
//   node tools/roster.mjs --fallback web-app
//
// The overlay and routing-matrix are validated against this roster by
// tools/test-roster.mjs; they are not generated at runtime.

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const MODULE_DIR = path.dirname(fileURLToPath(import.meta.url));
export const ROOT = path.resolve(MODULE_DIR, '..');
export const ROSTER_PATH = path.join(ROOT, 'persona', 'roster.json');
export const OVERLAY_PATH = path.join(ROOT, 'persona', 'opencode.hacker.jsonc');
export const ROUTING_PATH = path.join(ROOT, 'persona', 'routing-matrix.json');
export const REQUIRED_ROUTING = ['Web', 'Net', 'AD', 'Cloud', 'AI', 'Prompt', 'DOM'];

export function stripComments(text) {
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

export function stripTrailingCommas(text) {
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

export function parseJsonc(text) {
  return JSON.parse(stripTrailingCommas(stripComments(text)));
}

export function loadRoster(root = ROOT) {
  return JSON.parse(fs.readFileSync(path.join(root, 'persona', 'roster.json'), 'utf8'));
}

export function loadOverlay(root = ROOT) {
  return parseJsonc(fs.readFileSync(path.join(root, 'persona', 'opencode.hacker.jsonc'), 'utf8'));
}

export function workerMap(roster) {
  const map = new Map();
  for (const worker of roster.workers || []) map.set(worker.name, worker);
  return map;
}

export function validateRoster(roster, options = {}) {
  const errors = [];
  const warnings = [];
  const root = options.root || ROOT;
  const checkFiles = options.checkFiles !== false;

  if (!roster || typeof roster !== 'object') {
    return { ok: false, errors: ['roster is not an object'], warnings };
  }

  const boss = roster.boss;
  if (!boss || typeof boss !== 'object') {
    errors.push('boss is missing');
  } else {
    if (!boss.name || typeof boss.name !== 'string') errors.push('boss.name is missing');
    if (!boss.model || typeof boss.model !== 'string') errors.push('boss.model is missing');
    if (!boss.prompt || typeof boss.prompt !== 'string' || !boss.prompt.trim()) {
      errors.push('boss.prompt is missing');
    } else if (checkFiles && !fs.existsSync(path.join(root, boss.prompt))) {
      errors.push(`boss prompt not found: ${boss.prompt}`);
    }
  }

  const quorumSize = Number(roster.quorum_size);
  if (!Number.isInteger(quorumSize) || quorumSize < 4) {
    errors.push(`quorum_size must be an integer >= 4 (got ${roster.quorum_size})`);
  }
  const maxFallbacks = Number(roster.max_fallbacks);
  if (!Number.isInteger(maxFallbacks) || maxFallbacks < 1) {
    errors.push(`max_fallbacks must be an integer >= 1 (got ${roster.max_fallbacks})`);
  }

  const workers = Array.isArray(roster.workers) ? roster.workers : [];
  if (workers.length === 0) errors.push('workers is empty');
  const names = new Set();
  const models = new Set();
  for (const worker of workers) {
    if (!worker || typeof worker !== 'object') {
      errors.push('worker entry is not an object');
      continue;
    }
    if (!worker.name || typeof worker.name !== 'string') {
      errors.push('worker without a name');
      continue;
    }
    if (names.has(worker.name)) errors.push(`duplicate worker: ${worker.name}`);
    names.add(worker.name);
    if (!worker.model || typeof worker.model !== 'string' || !worker.model.includes('/')) {
      errors.push(`worker ${worker.name}: invalid model`);
    } else {
      if (models.has(worker.model)) warnings.push(`shared model: ${worker.model}`);
      models.add(worker.model);
      if (boss && worker.model === boss.model) {
        errors.push(`worker ${worker.name} uses the boss model ${boss.model}`);
      }
    }
    if (!worker.prompt || typeof worker.prompt !== 'string' || !worker.prompt.trim()) {
      errors.push(`worker ${worker.name}: prompt is missing`);
    } else if (checkFiles && !fs.existsSync(path.join(root, worker.prompt))) {
      errors.push(`worker ${worker.name}: prompt not found: ${worker.prompt}`);
    }
  }

  for (const worker of workers) {
    if (!worker || !worker.name || !Array.isArray(worker.fallback)) {
      if (worker && worker.name) errors.push(`worker ${worker.name}: fallback must be an array`);
      continue;
    }
    const seen = new Set();
    for (const hop of worker.fallback) {
      if (hop === worker.name) errors.push(`worker ${worker.name}: fallback includes itself`);
      if (seen.has(hop)) errors.push(`worker ${worker.name}: duplicate fallback ${hop}`);
      seen.add(hop);
      if (!names.has(hop)) errors.push(`worker ${worker.name}: unknown fallback ${hop}`);
      const hopWorker = workers.find((candidate) => candidate.name === hop);
      if (hopWorker && hopWorker.model === worker.model) {
        errors.push(`worker ${worker.name}: fallback ${hop} uses the same model`);
      }
    }
    if (worker.fallback.length > maxFallbacks + 1) {
      errors.push(`worker ${worker.name}: fallback has more than ${maxFallbacks + 1} candidates (max_fallbacks=${maxFallbacks})`);
    }
  }

  const routing = roster.routing;
  if (!routing || typeof routing !== 'object') {
    errors.push('routing is missing');
  } else {
    for (const type of REQUIRED_ROUTING) {
      if (!Array.isArray(routing[type])) {
        errors.push(`routing.${type} is missing`);
        continue;
      }
      if (routing[type].length !== quorumSize) {
        errors.push(`routing.${type}: expected ${quorumSize} workers, got ${routing[type].length}`);
      }
      const qModels = new Set();
      for (const name of routing[type]) {
        const worker = workers.find((candidate) => candidate.name === name);
        if (!worker) {
          errors.push(`routing.${type}: unknown worker ${name}`);
          continue;
        }
        if (worker.model === boss?.model) errors.push(`routing.${type}: boss model in quorum (${name})`);
        if (qModels.has(worker.model)) errors.push(`routing.${type}: duplicate model ${worker.model}`);
        qModels.add(worker.model);
      }
    }
    for (const type of Object.keys(routing)) {
      if (!REQUIRED_ROUTING.includes(type)) warnings.push(`unknown routing type: ${type}`);
    }
  }

  if (models.size < quorumSize) {
    errors.push(`only ${models.size} distinct worker models; need ${quorumSize}`);
  }

  return { ok: errors.length === 0, errors, warnings, quorumSize, maxFallbacks, names, models };
}

export function resolveQuorum(roster, targetType) {
  const routing = roster.routing?.[targetType];
  if (!Array.isArray(routing)) throw new Error(`unknown target type: ${targetType}`);
  const map = workerMap(roster);
  return routing.map((name) => {
    const worker = map.get(name);
    if (!worker) throw new Error(`routing.${targetType} references unknown worker ${name}`);
    return worker;
  });
}

export function resolveFallback(roster, workerName) {
  const map = workerMap(roster);
  const worker = map.get(workerName);
  if (!worker) throw new Error(`unknown worker: ${workerName}`);
  return (worker.fallback || []).map((name) => {
    const hop = map.get(name);
    if (!hop) throw new Error(`worker ${workerName} references unknown fallback ${name}`);
    return hop;
  });
}

function printCheck(roster) {
  const result = validateRoster(roster);
  for (const warning of result.warnings) console.log(`WARN ${warning}`);
  if (result.ok) {
    console.log(`PASS roster: workers=${roster.workers.length} distinctModels=${result.models.size} quorums=${Object.keys(roster.routing || {}).length}`);
    return 0;
  }
  for (const error of result.errors) console.log(`FAIL ${error}`);
  return 1;
}

function main() {
  const args = process.argv.slice(2);
  const roster = loadRoster();
  if (args[0] === '--check' || args.length === 0) {
    process.exit(printCheck(roster));
  }
  if (args[0] === '--quorum') {
    if (!args[1]) { console.log('usage: node tools/roster.mjs --quorum <Web|Net|AD|Cloud|DOM>'); process.exit(1); }
    try {
      console.log(JSON.stringify(resolveQuorum(roster, args[1]), null, 2));
      process.exit(0);
    } catch (error) {
      console.log(`FAIL ${error.message}`);
      process.exit(1);
    }
  }
  if (args[0] === '--fallback') {
    if (!args[1]) { console.log('usage: node tools/roster.mjs --fallback <worker>'); process.exit(1); }
    try {
      console.log(JSON.stringify(resolveFallback(roster, args[1]), null, 2));
      process.exit(0);
    } catch (error) {
      console.log(`FAIL ${error.message}`);
      process.exit(1);
    }
  }
  console.log('usage: node tools/roster.mjs [--check|--quorum <type>|--fallback <worker>]');
  process.exit(1);
}

const isMain = process.argv[1] && pathToFileURL(path.resolve(process.argv[1])).href === import.meta.url;
if (isMain) main();
