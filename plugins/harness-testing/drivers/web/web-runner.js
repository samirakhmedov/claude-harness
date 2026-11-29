#!/usr/bin/env node
'use strict';
// Runner for the web driver (interface 1). The bash driver calls this file once per operation; every call
// connects to a headless Chromium over CDP (chromium.connectOverCDP), does its work and exits, so a
// browser session outlives the calls. Playwright is only resolved, never installed: it is looked up in
// HARNESS_PLAYWRIGHT_DIR, the project (CLAUDE_PROJECT_DIR, then the current directory), HARNESS_HOME and
// the global npm root (skipped when HARNESS_WEB_NO_NPM_GLOBAL is set).
//
// Usage: node web-runner.js <op> [args]
//   ping                                  JSON line {ok, version, executable}; exit 1 with {ok:false, reason}
//   launch-browser <profile-dir> <port>   starts a detached headless Chromium, prints its pid
//   probe <cdp-url>                       exit 0 when the CDP endpoint answers, else 10
//   navigate <cdp-url> <url>
//   screenshot <cdp-url> <outfile> <width|0>
//   snapshot <cdp-url>                    compact accessibility lines: role "name" value="v"
//   logs <cdp-url> <logfile>              collector: appends "<epoch> <kind> <text>" until the browser goes away
//   close <cdp-url>                       closes every page and disconnects
// Exit codes: 0 ok, 1 failed, 10 browser unreachable, 11 timeout.
// Environment: HARNESS_DRIVER_TIMEOUT (seconds, per call), HARNESS_WEB_BOOT_TIMEOUT (seconds for
// launch-browser, default 30), HARNESS_WEB_NO_SANDBOX=1 (adds --no-sandbox, for containers).

const fs = require('fs');
const http = require('http');
const cp = require('child_process');

function fail(code, msg) {
  process.stderr.write('web-runner: ' + msg + '\n');
  process.exit(code);
}

function emit(obj) {
  process.stdout.write(JSON.stringify(obj) + '\n');
}

function searchDirs() {
  const dirs = [];
  const add = (d) => {
    if (d && dirs.indexOf(d) < 0) dirs.push(d);
  };
  add(process.env.HARNESS_PLAYWRIGHT_DIR);
  add(process.env.CLAUDE_PROJECT_DIR);
  add(process.cwd());
  add(process.env.HARNESS_HOME);
  if (!process.env.HARNESS_WEB_NO_NPM_GLOBAL) {
    try {
      add(
        cp
          .execFileSync('npm', ['root', '-g'], { encoding: 'utf8', timeout: 8000, stdio: ['ignore', 'pipe', 'ignore'] })
          .trim()
      );
    } catch (e) {
      // npm absent or failing: the other directories still apply
    }
  }
  return dirs;
}

function resolvePlaywright() {
  const dirs = searchDirs();
  for (const dir of dirs) {
    for (const name of ['playwright', 'playwright-core']) {
      let file;
      try {
        file = require.resolve(name, { paths: [dir] });
      } catch (e) {
        continue;
      }
      let mod;
      try {
        mod = require(file);
      } catch (e) {
        continue;
      }
      if (!mod || !mod.chromium) continue;
      let version = '';
      try {
        version = require(require.resolve(name + '/package.json', { paths: [dir] })).version || '';
      } catch (e) {
        // the version is informational only
      }
      return { name, dir, mod, version };
    }
  }
  return null;
}

function requirePlaywright() {
  const pw = resolvePlaywright();
  if (!pw) fail(1, 'playwright is not resolvable (run: npm i -D playwright && npx playwright install chromium)');
  return pw;
}

function executableOf(pw) {
  try {
    return pw.mod.chromium.executablePath() || '';
  } catch (e) {
    return '';
  }
}

function ping() {
  const pw = resolvePlaywright();
  if (!pw) {
    emit({
      ok: false,
      reason: 'playwright is not resolvable from HARNESS_PLAYWRIGHT_DIR, the project, HARNESS_HOME or the global npm root',
    });
    process.exit(1);
  }
  const exe = executableOf(pw);
  if (!exe || !fs.existsSync(exe)) {
    emit({ ok: false, reason: 'playwright found (' + pw.name + ') but its Chromium executable is missing' });
    process.exit(1);
  }
  emit({ ok: true, version: pw.name + ' ' + pw.version, executable: exe });
}

