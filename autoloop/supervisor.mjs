#!/usr/bin/env node
// stdout/stderr may be a pipe with a slow reader (Tee-Object, redirects, IDE
// capture). Node raises EAGAIN/EPIPE as an 'error' event on the stream and,
// unhandled, that kills the supervisor mid-recovery. Swallow it: the structured
// JSONL log in autoloop.log is the source of truth.
process.stdout.on('error', () => {});
process.stderr.on('error', () => {});
/**
 * OpenCode AutoLoop supervisor
 *
 * Watches an opencode session for provider limit / quota errors. On detection:
 *   1. send Ctrl+C to the child PTY
 *   2. open the key dashboard, select the next API key and write it into the CLI config
 *   3. restart opencode with the previous session (--continue) and prompt "hellow"
 *
 * Usage:
 *   node supervisor.mjs config.json
 *   node supervisor.mjs config.json --dry-run    (detect + log, never click or kill)
 *   node supervisor.mjs config.json --self-test  (read dashboard state, click nothing)
 *
 * Honest limitations:
 *   - Ctrl+C only works because the supervisor owns the child through a PTY.
 *     You cannot reliably deliver Ctrl+C to a terminal window you do not own.
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawn as cpSpawn } from 'node:child_process';
import { chromium } from 'playwright';
import { compileLimitPatterns } from './limit-patterns.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const argv = process.argv.slice(2);
const cfgFile = argv.find((a) => a.endsWith('.json'));
const cfg = JSON.parse(fs.readFileSync(path.resolve(cfgFile ?? path.join(__dirname, 'config.json')), 'utf8'));

const DRY_RUN = argv.includes('--dry-run') || Boolean(cfg.dryRun);
const SELF_TEST = argv.includes('--self-test');
const LOG_FILE = path.join(__dirname, 'autoloop.log');

const LIMIT_PATTERNS = compileLimitPatterns(cfg.limitPatterns);

function log(event, data = {}) {
  const line = JSON.stringify({ ts: new Date().toISOString(), event, ...data });
  try { fs.appendFileSync(LOG_FILE, line + '\n'); } catch { /* ignore */ }
  process.stdout.write(`\r\n[autoloop] ${line}\r\n`);
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/* ------------------------------------------------------------------ *
 * PTY backend
 * ------------------------------------------------------------------ */
async function loadPty() {
  for (const mod of ['@homebridge/node-pty-prebuilt-multiarch', 'node-pty']) {
    try {
      const m = await import(mod);
      const spawn = m.spawn ?? m.default?.spawn;
      if (typeof spawn === 'function') return { spawn, mod };
    } catch { /* try next */ }
  }
  return null;
}

const pty = await loadPty();
log('boot', {
  dryRun: DRY_RUN,
  selfTest: SELF_TEST,
  pty: pty ? pty.mod : 'none (fallback child_process, taskkill instead of Ctrl+C)',
  node: process.version,
});

/* ------------------------------------------------------------------ *
 * Dashboard driver (Playwright)
 * ------------------------------------------------------------------ */
async function readDashboard(page) {
  return page.evaluate(() => {
    const list = document.querySelector('#keysList');
    const rows = list ? [...list.children] : [];
    const cliKeys = [];
    rows.forEach((row) => {
      const b = row.querySelector('button[onclick^="useInCli("]');
      if (b) {
        const m = b.getAttribute('onclick').match(/\d+/);
        if (m) cliKeys.push(Number(m[0]));
      }
    });

    const globals = {};
    for (const k of ['keys', 'selectedIndex', 'selected', 'currentKey', 'activeKey', 'state', 'clients']) {
      const v = window[k];
      if (typeof v === 'number' || typeof v === 'string' || typeof v === 'boolean') globals[k] = v;
      else if (Array.isArray(v)) globals[k] = { len: v.length };
    }

    const activeRow = rows.findIndex((row) => row.querySelector('.btn-active'));
    const text = (sel) => document.querySelector(sel)?.textContent?.trim() ?? null;

    return {
      rows: rows.length,
      cliKeys,
      activeRow,
      globals,
      statActive: text('#statActive'),
      statSelected: text('#statSelected'),
    };
  });
}

async function fetchPool() {
  try {
    const url = new URL('/api/accounts', cfg.dashboardUrl).toString();
    const res = await fetch(url, { signal: AbortSignal.timeout(5000) });
    if (!res.ok) return null;
    const data = await res.json();
    const accounts = Array.isArray(data.accounts) ? data.accounts : [];
    return {
      activeIndex: typeof data.activeIndex === 'number' ? data.activeIndex : -1,
      accounts: accounts.map((a, i) => ({
        i,
        email: a.email ?? null,
        hasKey: typeof a.apiKey === 'string' && a.apiKey.length > 0,
        enabled: a.enabled !== false && a.disabled !== true,
      })),
    };
  } catch { return null; }
}

