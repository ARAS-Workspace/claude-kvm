// `claude-kvm-daemon serve` against a fake VNC server: connect, lose, reconnect, idle close, auth.
//   node serve-vnc-check.mjs <path to claude-kvm-daemon>
import { spawn } from 'node:child_process';
import net from 'node:net';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRfb } from './fake-rfb.mjs';

const DAEMON = process.argv[2];
const PORT = 5998, PASSWORD = 'testpw12';
const rfb = createRfb(PORT, PASSWORD);
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ckvm-vnc-'));
const socketPath = path.join(dir, 'daemon.sock');
const profilesPath = path.join(dir, 'profiles.json');
fs.writeFileSync(path.join(dir, 'good'), PASSWORD + '\n', { mode: 0o600 });
fs.writeFileSync(path.join(dir, 'bad'), 'wrongpw1\n', { mode: 0o600 });
const base = { host: '127.0.0.1', port: PORT, idle_timeout: 2, connect_timeout: 3 };
fs.writeFileSync(profilesPath, JSON.stringify({
  version: 1,
  profiles: {
    good: { ...base, password_file: path.join(dir, 'good') },
    bad: { ...base, username: 'other', password_file: path.join(dir, 'bad') },
  },
}));

let passed = 0, failed = 0;
const check = (name, ok, detail = '') => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${name} ${detail}`); ok ? passed++ : failed++; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
setTimeout(() => { console.log('TIMEOUT'); proc?.kill('SIGKILL'); process.exit(2); }, 120000).unref();

function session() {
  const sock = net.connect(socketPath);
  let buf = '', id = 0;
  const waiting = new Map(), notes = [];
  sock.on('data', (d) => {
    buf += d; let i;
    while ((i = buf.indexOf('\n')) >= 0) {
      const msg = JSON.parse(buf.slice(0, i)); buf = buf.slice(i + 1);
      if (msg.id !== undefined && waiting.has(msg.id)) { waiting.get(msg.id)(msg); waiting.delete(msg.id); } else notes.push(msg);
    }
  });
  sock.on('error', () => {});
  const s = {
    notes, sock,
    ready: new Promise((res) => sock.on('connect', res)),
    call(method, params = {}) { const myId = ++id; return new Promise((res) => { waiting.set(myId, res); sock.write(JSON.stringify({ id: myId, method, params }) + '\n'); }); },
    async note(pred, ms = 8000) { const t0 = Date.now(); while (Date.now() - t0 < ms) { const n = notes.find(pred); if (n) { notes.splice(notes.indexOf(n), 1); return n; } await sleep(20); } return null; },
    async open(profile) { await s.ready; await s.call('hello', { protocol: 2 }); return (await s.call('attach', { profile })).result; },
  };
  return s;
}
const state = (name) => (n) => n.method === 'state_changed' && n.params.state === name;

const proc = spawn(DAEMON, ['serve', '--socket', socketPath, '--profiles', profilesPath, '--log']);
let stderr = '';
proc.stderr.on('data', (d) => { stderr += d; });
const exited = new Promise((r) => proc.on('exit', (code, sig) => r({ code, sig })));
for (let i = 0; i < 50 && !fs.existsSync(socketPath); i++) await sleep(50);

// 1. Target down at attach: attach does not wait, retries are announced.
const a = session();
const t0 = Date.now();
const first = await a.open('good');
check('attach returns at once while the target is down', first?.state === 'connecting' && Date.now() - t0 < 500, `${Date.now() - t0} ms`);
const down = await a.note(state('reconnecting'));
check('failure announced with reason and retry time', down?.params.reason === 'unreachable' && down?.params.retry_in_ms === 1000, JSON.stringify(down?.params));
check('request during the outage is not_connected, quickly', await (async () => { const t = Date.now(); const r = await a.call('screenshot'); return r.error?.code === 'not_connected' && Date.now() - t < 500; })());

// 2. Target comes up: the service connects by itself.
await rfb.startServer();
const up = await a.note(state('connected'), 10000);
check('connects by itself when the target comes up', up?.params.display?.width === 1600 && up?.params.display?.height === 1000, JSON.stringify(up?.params));
check('password came from password_file', !rfb.hasDES || rfb.authOK === 1);
const st = (await a.call('status')).result;
check('status shows the display', st?.state === 'connected' && st?.display?.width === 1600 && st?.reason === null, JSON.stringify(st));

// 3. Display change.
rfb.resize(2000, 1000);
const resized = await a.note((n) => n.method === 'display_changed');
check('display_changed in native pixels', resized?.params.width === 2000 && resized?.params.height === 1000, JSON.stringify(resized?.params));

// 4. A second session shares the connection.
const b = session();
const second = await b.open('good');
check('second session gets the live state at once', second?.state === 'connected' && second?.sessions === 2 && second?.display?.width === 2000);
check('one VNC connection for two sessions', rfb.connections === 1, `connections=${rfb.connections}`);

// 5. Connection lost and regained. Earlier notes are dropped so the loss is the next one seen.
a.notes.length = 0; b.notes.length = 0;
await rfb.stopServer();
const lostA = await a.note(state('reconnecting'));
const lostB = await b.note(state('reconnecting'));
check('loss announced to every session', lostA?.params.reason === 'not_connected' && !!lostB, JSON.stringify(lostA?.params));
await rfb.startServer();
check('reconnects after the loss', !!(await a.note(state('connected'), 15000)) && !!(await b.note(state('connected'), 2000)));

// 5a. A still screen on a server that keeps one request and lets the newest take its place, as a busy or
// distant server does. The question that asks whether the target is alive must not be displaced by the
// requests for changes that follow it.
a.notes.length = 0;
rfb.answerLateBy(80);
await sleep(16000);
rfb.answerLateBy(0);
check('a still screen on a slow server is not taken for a lost target', !a.notes.some((n) => n.method === 'state_changed'), JSON.stringify(a.notes.filter((n) => n.method === 'state_changed').map((n) => n.params.state)));
check('and it still answers', (await a.call('screenshot', { max_dimension: 200 })).result?.width === 200);

// 5b. A target that stops answering without closing the connection (paused, asleep, cut off).
a.notes.length = 0; b.notes.length = 0;
rfb.freeze();
const frozenAt = Date.now();
await a.call('mouse_move', { x: 10, y: 10 });
const stale = await a.call('screenshot');
check('a look after input does not hand out the old screen', stale.error?.code === 'timeout', JSON.stringify(stale.error ?? 'got a picture'));
const silent = await a.note(state('reconnecting'), 20000);
check('a silent target is declared lost within seconds', !!silent && Date.now() - frozenAt < 17000, `${Date.now() - frozenAt} ms, reason=${silent?.params.reason}`);
check('and requests say so', (await a.call('screenshot')).error?.code === 'not_connected');
await rfb.stopServer(); rfb.unfreeze(); await rfb.startServer();
check('it reconnects when the target answers again', !!(await a.note(state('connected'), 20000)));

// 6. Reload inside the idle time keeps the connection; idle time closes it.
a.sock.destroy(); b.sock.destroy();
await sleep(700);
check('connection kept while idle time runs', rfb.connections === 1);
const c = session();
const reloaded = await c.open('good');
check('reload finds the connection warm', reloaded?.state === 'connected' && reloaded?.sessions === 1);
await sleep(2300);
check('idle timer was cancelled by the reload', rfb.connections === 1);
c.sock.destroy();
await sleep(3000);
check('connection closed after the idle time', rfb.connections === 0, `connections=${rfb.connections}`);

// 7. A refused password is not retried; reconnect tries again.
if (rfb.hasDES) {
  const d = session();
  await d.open('bad');
  const refused = await d.note(state('auth_failed'));
  check('refused password → auth_failed', refused?.params.reason === 'auth_failed', JSON.stringify(refused?.params));
  await sleep(2500);
  check('no retry after auth_failed', !d.notes.some(state('connecting')) && rfb.connections === 0);
  check('requests say auth_failed', (await d.call('screenshot')).error?.code === 'auth_failed');
  const again = (await d.call('reconnect')).result;
  check('reconnect tries again', again?.state === 'connecting' && !!(await d.note(state('auth_failed'))));
  d.sock.destroy();
}

check('log never holds a password', !stderr.includes(PASSWORD) && !stderr.includes('wrongpw1'));

proc.kill('SIGTERM');
const ex = await exited;
check('SIGTERM → clean exit', ex.code === 0, JSON.stringify(ex));
await rfb.stopServer();
fs.rmSync(dir, { recursive: true, force: true });
console.log(`\n${passed}/${passed + failed} passed`);
if (failed) console.log(stderr.split('\n').filter((l) => l.includes('[serve]')).slice(-25).join('\n'));
process.exit(failed ? 1 : 0);
