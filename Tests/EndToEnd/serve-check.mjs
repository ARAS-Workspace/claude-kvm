// `claude-kvm-daemon serve` in its foreground test mode, driven over its Unix socket.
//   node serve-check.mjs <path to claude-kvm-daemon>
import { spawn } from 'node:child_process';
import net from 'node:net';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const DAEMON = process.argv[2];
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ckvm-serve-'));
const socketPath = path.join(dir, 'daemon.sock');
const profilesPath = path.join(dir, 'profiles.json');
const passwordPath = path.join(dir, 'password');
fs.writeFileSync(passwordPath, 'secret\n', { mode: 0o600 });
fs.writeFileSync(profilesPath, JSON.stringify({
  version: 1,
  profiles: {
    // A local port nothing listens on: this test is about sessions, and must never reach a real machine.
    'dev-vm': { host: '127.0.0.1', port: 5996, username: 'emre', password_file: passwordPath },
    'ci-mac': { host: '127.0.0.1', port: 5995, idle_timeout: 0 },
  },
}));

let passed = 0, failed = 0;
const check = (name, ok, detail = '') => {
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name} ${detail}`);
  ok ? passed++ : failed++;
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function session() {
  const sock = net.connect(socketPath);
  let buf = '', id = 0;
  const waiting = new Map(), notes = [];
  let closed = false;
  sock.on('data', (d) => {
    buf += d;
    let i;
    while ((i = buf.indexOf('\n')) >= 0) {
      const msg = JSON.parse(buf.slice(0, i)); buf = buf.slice(i + 1);
      if (msg.id !== undefined && waiting.has(msg.id)) { waiting.get(msg.id)(msg); waiting.delete(msg.id); }
      else notes.push(msg);
    }
  });
  sock.on('close', () => { closed = true; for (const r of waiting.values()) r(null); });
  return {
    notes, sock,
    get closed() { return closed; },
    ready: new Promise((res, rej) => { sock.on('connect', res); sock.on('error', rej); }),
    call(method, params = {}) {
      const myId = ++id;
      return new Promise((res) => { waiting.set(myId, res); sock.write(JSON.stringify({ id: myId, method, params }) + '\n'); });
    },
  };
}

const proc = spawn(DAEMON, ['serve', '--socket', socketPath, '--profiles', profilesPath, '--log']);
let stderr = '';
proc.stderr.on('data', (d) => { stderr += d; });
const exited = new Promise((r) => proc.on('exit', (code, sig) => r({ code, sig })));
for (let i = 0; i < 50 && !fs.existsSync(socketPath); i++) await sleep(50);

check('socket appears, mode 0600', fs.existsSync(socketPath) && (fs.statSync(socketPath).mode & 0o777) === 0o600);

const a = session(); await a.ready;
const hello = await a.call('hello', { protocol: 2 });
check('hello → protocol 2', hello.result?.protocol === 2, JSON.stringify(hello.result));
const st = (await a.call('attach', { profile: 'dev-vm' })).result;
check('attach → status at once', st?.target === 'emre@127.0.0.1:5996' && st?.state === 'connecting' && st?.sessions === 1, JSON.stringify(st));
check('profile with password_file accepted in test mode', st?.profile === 'dev-vm');
check('no password in any reply', !JSON.stringify(st).includes('secret'));
check('screenshot → not_connected', (await a.call('screenshot')).error?.code === 'not_connected');
check('click on a target that is down is not_connected', (await a.call('mouse_click')).error?.code === 'not_connected');
check('unknown method named', (await a.call('shutdown')).error?.code === 'unknown_method');

const b = session(); await b.ready;
await b.call('hello', { protocol: 2 });
check('input to a target that is down is not_connected', (await a.call('key_tap', { key: 'a' })).error?.code === 'not_connected');
check('and does not take control', (await a.call('status')).result?.controller === 'none');
const bStatus = (await b.call('attach', { profile: 'dev-vm' })).result;
check('second session shares the target', bStatus?.sessions === 2);
check('take_control', (await b.call('take_control')).result?.controller === 'self');
await sleep(50);
check('other session told of the change', a.notes.some((n) => n.method === 'control_changed' && n.params.controller === 'other'));

a.sock.destroy(); await sleep(100);
check('reload: old session gone, target kept', (await b.call('status')).result?.sessions === 1);

const c = session(); await c.ready;
check('unknown profile', (await (async () => { await c.call('hello', { protocol: 2 }); return c.call('attach', { profile: 'nope' }); })()).error?.code === 'unknown_profile');
const d = session(); await d.ready;
const mismatch = await d.call('hello', { protocol: 1 });
await sleep(100);
check('protocol mismatch answered then closed', mismatch.error?.code === 'protocol_mismatch' && d.closed);

check('log names the connection actions', /emre@127\.0\.0\.1:5996: connect/.test(stderr), JSON.stringify(stderr.slice(0, 300)));
check('log never holds the password', !stderr.includes('secret'));

proc.kill('SIGTERM');
const ex = await exited;
check('SIGTERM → clean exit', ex.code === 0, JSON.stringify(ex));
check('socket removed on exit', !fs.existsSync(socketPath));
check('clients closed on exit', b.closed);

fs.rmSync(dir, { recursive: true, force: true });
console.log(`\n${passed}/${passed + failed} passed`);
process.exit(failed ? 1 : 0);