// Next account that actually holds a key and is enabled. Keyless rows make
// applyCliSync throw "No API key stored on that account", so they are skipped.
function pickNextUsable(pool) {
  if (!pool || !pool.accounts.length) return null;
  const n = pool.accounts.length;
  const start = pool.activeIndex >= 0 ? pool.activeIndex : 0;
  for (let step = 1; step <= n; step++) {
    const idx = (start + step) % n;
    const acc = pool.accounts[idx];
    if (acc && acc.hasKey && acc.enabled) return idx;
  }
  return null;
}

function pickNextKeyIndex(state) {
  const total =
    Number.isFinite(state.globals?.selectedIndex) && state.globals?.keys?.len
      ? state.globals.keys.len
      : null;

  // Preferred: the dashboard's own selection state.
  if (total && Number.isFinite(state.globals.selectedIndex)) {
    return (state.globals.selectedIndex + 1) % total;
  }

  // Fallback: rows are 1:1 with key indices; advance one row past the active key.
  if (state.rows > 0 && state.activeRow >= 0) {
    const next = (state.activeRow + 1) % state.rows;
    return next === state.activeRow ? state.cliKeys[0] ?? null : next;
  }

  // Last resort: first key we can actually drive.
  if (state.cliKeys.length) return state.cliKeys[0];
  return null;
}

async function withDashboard(fn) {
  const browser = await chromium.launch({ headless: cfg.headless !== false });
  try {
    const page = await browser.newPage();
    page.on('dialog', (d) => d.accept().catch(() => {}));
    await page.goto(cfg.dashboardUrl, { waitUntil: 'domcontentloaded', timeout: cfg.navTimeoutMs ?? 20000 });
    await page.waitForSelector('#keysList', { timeout: 15000 });
    return await fn(page);
  } finally {
    await browser.close().catch(() => {});
  }
}

async function rotateKey() {
  const pool = await fetchPool();
  return withDashboard(async (page) => {
    const state = await readDashboard(page);
    const nextIdx = pool ? pickNextUsable(pool) : pickNextKeyIndex(state);
    log('dashboard-state', { ...state, pool, nextIdx });

    if (nextIdx === null) return { ok: false, reason: 'no-usable-keys' };

    if (DRY_RUN) return { ok: true, dryRun: true, nextIdx };

    // Select the key in the dashboard, then persist it into the opencode CLI config.
    await page.evaluate((i) => {
      try { window.selectKey?.(i); } catch { /* noop */ }
    }, nextIdx);
    await sleep(400);
    await page.evaluate((i) => {
      try { window.useInCli?.(i); } catch { /* noop */ }
    }, nextIdx);
    await sleep(1200);
    const toastText = ((await page.textContent('#toastContainer').catch(() => '')) ?? '').trim();
    log('cli-sync-check', { nextIdx, toast: toastText.slice(0, 200) });
    return { ok: true, nextIdx, toast: toastText.slice(0, 200) };
  });
}

/* ------------------------------------------------------------------ *
 * Self test: read-only proof that the driver can see the dashboard
 * ------------------------------------------------------------------ */
if (SELF_TEST) {
  try {
    const pool = await fetchPool();
    const out = await withDashboard(async (page) => {
      const state = await readDashboard(page);
      return { ...state, nextIdx: pickNextKeyIndex(state), nextUsable: pickNextUsable(pool), pool };
    });
    log('self-test-ok', out);
    console.log(JSON.stringify(out, null, 2));
    process.exit(0);
  } catch (err) {
    log('self-test-fail', { error: String(err?.message ?? err) });
    process.exit(1);
  }
}

/* ------------------------------------------------------------------ *
 * Fail-safe: defer to dashboard recovery
 *
 * The dashboard proxy now performs its own boss-only 429 recovery
 * (role/session detection, key switch, transparent retry).
 * Workers and the jev decision endpoint are excluded from recovery. If that
 * is enabled this supervisor must not race it: no key switching,
 * no opencode restart. Reads recovery.json
 * directly and the dashboard status API; anything indeterminate counts
 * as enabled so the safe default is to stand down.
 * Reversible: set "respectDashboardRecovery": false in config.json.
 * ------------------------------------------------------------------ */
