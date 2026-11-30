// `claude-kvm-daemon serve` against a real target whose link is broken on purpose: cut, cut in the middle of a
// frame, frozen. The target is a Mac prepared with Tools/setup-mac-toolchain.sh, reached through an SSH tunnel
// this suite owns, so that it can break it.
//   node Tests/Chaos/chaos-check.mjs <path to claude-kvm-daemon>
//
// With MAC_HOST set, the target is that Mac:
//   MAC_HOST                    its address
//   MAC_VNC_USERNAME            the account, for SSH and for Screen Sharing
//   MAC_VNC_PASSWORD            its Screen Sharing password; written to a file only the daemon reads, never printed
//   MAC_SSH_KEY_FILE            the private key the Mac authorises
//   MAC_SSH_KNOWN_HOSTS_FILE    the Mac's host key, as ssh-keyscan prints it
//   CHAOS_SOAK_SECONDS          how long the quiet session at the end is held (default 0: skipped)
//   CHAOS_DAEMON_LOG            where the service's own log is left, the password struck out (default: nowhere)
// Without MAC_HOST the suite rehearses itself on this machine: the fake server of Tests/EndToEnd behind a relay.
import { spawn } from 'node:child_process';
import net from 'node:net';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { sshLink, relayLink } from './link.mjs';
import { createRfb } from '../EndToEnd/fake-rfb.mjs';
import { connect } from '../EndToEnd/mcp-client.mjs';

const DAEMON = process.argv[2];
if (!DAEMON) { console.error('Usage: node Tests/Chaos/chaos-check.mjs <path to claude-kvm-daemon>'); process.exit(2); }

const REAL = !!process.env.MAC_HOST;
const SOAK = parseInt(process.env.CHAOS_SOAK_SECONDS || '0', 10);
const PORT = 5901;
const FAKE_PORT = 5987;
const FAKE_PASSWORD = 'testpw12';

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ckvm-chaos-'));
const socketPath = `/tmp/ckvm-chaos-${process.pid}.sock`;
const profilesPath = path.join(dir, 'profiles.json');

let link, rfb = null, password;
if (REAL) {
  for (const name of ['MAC_VNC_USERNAME', 'MAC_VNC_PASSWORD', 'MAC_SSH_KEY_FILE', 'MAC_SSH_KNOWN_HOSTS_FILE']) {
    if (!process.env[name]) { console.error(`${name} is not set`); process.exit(2); }
  }
  password = process.env.MAC_VNC_PASSWORD;
  link = sshLink({
    user: process.env.MAC_VNC_USERNAME, host: process.env.MAC_HOST,
    keyFile: process.env.MAC_SSH_KEY_FILE, knownHostsFile: process.env.MAC_SSH_KNOWN_HOSTS_FILE, localPort: PORT,
  });
} else {
  password = FAKE_PASSWORD;
  rfb = createRfb(FAKE_PORT, FAKE_PASSWORD);
  await rfb.startServer();
  link = relayLink({ localPort: PORT, remotePort: FAKE_PORT });
}

fs.writeFileSync(path.join(dir, 'pw'), `${password}\n`, { mode: 0o600 });
fs.writeFileSync(path.join(dir, 'pw-wrong'), 'not-the-password-0\n', { mode: 0o600 });
const base = { host: '127.0.0.1', port: PORT, connect_timeout: 5 };
const username = REAL ? { username: process.env.MAC_VNC_USERNAME } : {};
fs.writeFileSync(profilesPath, JSON.stringify({
  version: 1,
  profiles: {
    mac: { ...base, ...username, password_file: path.join(dir, 'pw') },
    // An account of its own, so that it is a target of its own and the real account sees no failed login
    stranger: { ...base, username: 'claude-kvm-stranger', password_file: path.join(dir, 'pw-wrong') },
  },
}), { mode: 0o600 });

