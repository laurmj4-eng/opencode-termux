import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { loadRoster, REQUIRED_ROUTING } from './roster.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const OVERLAY = path.join(ROOT, 'persona', 'opencode.hacker.jsonc');
const MATRIX = path.join(ROOT, 'persona', 'routing-matrix.json');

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

const matrix = JSON.parse(fs.readFileSync(MATRIX, 'utf8'));
const roster = loadRoster(ROOT);
const expectedQuorum = Number(roster.quorum_size) || 4;
const expectedQuorums = REQUIRED_ROUTING.length;
const matrixTypes = Object.keys(matrix);
const unknownTypes = matrixTypes.filter((type) => !REQUIRED_ROUTING.includes(type));
const missingTypes = REQUIRED_ROUTING.filter((type) => !matrix[type]);

let failures = 0;
let quorumCount = 0;
for (const type of unknownTypes) {
  failures++;
  console.log(`FAIL ${type}: unknown routing type`);
}
for (const type of missingTypes) {
  failures++;
  console.log(`FAIL ${type}: missing from routing matrix`);
}
for (const [type, value] of Object.entries(matrix)) {
  const arr = Array.isArray(value) ? value : (value && value.quorum) || [];
  const models = arr.map((a) => agents[a]?.model);
  const distinct = new Set(models).size;
  const allExist = arr.every((a) => !!agents[a]);
  const noBoss = arr.every((a) => agents[a]?.model !== bossModel);
  const ok = arr.length === expectedQuorum && allExist && distinct === expectedQuorum && noBoss;
  if (!ok) failures++;
  quorumCount++;
  console.log(`${ok ? 'PASS' : 'FAIL'} ${type}: n=${arr.length} distinctModels=${distinct} allExist=${allExist} noBoss=${noBoss}`);
  if (!allExist) console.log(`   missing: ${arr.filter((a) => !agents[a]).join(', ')}`);
}

console.log(`\nRESULT ${failures === 0 ? 'PASS' : 'FAIL'} failures=${failures} quorums=${quorumCount}`);
process.exit(failures === 0 && quorumCount === expectedQuorums ? 0 : 1);