async function dashboardRecoveryEnabled() {
  if (cfg.respectDashboardRecovery === false) return { enabled: false, source: 'disabled-by-config' };

  const home = process.env.USERPROFILE || process.env.HOME || '';
  const recoveryFile = cfg.recoveryConfigFile || path.join(home, '.config', 'opencode', 'recovery.json');

  let fileEnabled;
  try {
    const j = JSON.parse(fs.readFileSync(recoveryFile, 'utf8'));
    if (typeof j?.enabled === 'boolean') fileEnabled = j.enabled;
  } catch { /* missing or unreadable: fall through to API/default */ }

  try {
    const url = new URL('/api/recovery/status', cfg.dashboardUrl).toString();
    const res = await fetch(url, { signal: AbortSignal.timeout(cfg.recoveryProbeTimeoutMs ?? 3000) });
    if (res.ok) {
      const data = await res.json();
      if (typeof data?.config?.enabled === 'boolean') {
        return { enabled: data.config.enabled, source: 'dashboard-status' };
      }
    }
  } catch { /* dashboard down or pre-recovery build */ }

  if (typeof fileEnabled === 'boolean') return { enabled: fileEnabled, source: 'recovery.json' };
  return { enabled: true, source: 'default-enabled' };
}

const recovery = await dashboardRecoveryEnabled();
if (recovery.enabled) {
  log('dashboard-recovery-active', {
    note: 'dashboard owns limit recovery; supervisor not spawning opencode',
    source: recovery.source,
    override: 'set respectDashboardRecovery=false in autoloop/config.json',
  });
  process.exit(0);
}

/* ------------------------------------------------------------------ *
 * opencode runner
 * ------------------------------------------------------------------ */
function buildCommand() {
  const args = [...(cfg.restartArgs ?? [])];
  if (cfg.agent) args.push('--agent', cfg.agent);
  // node-pty cannot execute a .cmd shim directly on Windows; go through cmd.exe.
  return { file: 'cmd.exe', args: ['/d', '/s', '/c', cfg.command, ...args] };
}

let currentHandle = null;

function hardKill(handle) {
  if (!handle) return;
  const { child } = handle;
  try { child.kill?.(); } catch { /* noop */ }
  try {
    if (child.pid) cpSpawn('taskkill', ['/PID', String(child.pid), '/F', '/T'], { stdio: 'ignore' });
  } catch { /* noop */ }
}

function stopChild(handle) {
  if (!handle) return;
  const { child, isPty } = handle;
  try {
    if (isPty) {
      child.write('\x03'); // ETX == Ctrl+C at the terminal layer
    } else if (child.pid) {
      cpSpawn('taskkill', ['/PID', String(child.pid), '/T'], { stdio: 'ignore' });
    }
  } catch (e) {
    log('stop-child-fail', { error: String(e?.message ?? e) });
  }
}

process.on('SIGINT', () => {
  log('operator-sigint');
  hardKill(currentHandle);
  process.exit(0);
});

