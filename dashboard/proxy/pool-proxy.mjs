#!/usr/bin/env node
/**
 * pool-proxy.mjs — zero-restart API key rotation for the opencode CLI.
 *
 * The CLI is pinned to this proxy (baseURL http://127.0.0.1:8100/v1 with a
 * throwaway key). The CLI therefore NEVER holds a real credential and never
 * needs a restart: the pool key is chosen here, per request.
 *
 * On upstream 429/quota  -> cool the key down, rotate the WARP egress IP,
 *                           replay the SAME request with the next key.
 * On upstream 401/403    -> mark the key dead, next key, no IP rotation.
 *
 * Env:
 *   PORT             default 8100
 *   UPSTREAM         default https://opencode.ai/zen/v1
 *   DASHBOARD        default http://localhost:8099
 *   ACCOUNTS_FILE    default %USERPROFILE%\.config\opencode\opencode-accounts.json
 *   LOG_FILE         default <repo>\autoloop\proxy.log
 *   MAX_ATTEMPTS     default 4
 *   COOLDOWN_MS      default 900000 (15 min) per key after a 429
 *   DEAD_MS          default 86400000 (24 h) per key after a 401/403
 *   ROTATE_IP_ON_LIMIT default 0
 *     Measured on 2026-11-15: a quota-exhausted zen key returns 429 on the SAME
 *     key after a successful warp-cli tunnel rotate (104.28.220.31 -> 104.28.252.28).
 *     The free-tier limit is per ACCOUNT, not per IP. Rotating costs ~15 s and
 *     restarts the tunnel, so it is OFF unless an upstream actually rate-limits
 *     per address. Set ROTATE_IP_ON_LIMIT=1 to re-enable.
 *   SYNC_DASHBOARD   default 1  (POST /api/select/:i so a future restart agrees)
 */
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { Readable } from 'node:stream';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(__dirname, '..', '..');

const env = process.env;
const PORT = Number(env.PORT ?? 8100);
const HOST = env.HOST ?? '127.0.0.1';
const UPSTREAM = (env.UPSTREAM ?? 'https://opencode.ai/zen/v1').replace(/\/+$/, '');
const DASHBOARD = (env.DASHBOARD ?? 'http://localhost:8099').replace(/\/+$/, '');
const ACCOUNTS_FILE =
  env.ACCOUNTS_FILE ?? path.join(env.USERPROFILE ?? env.HOME ?? '', '.config', 'opencode', 'opencode-accounts.json');
const LOG_FILE = env.LOG_FILE ?? path.join(REPO, 'autoloop', 'proxy.log');
const MAX_ATTEMPTS = Number(env.MAX_ATTEMPTS ?? 4);
const COOLDOWN_MS = Number(env.COOLDOWN_MS ?? 15 * 60 * 1000);
const DEAD_MS = Number(env.DEAD_MS ?? 24 * 60 * 60 * 1000);
const ROTATE_IP_ON_LIMIT = (env.ROTATE_IP_ON_LIMIT ?? '0') === '1';
const SYNC_DASHBOARD = (env.SYNC_DASHBOARD ?? '1') !== '0';
const MAX_BODY = Number(env.MAX_BODY_BYTES ?? 32 * 1024 * 1024);

/* ---------------------------- logging ---------------------------- */
function log(event, data = {}) {
  const line = JSON.stringify({ ts: new Date().toISOString(), event, ...data });
  try {
    fs.mkdirSync(path.dirname(LOG_FILE), { recursive: true });
    fs.appendFileSync(LOG_FILE, line + '\n');
  } catch { /* logging must never break a request */ }
  if (env.PROXY_QUIET !== '1') process.stdout.write(`[pool-proxy] ${line}\n`);
}

/* ---------------------------- pool ------------------------------- */
const keyId = (k) => crypto.createHash('sha1').update(k).digest('hex').slice(0, 10);
// ASCII only: the Windows console codepage mangles U+2026 in JSONL logs.
const mask = (k) => (k ? `${k.slice(0, 6)}..${k.slice(-4)} (${k.length})` : '');

/** keyId -> { until, reason, hits } */
const state = new Map();

function loadPool() {
  try {
    const j = JSON.parse(fs.readFileSync(ACCOUNTS_FILE, 'utf8'));
    const accounts = Array.isArray(j.accounts) ? j.accounts : [];
    return {
      activeIndex: Number.isInteger(j.activeIndex) ? j.activeIndex : 0,
      accounts: accounts.map((a, i) => ({
        i,
        id: a.id ?? `idx-${i}`,
        email: a.email ?? a.label ?? `key ${i + 1}`,
        key: String(a.apiKey || a.key || ''),
        enabled: a.enabled !== false && a.disabled !== true,
      })),
    };
  } catch (e) {
    log('pool-read-fail', { file: ACCOUNTS_FILE, error: String(e?.message ?? e) });
    return null;
  }
}

function health(key) {
  const s = state.get(keyId(key));
  if (!s) return { ok: true };
  if (s.until > Date.now()) return { ok: false, ...s };
  state.delete(keyId(key));
  return { ok: true };
}

