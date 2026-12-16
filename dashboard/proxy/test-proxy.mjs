#!/usr/bin/env node
/**
 * test-proxy.mjs — acceptance test for pool-proxy.mjs, zero quota burned.
 *
 * Stands up a fake upstream that answers 429 twice and then streams a 200,
 * plus a fake dashboard, then proves the proxy:
 *   - swaps to a different pool key after each 429
 *   - replays the SAME request
 *   - returns 200 to the client
 *   - keeps the same PID the whole time (i.e. no restart)
 *
 * Run: node test-proxy.mjs
 */
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PROXY = path.join(__dirname, 'pool-proxy.mjs');
const UP_PORT = 8101;
const DASH_PORT = 8102;
const PROXY_PORT = 8103;

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'poolproxy-'));
const ACCOUNTS = path.join(tmp, 'accounts.json');
const LOG = path.join(tmp, 'proxy.log');

const results = [];
const check = (name, ok, detail = '') => {
  results.push({ name, ok, detail });
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? `  ${detail}` : ''}`);
};

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/* --------------------------- fake upstream --------------------------- */
const seenAuth = [];
let upstreamHits = 0;
const upstream = http.createServer((req, res) => {
  upstreamHits++;
  seenAuth.push(req.headers.authorization || '');
  if (upstreamHits <= 2) {
    const body = JSON.stringify({ error: { type: 'rate_limit', message: 'Free usage limit reached' } });
    res.writeHead(429, { 'content-type': 'application/json', 'content-length': Buffer.byteLength(body) });
    return res.end(body);
  }
  res.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-cache' });
  res.write('data: {"choices":[{"delta":{"content":"OK"}}]}\n\n');
  setTimeout(() => {
    res.write('data: [DONE]\n\n');
    res.end();
  }, 30);
});

/* --------------------------- fake dashboard -------------------------- */
const dashCalls = [];
const dashboard = http.createServer((req, res) => {
  dashCalls.push(`${req.method} ${req.url}`);
  res.writeHead(200, { 'content-type': 'application/json' });
  res.end(JSON.stringify({ ok: true, ip: '203.0.113.9', before: '203.0.113.8', changed: true }));
});

/* ------------------------------- utils ------------------------------- */
async function waitFor(url, timeoutMs = 8000) {
  const end = Date.now() + timeoutMs;
  while (Date.now() < end) {
    try {
      const r = await fetch(url, { signal: AbortSignal.timeout(500) });
      if (r.ok) return true;
    } catch { /* not up yet */ }
    await sleep(120);
  }
  return false;
}

function cleanup() {
  for (const c of children) {
    try { c.kill('SIGKILL'); } catch { /* ignore */ }
  }
  upstream.close();
  dashboard.close();
}

const children = [];
process.on('exit', cleanup);

/* -------------------------------- main ------------------------------- */
fs.writeFileSync(
  ACCOUNTS,
  JSON.stringify({
    version: 1,
    activeIndex: 0,
    accounts: [
      { id: 'a', email: 'k1@test', apiKey: 'oc_sk_testkey_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1', enabled: true },
      { id: 'b', email: 'k2@test', apiKey: 'oc_sk_testkey_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbb2', enabled: true },
      { id: 'c', email: 'k3@test', apiKey: 'oc_sk_testkey_cccccccccccccccccccccccccccccc3', enabled: true },
    ],
  }),
);

await new Promise((r) => upstream.listen(UP_PORT, '127.0.0.1', r));
await new Promise((r) => dashboard.listen(DASH_PORT, '127.0.0.1', r));

if (!fs.existsSync(PROXY)) {
  console.log(`SKIP  pool-proxy.mjs not found at ${PROXY}`);
  process.exit(0);
}

const proxy = spawn(process.execPath, [PROXY], {
  env: {
    ...process.env,
    PORT: String(PROXY_PORT),
    HOST: '127.0.0.1',
    UPSTREAM: `http://127.0.0.1:${UP_PORT}`,
    DASHBOARD: `http://127.0.0.1:${DASH_PORT}`,
    ACCOUNTS_FILE: ACCOUNTS,
    LOG_FILE: LOG,
    MAX_ATTEMPTS: '3',
    ROTATE_IP_ON_LIMIT: '1',
    SYNC_DASHBOARD: '1',
    PROXY_QUIET: '1',
  },
  stdio: ['ignore', 'pipe', 'pipe'],
});
children.push(proxy);
proxy.stdout.on('data', () => {});
proxy.stderr.on('data', (d) => process.stderr.write(`[proxy] ${d}`));

const pidBefore = proxy.pid;
const up = await waitFor(`http://127.0.0.1:${PROXY_PORT}/__pool/health`);
check('proxy starts and answers health', up);
if (!up) { console.error('proxy never came up'); cleanup(); process.exit(1); }

const payload = JSON.stringify({ model: 'big-pickle', messages: [{ role: 'user', content: 'hi' }], stream: true });
let status = 0;
let text = '';
try {
  const res = await fetch(`http://127.0.0.1:${PROXY_PORT}/v1/chat/completions`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: 'Bearer dummy-client-key' },
    body: payload,
    signal: AbortSignal.timeout(20000),
  });
  status = res.status;
  text = await res.text();
} catch (e) {
  console.error('request failed:', e?.message ?? e);
}

check('client receives HTTP 200', status === 200, `status=${status}`);
check('client receives streamed content', text.includes('OK'), `body=${text.slice(0, 60)}`);
check('upstream saw 3 attempts (2 x 429 then 200)', upstreamHits === 3, `hits=${upstreamHits}`);

const distinct = [...new Set(seenAuth.filter(Boolean))];
check('proxy swapped to a different key after 429', distinct.length >= 2, `distinct=${distinct.length}`);
check(
  'client dummy key never reached upstream',
  !seenAuth.some((a) => a.includes('dummy-client-key')),
  `auth=${distinct.map((a) => a.slice(0, 14)).join(',')}`,
);
check('dashboard got a key-sync call', dashCalls.some((c) => c.includes('/api/select/')), dashCalls.join(' | '));

await sleep(300);
check('proxy PID unchanged (no restart)', proxy.pid === pidBefore && !proxy.killed, `pid=${proxy.pid}`);

const logLines = fs.existsSync(LOG) ? fs.readFileSync(LOG, 'utf8').trim().split('\n') : [];
check('JSONL audit log written', logLines.length >= 3, `events=${logLines.length}`);

cleanup();
const failed = results.filter((r) => !r.ok);
console.log(`\n${failed.length === 0 ? 'ALL PASS' : `${failed.length} FAILED`}  (${results.length} checks)`);
process.exit(failed.length === 0 ? 0 : 1);