function runOnce(attempt) {
  return new Promise((resolve) => {
    const { file, args } = buildCommand();
    const spawnOpts = {
      name: 'xterm-256color',
      cols: process.stdout.columns || 120,
      rows: process.stdout.rows || 32,
      cwd: cfg.cwd,
      env: process.env,
    };

    let child;
    const isPty = Boolean(pty);
    let settled = false;
    let trigger = null;
    let buffer = '';
    let killTimer = null;
    let restoreRaw = false;
    let onStdin = null;
    let onResize = null;

    const settle = (reason, extra = {}) => {
      if (settled) return;
      settled = true;
      if (killTimer) clearTimeout(killTimer);
      if (onStdin) process.stdin.off('data', onStdin);
      if (onResize) process.stdout.off('resize', onResize);
      if (restoreRaw) { try { process.stdin.setRawMode(false); } catch { /* ignore */ } }
      currentHandle = null;
      resolve({ reason, ...extra });
    };

    const onHit = (source) => {
      if (trigger) return;
      trigger = source;
      log('limit-detected', { pattern: source, attempt });
      stopChild(currentHandle); // real Ctrl+C into the PTY
      killTimer = setTimeout(() => {
        log('ctrlc-timeout', { ms: cfg.ctrlCWaitMs ?? 8000, note: 'forcing kill' });
        hardKill(currentHandle);
        setTimeout(() => settle('limit', { pattern: source, attempt, forced: true }), 400);
      }, cfg.ctrlCWaitMs ?? 8000);
    };

    if (isPty) {
      child = pty.spawn(file, args, spawnOpts);
      currentHandle = { child, isPty: true };
      // Forward keystrokes and terminal size into the PTY so the supervisor can be
      // used as the real interactive terminal.
      try {
        if (process.stdin.isTTY && typeof process.stdin.setRawMode === 'function') {
          process.stdin.setRawMode(true);
          restoreRaw = true;
        }
        process.stdin.resume?.();
      } catch { /* ignore */ }
      onStdin = (d) => { try { child.write(d.toString()); } catch { /* ignore */ } };
      process.stdin.on('data', onStdin);
      onResize = () => {
        try { child.resize(process.stdout.columns || 120, process.stdout.rows || 32); } catch { /* ignore */ }
      };
      process.stdout.on('resize', onResize);
      child.onData((d) => {
        try { process.stdout.write(d); } catch { /* stdout gone */ }
        if (trigger) return;
        buffer = (buffer + d).slice(-8192);
        const hit = LIMIT_PATTERNS.find((re) => re.test(buffer));
        if (hit) onHit(hit.source);
      });
      child.onExit(({ exitCode }) => {
        if (trigger) settle('limit', { pattern: trigger, attempt, exitCode });
        else settle('exit', { exitCode, attempt });
      });
    } else {
      child = cpSpawn(file, args, { cwd: cfg.cwd, env: process.env, stdio: ['inherit', 'pipe', 'pipe'] });
      currentHandle = { child, isPty: false };
      const scan = (d) => {
        const s = d.toString();
        try { process.stdout.write(s); } catch { /* stdout gone */ }
        if (trigger) return;
        buffer = (buffer + s).slice(-8192);
        const hit = LIMIT_PATTERNS.find((re) => re.test(buffer));
        if (hit) onHit(hit.source);
      };
      child.stdout?.on('data', scan);
      child.stderr?.on('data', scan);
      child.on('exit', (code) => {
        if (trigger) settle('limit', { pattern: trigger, attempt, exitCode: code });
        else settle('exit', { exitCode: code, attempt });
      });
    }
  });
}

/* ------------------------------------------------------------------ *
 * Main loop
 * ------------------------------------------------------------------ */
let restarts = 0;
let dashboardFails = 0;
let consecutiveExitFailures = 0;
let lastTriggerAt = 0;

while (restarts <= (cfg.maxRestarts ?? 50)) {
  log('spawn', { attempt: restarts, args: cfg.restartArgs });

  const result = await runOnce(restarts);
  log('child-finished', result);

  if (result.reason === 'exit') {
    if (restarts === 0 && result.exitCode === 0) {
      log('clean-exit', { note: 'operator closed opencode; supervisor stopping' });
      break;
    }
    if (result.exitCode === 0) {
      log('clean-exit', { note: 'session ended normally' });
      break;
    }
    // Non-zero exit without a limit pattern: one bounded retry, then stop.
    consecutiveExitFailures += 1;
    if (consecutiveExitFailures > 1) {
      log('abort', { note: 'non-zero exit retry exhausted', exitCode: result.exitCode });
      break;
    }
    if (dashboardFails >= (cfg.maxConsecutiveDashboardFails ?? 2)) break;
  }

  if (result.reason === 'limit') {
    consecutiveExitFailures = 0;
    const now = Date.now();
    if (now - lastTriggerAt < (cfg.guardMs ?? 20000)) {
      log('guard-skip', { sinceLastTriggerMs: now - lastTriggerAt });
      await sleep(cfg.cooldownMs ?? 5000);
      continue;
    }
    lastTriggerAt = now;
  }

  restarts += 1;

  try {
    const r = await rotateKey();
    log('key-switch-result', r);
    if (!r.ok && !r.dryRun) {
      dashboardFails += 1;
      log('dashboard-fail', { count: dashboardFails, reason: r.reason });
      if (dashboardFails >= (cfg.maxConsecutiveDashboardFails ?? 2)) {
        log('abort', { note: 'dashboard recovery failed repeatedly' });
        break;
      }
    } else {
      dashboardFails = 0;
    }
  } catch (err) {
    dashboardFails += 1;
    log('dashboard-error', { error: String(err?.message ?? err), count: dashboardFails });
    if (dashboardFails >= (cfg.maxConsecutiveDashboardFails ?? 2)) {
      log('abort', { note: 'dashboard unreachable' });
      break;
    }
  }

  if (DRY_RUN) {
    log('dry-run-stop', { note: 'detection worked; no restart performed in dry-run' });
    break;
  }

  await sleep(cfg.cooldownMs ?? 5000);
}

log('supervisor-exit', { restarts });

// A lingering ConPTY handle keeps the event loop alive; exit explicitly.
process.exit(0);