/** Ordered candidate keys, starting after `skipIndex`, skipping cooled/dead rows. */
function candidates(pool, skipIndex = -1, tried = new Set()) {
  if (!pool) return [];
  const n = pool.accounts.length;
  const start = skipIndex >= 0 ? skipIndex : pool.activeIndex;
  const out = [];
  for (let step = 1; step <= n; step++) {
    const idx = (start + step) % n;
    const acc = pool.accounts[idx];
    if (!acc || !acc.enabled || acc.key.length < 20) continue;
    if (acc.key.includes('...') || acc.key.includes('*')) continue;
    if (tried.has(acc.key)) continue;
    if (!health(acc.key).ok) continue;
    out.push(acc);
  }
  return out;
}

function cool(key, reason, ms) {
  state.set(keyId(key), { until: Date.now() + ms, reason, hits: (state.get(keyId(key))?.hits ?? 0) + 1 });
}

/* -------------------------- dashboard io ------------------------- */
async function dashboardPost(pathname, timeoutMs = 60000) {
  try {
    const res = await fetch(`${DASHBOARD}${pathname}`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: '{}',
      signal: AbortSignal.timeout(timeoutMs),
    });
    const text = await res.text().catch(() => '');
    return { ok: res.ok, status: res.status, body: text.slice(0, 300) };
  } catch (e) {
    return { ok: false, error: String(e?.message ?? e) };
  }
}

async function rotateIp() {
  const r = await dashboardPost('/api/warp/rotate', 90000);
  log('warp-rotate', r);
  return r;
}

function syncDashboard(index, account) {
  if (!SYNC_DASHBOARD) return;
  // Fire-and-forget: keeps the dashboard's active selection in step with the
  // proxy so a later cold start does not resurrect a dead key.
  dashboardPost(`/api/select/${index}`, 15000).then((r) =>
    log('dashboard-select', { index, email: account?.email, ...r }),
  );
}

/* --------------------------- forwarding -------------------------- */
const HOP_BY_HOP = new Set([
  'connection',
  'keep-alive',
  'proxy-authenticate',
  'proxy-authorization',
  'te',
  'trailer',
  'transfer-encoding',
  'upgrade',
  'host',
  'content-length',
]);