// httpOk <url> <ms>: resolves true when GET url answers 2xx within the limit.
function httpOk(url, ms) {
  return new Promise((resolve) => {
    let req;
    try {
      req = http.get(url, { timeout: ms }, (res) => {
        res.resume();
        resolve(res.statusCode >= 200 && res.statusCode < 300);
      });
    } catch (e) {
      resolve(false);
      return;
    }
    req.on('timeout', () => {
      req.destroy();
      resolve(false);
    });
    req.on('error', () => resolve(false));
  });
}

function baseUrl(cdp) {
  return String(cdp).replace(/\/+$/, '');
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function watchdog(seconds) {
  const t = setTimeout(() => fail(11, 'timed out after ' + seconds + ' s'), seconds * 1000);
  t.unref();
}

function opSeconds() {
  const n = parseInt(process.env.HARNESS_DRIVER_TIMEOUT || '60', 10);
  return Math.max(5, (isNaN(n) ? 60 : n) - 3);
}

async function connect(cdp) {
  const pw = requirePlaywright();
  try {
    return await pw.mod.chromium.connectOverCDP(baseUrl(cdp), { timeout: 10000 });
  } catch (e) {
    return fail(10, 'cannot connect to ' + cdp + ': ' + e.message);
  }
}

async function contextOf(browser) {
  const ctxs = browser.contexts();
  return ctxs.length > 0 ? ctxs[0] : browser.newContext();
}

// activePage <browser> <create>: the most recently opened page, or a new one when create is true.
async function activePage(browser, create) {
  const ctx = await contextOf(browser);
  const pages = ctx.pages();
  if (pages.length > 0) return pages[pages.length - 1];
  return create ? ctx.newPage() : null;
}

async function launchBrowser(profile, port) {
  const pw = requirePlaywright();
  const exe = executableOf(pw);
  if (!exe || !fs.existsSync(exe)) fail(1, 'no Chromium executable (run: npx playwright install chromium)');
  const secs = parseInt(process.env.HARNESS_WEB_BOOT_TIMEOUT || '30', 10) || 30;
  watchdog(secs + 5);
  fs.mkdirSync(profile, { recursive: true });
  const args = [
    '--remote-debugging-address=127.0.0.1',
    '--remote-debugging-port=' + port,
    '--user-data-dir=' + profile,
    '--headless=new',
    '--no-first-run',
    '--no-default-browser-check',
    '--disable-gpu',
    'about:blank',
  ];
  if (process.env.HARNESS_WEB_NO_SANDBOX === '1') args.unshift('--no-sandbox');
  const child = cp.spawn(exe, args, { detached: true, stdio: 'ignore' });
  let spawnError = null;
  child.on('error', (e) => {
    spawnError = e;
  });
  child.unref();
  const deadline = Date.now() + secs * 1000;
  while (Date.now() < deadline) {
    if (spawnError) fail(1, 'cannot start Chromium: ' + spawnError.message);
    if (await httpOk('http://127.0.0.1:' + port + '/json/version', 1000)) {
      process.stdout.write(String(child.pid) + '\n');
      process.exit(0);
    }
    await sleep(250);
  }
  try {
    process.kill(child.pid, 'SIGTERM');
  } catch (e) {
    // already gone
  }
  fail(11, 'Chromium did not answer on port ' + port + ' within ' + secs + ' s');
}

async function probe(cdp) {
  const ok = await httpOk(baseUrl(cdp) + '/json/version', 3000);
  if (!ok) fail(10, 'no CDP endpoint at ' + cdp);
}

async function navigate(cdp, url) {
  const browser = await connect(cdp);
  const page = await activePage(browser, true);
  await page.goto(url, { waitUntil: 'load', timeout: opSeconds() * 1000 });
  await browser.close().catch(() => {});
}

async function screenshot(cdp, outfile, width) {
  const browser = await connect(cdp);
  const page = await activePage(browser, false);
  if (!page) fail(1, 'no open page to capture');
  const w = parseInt(width, 10) || 0;
  if (w > 0) {
    const inner = await page.evaluate(() => ({ w: window.innerWidth, h: window.innerHeight }));
    const scale = inner.w > w ? w / inner.w : 1;
    const client = await page.context().newCDPSession(page);
    const shot = await client.send('Page.captureScreenshot', {
      format: 'png',
      clip: { x: 0, y: 0, width: inner.w, height: inner.h, scale },
    });
    fs.writeFileSync(outfile, Buffer.from(shot.data, 'base64'));
  } else {
    await page.screenshot({ path: outfile });
  }
  await browser.close().catch(() => {});
}

const NOISE_ROLES = ['none', 'presentation', 'generic', 'StaticText', 'InlineTextBox', 'LineBreak'];

async function snapshot(cdp) {
  const browser = await connect(cdp);
  const page = await activePage(browser, false);
  if (!page) {
    process.stdout.write('(no open page)\n');
    await browser.close().catch(() => {});
    return;
  }
  const client = await page.context().newCDPSession(page);
  const tree = await client.send('Accessibility.getFullAXTree');
  const nodes = tree.nodes || [];
  const byId = new Map();
  nodes.forEach((n) => byId.set(n.nodeId, n));
  const lines = [];
  const walk = (n, depth) => {
    const role = n.role && n.role.value ? String(n.role.value) : '';
    const name = n.name && n.name.value ? String(n.name.value).replace(/\s+/g, ' ') : '';
    const value = n.value && n.value.value !== undefined ? String(n.value.value).replace(/\s+/g, ' ') : '';
    const keep = !n.ignored && role && NOISE_ROLES.indexOf(role) < 0 && (name || value);
    if (keep) {
      let line = ' '.repeat(depth) + role + (name ? ' "' + name.slice(0, 120) + '"' : '');
      if (value) line += ' value="' + value.slice(0, 120) + '"';
      lines.push(line);
    }
    (n.childIds || []).forEach((id) => {
      const child = byId.get(id);
      if (child) walk(child, keep ? depth + 1 : depth);
    });
  };
  nodes.filter((n) => !n.parentId || !byId.has(n.parentId)).forEach((n) => walk(n, 0));
  process.stdout.write((lines.length > 0 ? lines.join('\n') : '(empty accessibility tree)') + '\n');
  await browser.close().catch(() => {});
}

async function collect(cdp, file) {
  fs.appendFileSync(file, '');
  const browser = await connect(cdp);
  const write = (kind, text) => {
    const epoch = Math.floor(Date.now() / 1000);
    const flat = String(text).replace(/\s+/g, ' ').slice(0, 500);
    fs.appendFileSync(file, epoch + ' ' + kind + ' ' + flat + '\n');
  };
  const hook = (page) => {
    page.on('console', (m) => write('console.' + m.type(), m.text()));
    page.on('pageerror', (e) => write('pageerror', e.message));
    page.on('response', (r) => write('net', r.status() + ' ' + r.request().method() + ' ' + r.url()));
    page.on('requestfailed', (r) => {
      const f = r.failure();
      write('netfail', (f ? f.errorText : 'failed') + ' ' + r.method() + ' ' + r.url());
    });
  };
  const ctx = await contextOf(browser);
  ctx.pages().forEach(hook);
  ctx.on('page', hook);
  browser.on('disconnected', () => process.exit(0));
  await new Promise(() => {});
}

async function closeAll(cdp) {
  const browser = await connect(cdp);
  for (const ctx of browser.contexts()) {
    for (const page of ctx.pages()) await page.close().catch(() => {});
  }
  await browser.close().catch(() => {});
}

async function main() {
  const [op, ...args] = process.argv.slice(2);
  const need = (n) => {
    if (args.length < n) fail(1, op + ': missing arguments');
  };
  if (op === 'ping') return ping();
  if (op === 'launch-browser') {
    need(2);
    return launchBrowser(args[0], args[1]);
  }
  if (op === 'probe') {
    need(1);
    return probe(args[0]);
  }
  if (op === 'logs') {
    need(2);
    return collect(args[0], args[1]);
  }
  watchdog(opSeconds());
  if (op === 'navigate') {
    need(2);
    return navigate(args[0], args[1]);
  }
  if (op === 'screenshot') {
    need(3);
    return screenshot(args[0], args[1], args[2]);
  }
  if (op === 'snapshot') {
    need(1);
    return snapshot(args[0]);
  }
  if (op === 'close') {
    need(1);
    return closeAll(args[0]);
  }
  return fail(1, 'unknown runner op: ' + op);
}

main().then(
  () => process.exit(0),
  (e) => fail(1, e && e.message ? e.message : String(e))
);
