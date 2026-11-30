// `claude-kvm-daemon serve` against targets that fail in the ways a healthy server never does:
// silent after accepting, gone before the first frame, stopped in the middle of a message.
//   node outage-check.mjs <path to claude-kvm-daemon>
import { spawn, spawnSync } from 'node:child_process';
import net from 'node:net';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRfb } from './fake-rfb.mjs';

const DAEMON = process.argv[2];
const PORT = 5986;
const rfb = createRfb(PORT, 'testpw12');
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ckvm-out-'));
const socketPath = `/tmp/ckvm-out-${process.pid}.sock`;
const profilesPath = path.join(dir, 'profiles.json');
fs.writeFileSync(path.join(dir, 'pw'), 'testpw12\n', { mode: 0o600 });
const base = { host: '127.0.0.1', port: PORT, connect_timeout: 2, password_file: path.join(dir, 'pw') };
fs.writeFileSync(profilesPath, JSON.stringify({
  version: 1,
  profiles: { held: { ...base, idle_timeout: 1 }, brief: { ...base, username: 'brief', idle_timeout: 0 } },
}));

let passed = 0, failed = 0;
const check = (name, ok, detail = '') => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${name} ${detail}`); ok ? passed++ : failed++; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
setTimeout(() => { console.log('TIMEOUT'); proc?.kill('SIGKILL'); process.exit(2); }, 110000).unref();

function session() {
  const sock = net.connect(socketPath);
  let buf = '', id = 0;
  const waiting = new Map(), notes = [];
  sock.on('error', () => {});
  sock.on('data', (d) => {
    buf += d; let i;
    while ((i = buf.indexOf('\n')) >= 0) {
      const msg = JSON.parse(buf.slice(0, i)); buf = buf.slice(i + 1);
      if (msg.id !== undefined && waiting.has(msg.id)) { waiting.get(msg.id)(msg); waiting.delete(msg.id); } else notes.push(msg);
    }
  });
  const call = (method, params = {}, timeout = 15000) => new Promise((res) => {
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
  return { sock, notes, call, note, ready: new Promise((r) => sock.on('connect', r)) };
}
const state = (name) => (m) => m.method === 'state_changed' && m.params.state === name;
async function attached(profile) {
  const s = session(); await s.ready;
  await s.call('hello', { protocol: 2 });
  const answer = await s.call('attach', { profile });
  return { ...s, first: answer.result };
}

await rfb.startServer();
const proc = spawn(DAEMON, ['serve', '--socket', socketPath, '--profiles', profilesPath, '--trace']);
let stderr = '';
proc.stderr.on('data', (d) => { stderr += d; });
for (let i = 0; i < 50 && !fs.existsSync(socketPath); i++) await sleep(50);

// 1. A target that accepts the connection and never speaks.
rfb.misbehave('mute');
let t0 = Date.now();
let a = await attached('held');
let down = await a.note(state('reconnecting'), 8000);
check('a silent handshake fails instead of hanging', !!down, `${Date.now() - t0} ms, reason ${down?.params.reason}`);
check('and is tried again', down?.params.retry_in_ms > 0, JSON.stringify(down?.params));
t0 = Date.now();
const tested = spawnSync(DAEMON, ['profile', 'test', 'held', '--profiles', profilesPath], { timeout: 12000, encoding: 'utf8' });
check('profile test gives up on a silent target', tested.status === 1 && Date.now() - t0 < 8000, `status ${tested.status} after ${Date.now() - t0} ms`);
rfb.misbehave(null);
check('it connects once the target speaks', !!(await a.note(state('connected'), 15000)));

// What is copied on the target may be a password; with --trace its arrival is logged, its text is not.
rfb.sendClipboard('copied-Secret-9471');
for (let i = 0; i < 30 && !stderr.includes('Clipboard:'); i++) await sleep(100);
check('the trace notes that the target copied something', stderr.includes('Clipboard: 18 byte(s)'), stderr.split('\n').find((l) => l.includes('Clipboard')) ?? 'no line');
check('and never what it was', !stderr.includes('copied-Secret-9471'));

// 2. A target that closes before it has sent a frame.
a.sock.destroy(); await sleep(1600);
check('the connection closed with its last session', rfb.connections === 0, `connections=${rfb.connections}`);
rfb.misbehave('drop');
a = await attached('held');
const wrong = await a.note(state('connected'), 3500);
down = await a.note(state('reconnecting'), 6000);
check('a target that leaves before the first frame is not called connected', !wrong, JSON.stringify(wrong?.params ?? null));
check('it is a failed attempt, and retried', !!down || a.first?.state === 'reconnecting', JSON.stringify(down?.params ?? a.first));
const st = (await a.call('status')).result;
check('status shows no display of nothing', st?.state !== 'connected' && st?.display == null, JSON.stringify(st));
rfb.misbehave(null);
check('it connects when the target stays', !!(await a.note(state('connected'), 15000)));

// 3. A target that stops in the middle of a message.
rfb.misbehave('stall');
t0 = Date.now();
await a.call('mouse_click', { x: 10, y: 10 }, 20000);
const lost = await a.note(state('reconnecting'), 12000);
check('a read that stalls mid-message ends the connection', !!lost, `${Date.now() - t0} ms, reason ${lost?.params.reason}`);
const quick = Date.now();
const answered = await a.call('status', {}, 3000);
check('the service still answers while the target stalls', !answered.timedOut && Date.now() - quick < 1000, `${Date.now() - quick} ms`);
a.sock.destroy(); await sleep(2500);
const b = session(); await b.ready;
const hello = await b.call('hello', { protocol: 2 }, 3000);
check('closing the stalled connection does not lock the service', hello.result?.protocol === 2, JSON.stringify(hello));
b.sock.destroy();
rfb.misbehave(null);
for (let i = 0; i < 40 && rfb.connections > 0; i++) await sleep(100);

// 4. An attempt of a target's earlier life finishing after the target was opened again.
// For 400 ms every connection is greeted 1500 ms late: the first attempt is still shaking hands when its session
// leaves and the target closes. The second attempt, made after that window, connects at once; the first then
// completes its handshake, and must be thrown away, not kept beside or instead of the live connection.
rfb.greetLateFor(400, 1500);
let c = await attached('brief');
await sleep(150);
c.sock.destroy(); await sleep(350);
c = await attached('brief');
const up = c.first?.state === 'connected' ? true : !!(await c.note(state('connected'), 1200));
check('the second attempt connects while the first is still on its way', up);
const before = (await c.call('status')).result?.state;
await sleep(3000);
check('the overtaken attempt leaves no connection behind', rfb.connections === 1, `connections=${rfb.connections}`);
const after = (await c.call('status')).result;
check('and the live connection is still the target\'s', before === 'connected' && after?.state === 'connected', JSON.stringify(after));
check('which still answers', (await c.call('screenshot', {}, 8000)).result?.width === 1600);
c.sock.destroy();

proc.kill('SIGTERM');
const ended = await Promise.race([new Promise((r) => proc.on('exit', (code) => r(code))), sleep(5000).then(() => 'still running')]);
check('SIGTERM ends the service', ended === 0, String(ended));
check('the log never holds the password', !stderr.includes('testpw12'));
await rfb.stopServer();
fs.rmSync(dir, { recursive: true, force: true });
console.log(`\n${passed}/${passed + failed} passed`);
process.exit(failed ? 1 : 0);