function upstreamUrl(pathname) {
  let rest = pathname.replace(/^\/v1(?=\/|$)/, '');
  if (!rest.startsWith('/')) rest = '/' + rest;
  return UPSTREAM + rest;
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on('data', (c) => {
      size += c.length;
      if (size > MAX_BODY) {
        reject(new Error(`request body exceeds ${MAX_BODY} bytes`));
        req.destroy();
        return;
      }
      chunks.push(c);
    });
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

function forwardHeaders(req, key) {
  const h = {};
  for (const [k, v] of Object.entries(req.headers)) {
    if (HOP_BY_HOP.has(k.toLowerCase())) continue;
    if (k.toLowerCase() === 'authorization') continue;
    h[k] = Array.isArray(v) ? v.join(', ') : v;
  }
  h['authorization'] = `Bearer ${key}`;
  h['accept-encoding'] = 'identity';
  return h;
}

function sendJson(res, status, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(status, { 'content-type': 'application/json', 'content-length': Buffer.byteLength(body) });
  res.end(body);
}

function isLimit(status, bodyText) {
  if (status !== 429) return false;
  return true;
}

/* ----------------------------- server ---------------------------- */
const server = http.createServer(async (req, res) => {
  const started = Date.now();
  const url = new URL(req.url ?? '/', 'http://localhost');

  if (url.pathname === '/__pool/status') {
    const pool = loadPool();
    return sendJson(res, 200, {
      upstream: UPSTREAM,
      accountsFile: ACCOUNTS_FILE,
      activeIndex: pool?.activeIndex ?? null,
      accounts: (pool?.accounts ?? []).map((a) => {
        const h = health(a.key);
        return {
          i: a.i,
          email: a.email,
          key: mask(a.key),
          enabled: a.enabled,
          state: h.ok ? 'ready' : h.reason,
          until: h.ok ? null : new Date(h.until).toISOString(),
        };
      }),
    });
  }

  if (url.pathname === '/__pool/health') return sendJson(res, 200, { ok: true });

  if (!url.pathname.startsWith('/v1') && !url.pathname.startsWith('/zen')) {
    return sendJson(res, 404, { error: { type: 'not_found', message: `no route for ${url.pathname}` } });
  }

  let body;
  try {
    body = req.method === 'GET' || req.method === 'HEAD' ? undefined : await readBody(req);
  } catch (e) {
    return sendJson(res, 413, { error: { type: 'request_too_large', message: String(e?.message ?? e) } });
  }

  const tried = new Set();
  let skipIndex = -1;
  let pool = loadPool();
  let rotatedForThisRequest = false;
  let lastError = null;

  for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt++) {
    const list = candidates(pool, skipIndex, tried);
    if (list.length === 0) {
      // Pool exhausted for this request: try to rotate the IP once, then give up.
      if (!rotatedForThisRequest && ROTATE_IP_ON_LIMIT) {
        rotatedForThisRequest = true;
        await rotateIp();
        for (const k of [...state.keys()]) state.delete(k); // fresh IP = fresh chance
        pool = loadPool();
        continue;
      }
      log('pool-exhausted', { path: url.pathname, attempts: attempt, tried: tried.size });
      const soonest = [...state.values()].reduce(
        (min, s) => (s.until < min ? s.until : min),
        Number.POSITIVE_INFINITY,
      );
      const retryAfter = Number.isFinite(soonest) ? Math.max(1, Math.ceil((soonest - Date.now()) / 1000)) : 300;
      res.writeHead(429, {
        'content-type': 'application/json',
        'retry-after': String(retryAfter),
      });
      return res.end(
        JSON.stringify({
          error: {
            type: 'pool_exhausted',
            message: `All ${tried.size} usable key(s) are rate limited or dead. Next key frees up in ~${retryAfter}s. Add a fresh key at http://localhost:8099/.`,
            retry_after: retryAfter,
          },
        }),
      );
    }

    const acc = list[0];
    skipIndex = acc.i;
    tried.add(acc.key);

    let upstream;
    try {
      upstream = await fetch(upstreamUrl(url.pathname + url.search), {
        method: req.method,
        headers: forwardHeaders(req, acc.key),
        body,
      });
    } catch (e) {
      lastError = { type: 'upstream_unreachable', message: String(e?.message ?? e) };
      log('upstream-error', { attempt, email: acc.email, ...lastError });
      continue;
    }

    const status = upstream.status;

    if (status === 401 || status === 403) {
      const text = await upstream.text().catch(() => '');
      cool(acc.key, 'dead', DEAD_MS);
      log('key-dead', { attempt, email: acc.email, key: mask(acc.key), status, body: text.slice(0, 160) });
      lastError = { type: 'authentication_error', message: text.slice(0, 300) || 'Invalid credential' };
      continue; // next key, no IP rotation — a bad key is not a network problem
    }

    if (isLimit(status, '')) {
      const text = await upstream.text().catch(() => '');
      cool(acc.key, 'cooldown', COOLDOWN_MS);
      log('key-limited', { attempt, email: acc.email, key: mask(acc.key), status, body: text.slice(0, 160) });
      lastError = { type: 'rate_limit', message: text.slice(0, 300) || 'rate limited' };
      if (ROTATE_IP_ON_LIMIT) {
        rotatedForThisRequest = true;
        await rotateIp();
      }
      continue;
    }

    // Success (or a non-key error we must surface verbatim, e.g. 400 bad request).
    if (status === 200 && attempt > 1) log('rotated-ok', { attempt, email: acc.email, path: url.pathname });
    syncDashboard(acc.i, acc);

    const outHeaders = {};
    for (const [k, v] of upstream.headers.entries()) {
      const lk = k.toLowerCase();
      if (lk === 'content-length' || lk === 'content-encoding' || lk === 'transfer-encoding' || lk === 'connection') continue;
      outHeaders[k] = v;
    }
    res.writeHead(status, outHeaders);

    if (!upstream.body) return res.end();
    const stream = Readable.fromWeb(upstream.body);
    stream.on('error', (e) => {
      log('stream-error', { path: url.pathname, error: String(e?.message ?? e) });
      res.destroy();
    });
    stream.pipe(res);
    stream.on('end', () =>
      log('req', {
        method: req.method,
        path: url.pathname,
        status,
        email: acc.email,
        attempt,
        ms: Date.now() - started,
      }),
    );
    return;
  }

  log('req-failed', { path: url.pathname, attempts: MAX_ATTEMPTS, lastError });
  const rateLimited = lastError?.type === 'rate_limit';
  return sendJson(res, rateLimited ? 429 : lastError?.type === 'authentication_error' ? 401 : 502, {
    error: lastError ?? { type: 'upstream_error', message: 'all attempts failed' },
    pool: rateLimited ? 'every usable key returned a quota error; the limit is per account' : undefined,
  });
});

server.on('clientError', (err, socket) => {
  try { socket.end('HTTP/1.1 400 Bad Request\r\n\r\n'); } catch { /* ignore */ }
});

server.listen(PORT, HOST, () => {
  log('listen', {
    url: `http://${HOST}:${PORT}/v1`,
    upstream: UPSTREAM,
    dashboard: DASHBOARD,
    accountsFile: ACCOUNTS_FILE,
    log: LOG_FILE,
    maxAttempts: MAX_ATTEMPTS,
    rotateIpOnLimit: ROTATE_IP_ON_LIMIT,
  });
});

for (const sig of ['SIGINT', 'SIGTERM']) {
  process.on(sig, () => {
    log('shutdown', { signal: sig });
    server.close(() => process.exit(0));
    setTimeout(() => process.exit(0), 2000).unref?.();
  });
}