let passed = 0, failed = 0;
const check = (name, ok, detail = '') => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${name} ${detail}`); ok ? passed++ : failed++; };
const skip = (name, why) => console.log(`SKIP  ${name} (${why})`);
const section = (title) => console.log(`\n-- ${title}`);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const since = (t) => `${Date.now() - t} ms`;
let proc = null;
const cleanUp = () => { fs.rmSync(dir, { recursive: true, force: true }); };
setTimeout(async () => {
  console.log('TIMEOUT'); proc?.kill('SIGKILL'); await link.cut(); cleanUp(); process.exit(2);
}, (900 + SOAK) * 1000).unref();

function session() {
  const sock = net.connect(socketPath);
  let buf = '', id = 0;
  const waiting = new Map(), notes = [];
  let closed = false;
  sock.on('error', () => {});
  sock.on('close', () => { closed = true; });
  sock.on('data', (d) => {
    buf += d; let i;
    while ((i = buf.indexOf('\n')) >= 0) {
      const msg = JSON.parse(buf.slice(0, i)); buf = buf.slice(i + 1);
      if (msg.id !== undefined && waiting.has(msg.id)) { waiting.get(msg.id)(msg); waiting.delete(msg.id); } else notes.push(msg);
    }
  });
  const call = (method, params = {}, timeout = 30000) => new Promise((res) => {
    const myId = ++id;
    const timer = setTimeout(() => { waiting.delete(myId); res({ timedOut: true }); }, timeout);
    waiting.set(myId, (m) => { clearTimeout(timer); res(m); });
    sock.write(JSON.stringify({ id: myId, method, params }) + '\n');
  });
  const note = async (match, timeout) => {
    const end = Date.now() + timeout;
    for (;;) {
      const i = notes.findIndex(match);
      if (i >= 0) return notes.splice(i, 1)[0];
      if (Date.now() >= end) return null;
      await sleep(20);
    }
  };
  return { sock, notes, call, note, isClosed: () => closed, ready: new Promise((r) => sock.on('connect', r)) };
}
const state = (name) => (m) => m.method === 'state_changed' && m.params.state === name;
async function attached(profile) {
  const s = session(); await s.ready;
  await s.call('hello', { protocol: 2 });
  const answer = await s.call('attach', { profile });
  return { ...s, first: answer.result };
}
// Connected, by the answer to attach or by a notification after it.
async function connected(s, timeout) {
  if (s.first?.state === 'connected') return s.first;
  return (await s.note(state('connected'), timeout))?.params ?? null;
}

try {
  await link.up();
} catch (error) {
  // ssh has said why on its own line above
  console.log(`FAIL  the link to the target comes up: ${error.message}`);
  if (rfb) await rfb.stopServer();
  cleanUp();
  process.exit(1);
}
proc = spawn(DAEMON, ['serve', '--socket', socketPath, '--profiles', profilesPath, '--log']);
let stderr = '';
proc.stderr.on('data', (d) => { stderr += d; });
const exited = new Promise((resolve) => proc.on('exit', (code, signal) => resolve({ code, signal })));
for (let i = 0; i < 100 && !fs.existsSync(socketPath); i++) await sleep(50);
console.log(`target: ${REAL ? 'the Mac, through an SSH tunnel' : 'the fake server, through a relay (rehearsal)'}`);

// ── 1. The undisturbed session ────────────────────────────────────────────────────────────────────────────────
section('undisturbed');
let t0 = Date.now();
const a = await attached('mac');
const first = await connected(a, 30000);
check('the daemon connects to the target', !!first, `${since(t0)}, ${JSON.stringify(first?.display ?? a.first)}`);
if (!first) {
  console.log(stderr.split(password).join('<password>').split('\n').slice(-15).join('\n'));
  proc.kill('SIGKILL'); await link.cut(); cleanUp();
  console.log(`\n${passed}/${passed + failed} passed`); process.exit(1);
}
let st = (await a.call('status')).result;
const display = st?.display;
check('status shows the display', st?.state === 'connected' && display?.width > 0 && display?.height > 0, JSON.stringify(display));
t0 = Date.now();
let shot = (await a.call('screenshot')).result;
check('a screenshot at native size', shot?.width === display?.width && shot?.native_height === display?.height, `${shot?.width}x${shot?.height}, ${since(t0)}`);
shot = (await a.call('screenshot', { max_dimension: 1280 })).result;
check('and one scaled down', shot && Math.max(shot.width, shot.height) <= 1280, `${shot?.width}x${shot?.height}`);

// ── 2. What is typed arrives as it was typed ──────────────────────────────────────────────────────────────────
section('typing');
const LINES = ['hello world', 'Hello World 2026', 'UPPER lower 0123456789', '!@#$%^&*()_+-=[]{};:,./?'];
if (REAL) {
  // A .command file opens in Terminal, in front, and runs: cat keeps every line the daemon types. No permission
  // of macOS is needed for it, as it would be to drive Terminal by script.
  const prepared = link.remote(
    'mkdir -p ~/claude-kvm-e2e && cd ~/claude-kvm-e2e && rm -f typed.txt && cat > capture.command && chmod +x capture.command && open -a Terminal capture.command',
    '#!/bin/sh\nclear\nexec cat > "$HOME/claude-kvm-e2e/typed.txt"\n',
  );
  check('the Mac opens a terminal that keeps what is typed', prepared.ok, prepared.stderr.trim());
  await sleep(4000);
  for (const line of LINES) await a.call('key_type', { text: `${line}\n` });
  await a.call('key_combo', { key: 'ctrl+d' });
  await sleep(1500);
  const typed = link.remote('cat ~/claude-kvm-e2e/typed.txt; killall Terminal > /dev/null 2>&1; true');
  const got = typed.stdout.split('\n').filter((l) => l.length > 0);
  for (const [i, line] of LINES.entries()) check(`line ${i + 1} arrived verbatim`, got[i] === line, `expected ${JSON.stringify(line)}, got ${JSON.stringify(got[i] ?? null)}`);
  check('and nothing else did', got.length === LINES.length, `${got.length} line(s)`);
} else {
  const before = rfb.keyEvents.length;
  for (const line of LINES) await a.call('key_type', { text: `${line}\n` });
  check('the keys reach the target', rfb.keyEvents.length > before, `${rfb.keyEvents.length - before} key events`);
}

// ── 3. Two sessions on the one target ─────────────────────────────────────────────────────────────────────────
section('two sessions');
await a.call('mouse_move', { x: 200, y: 200 });
check('the session that sent input controls', (await a.call('status')).result?.controller === 'self');
const b = await attached('mac');
check('a second session shares the connection', b.first?.state === 'connected' && b.first?.sessions === 2, JSON.stringify({ state: b.first?.state, sessions: b.first?.sessions }));
check('it reads freely', (await b.call('screenshot', { max_dimension: 400 })).result?.width > 0);
check('its input is refused', (await b.call('mouse_move', { x: 210, y: 210 })).error?.code === 'not_controller');
check('take_control hands it over', (await b.call('take_control')).result?.controller === 'self');
check('the first session is told', !!(await a.note((n) => n.method === 'control_changed' && n.params.controller === 'other', 5000)));
check('and is refused in turn', (await a.call('mouse_move', { x: 200, y: 200 })).error?.code === 'not_controller');
b.sock.destroy();
await sleep(300);

// ── 4. The MCP server, as an agent's session uses it ──────────────────────────────────────────────────────────
section('MCP');
{
  const client = await connect({ command: DAEMON, args: ['mcp', '--socket', socketPath], env: { PATH: process.env.PATH, CLAUDE_KVM_PROFILE: 'mac' } });
  const text = (r) => r.content.filter((c) => c.type === 'text').map((c) => c.text).join('\n');
  check('the server tells the agent how its tools go together', (client.getInstructions() ?? '').length > 200);
  let r = await client.callTool({ name: 'status' });
  for (let i = 0; i < 50 && !text(r).includes('state: connected'); i++) { await sleep(200); r = await client.callTool({ name: 'status' }); }
  check('status over MCP', text(r).includes('state: connected'), text(r).split('\n')[0]);
  r = await client.callTool({ name: 'vnc_command', arguments: { action: 'screenshot' } });
  check('a screenshot over MCP', r.content.some((c) => c.type === 'image'));
  r = await client.callTool({ name: 'vnc_command', arguments: { action: 'nudge', dx: 9000000, dy: 0 } });
  check('a nudge off the display is refused', r.isError === true, text(r).split('\n')[0]);
  await client.close();
}

// ── 5. A session that stops reading ───────────────────────────────────────────────────────────────────────────
section('a session that stops reading');
{
  const stuck = await attached('mac');
  stuck.sock.pause();
  for (let i = 0; i < 40; i++) stuck.sock.write(JSON.stringify({ id: 1000 + i, method: 'screenshot', params: {} }) + '\n');
  const waits = [];
  let unanswered = 0;
  const until = Date.now() + 15000;
  while (Date.now() < until) {
    const t = Date.now();
    const answer = await a.call('status', {}, 14000);
    if (answer.timedOut) unanswered++;
    waits.push(Date.now() - t);
    await sleep(400);
  }
  // The service writes on its one thread: the others wait while it finds out that this session takes nothing.
  check('the others are answered meanwhile', unanswered === 0 && Math.max(...waits) < 7000, `longest wait ${Math.max(...waits)} ms; ${unanswered} unanswered`);
  stuck.sock.resume();
  for (let i = 0; i < 50 && !stuck.isClosed(); i++) await sleep(200);
  check('and the one that stopped is dropped', stuck.isClosed());
  st = (await a.call('status')).result;
  check('the target stays connected', st?.state === 'connected' && st?.sessions === 1, JSON.stringify({ state: st?.state, sessions: st?.sessions }));
}

// ── 6. The link is cut ────────────────────────────────────────────────────────────────────────────────────────
section('the link is cut');
a.notes.length = 0;
t0 = Date.now();
await link.cut();
let down = await a.note(state('reconnecting'), 20000);
check('the loss is noticed', !!down, `${since(t0)}, reason ${down?.params.reason}`);
check('and a retry is set', down?.params.retry_in_ms > 0, `retry in ${down?.params.retry_in_ms} ms`);
t0 = Date.now();
const during = await a.call('screenshot');
check('a request during the outage is not_connected, at once', during.error?.code === 'not_connected' && Date.now() - t0 < 1000, `${during.error?.code}, ${since(t0)}`);
await sleep(6000);
check('the outage stays an outage', (await a.call('status')).result?.state === 'reconnecting');
t0 = Date.now();
await link.up();
let up = await a.note(state('connected'), 60000);
check('the daemon reconnects by itself when the link returns', !!up, since(t0));
check('with the same display', up?.params.display?.width === display?.width && up?.params.display?.height === display?.height, JSON.stringify(up?.params.display));

// ── 7. The link is cut in the middle of a frame ───────────────────────────────────────────────────────────────
section('the link is cut in the middle of a frame');
a.notes.length = 0;
await a.call('take_control');
const inFlight = [];
for (let i = 0; i < 6; i++) inFlight.push(a.call('screenshot', {}, 25000));
inFlight.push(a.call('mouse_move', { x: 300, y: 300 }, 25000));
await sleep(150);
t0 = Date.now();
await link.cut();
const settled = await Promise.all(inFlight);
check('no request in flight is left hanging', settled.every((m) => !m.timedOut), `${settled.filter((m) => m.result).length} answered, ${settled.filter((m) => m.error).length} refused, ${settled.filter((m) => m.timedOut).length} hanging, ${since(t0)}`);
check('the loss is noticed', !!(await a.note(state('reconnecting'), 20000)), since(t0));
await link.up();
check('the daemon reconnects', !!(await a.note(state('connected'), 60000)));
shot = (await a.call('screenshot')).result;
check('and the next frame is whole', shot?.width === display?.width && shot?.height === display?.height, `${shot?.width}x${shot?.height}`);

// ── 8. The link goes silent without closing ───────────────────────────────────────────────────────────────────
section('the link goes silent');
a.notes.length = 0;
t0 = Date.now();
link.freeze();
down = await a.note(state('reconnecting'), 25000);
check('a silent target is declared lost within seconds', !!down && Date.now() - t0 < 20000, `${since(t0)}, reason ${down?.params.reason}`);
check('requests say so', (await a.call('screenshot')).error?.code === 'not_connected');
await sleep(8000);
check('attempts through the silent link fail, they do not hang', (await a.call('status', {}, 5000)).result?.state === 'reconnecting');
t0 = Date.now();
link.thaw();
check('the daemon reconnects when the link moves again', !!(await a.note(state('connected'), 90000)), since(t0));
check('and looks at the target again', (await a.call('screenshot', { max_dimension: 400 })).result?.width > 0);

// ── 9. A long quiet session ───────────────────────────────────────────────────────────────────────────────────
section('a long quiet session');
if (SOAK > 0) {
  a.notes.length = 0;
  const end = Date.now() + SOAK * 1000;
  let looks = 0, missed = 0;
  while (Date.now() < end) {
    await sleep(15000);
    looks++;
    if (!((await a.call('screenshot', { max_dimension: 400 })).result?.width > 0)) missed++;
  }
  check(`every look in ${SOAK} s is answered`, missed === 0, `${looks} looks, ${missed} missed`);
  const changes = a.notes.filter((n) => n.method === 'state_changed');
  check('the connection never changed state', changes.length === 0, `${changes.length} change(s)`);
  for (const n of changes) console.log(`      ${n.params.state} (${n.params.reason ?? 'no reason'}${n.params.reason_detail ? `: ${n.params.reason_detail}` : ''})`);
} else {
  skip('held session', 'CHAOS_SOAK_SECONDS is 0');
}

// ── 10. A login the target refuses ────────────────────────────────────────────────────────────────────────────
section('a refused login');
{
  const s = await attached('stranger');
  const refused = s.first?.state === 'auth_failed' ? s.first : (await s.note(state('auth_failed'), 30000))?.params;
  check('a refused login is auth_failed', !!refused, JSON.stringify({ state: refused?.state ?? s.first?.state, reason: refused?.reason ?? s.first?.reason }));
  s.notes.length = 0;
  await sleep(5000);
  check('and is not tried again', !s.notes.some(state('connecting')) && !s.notes.some(state('reconnecting')));
  check('requests say auth_failed', (await s.call('screenshot')).error?.code === 'auth_failed');
  check('the other target is untouched', (await a.call('status')).result?.state === 'connected');
  s.sock.destroy();
}

// ── The end ───────────────────────────────────────────────────────────────────────────────────────────────────
section('the end');
check('the log never holds the password', !stderr.includes(password) && !stderr.includes('not-the-password-0'));
a.sock.destroy();
proc.kill('SIGTERM');
const ex = await exited;
check('SIGTERM ends the service cleanly', ex.code === 0, JSON.stringify(ex));
await link.cut();
if (rfb) await rfb.stopServer();
if (process.env.CHAOS_DAEMON_LOG) {
  fs.writeFileSync(process.env.CHAOS_DAEMON_LOG, stderr.split(password).join('<password>').split('not-the-password-0').join('<password>'));
}
cleanUp();

console.log(`\n${passed}/${passed + failed} passed`);
process.exit(failed === 0 ? 0 : 1);
