// `serve --idle-exit`: the service exits once no session and no target is left, and not before.
//   node idle-exit-check.mjs <path to claude-kvm-daemon>
import { spawn, spawnSync } from 'node:child_process';
import net from 'node:net';
import fs from 'node:fs';
import path from 'node:path';

const DAEMON = process.argv[2];
const dir = fs.mkdtempSync('/tmp/ckvm-idle-');
const socketPath = path.join(dir, 'daemon.sock');
const profilesPath = path.join(dir, 'profiles.json');
fs.writeFileSync(profilesPath, JSON.stringify({
  version: 1,
  // A local port nothing listens on; the target stays open 2 s after its last session.
  profiles: { held: { host: '127.0.0.1', port: 5994, idle_timeout: 2 } },
}));

let passed = 0, failed = 0;
const check = (name, ok, detail = '') => {
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name} ${detail}`);
  ok ? passed++ : failed++;
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function start(extra) {
  const proc = spawn(DAEMON, ['serve', '--socket', socketPath, '--profiles', profilesPath, '--log', ...extra]);
  const state = { proc, stderr: '', exit: null, started: Date.now() };
  proc.stderr.on('data', (d) => { state.stderr += d; });
  state.exited = new Promise((r) => proc.on('exit', (code, sig) => { state.exit = { code, sig, at: Date.now() }; r(); }));
  return state;
}
const send = (sock, msg) => sock.write(JSON.stringify(msg) + '\n');

// 1. Nobody ever connects: exit after the wait.
let s = start(['--idle-exit', '1']);
await Promise.race([s.exited, sleep(4000)]);
check('an unused service exits', s.exit?.code === 0, JSON.stringify(s.exit));
check('after the wait, not at once', s.exit && s.exit.at - s.started >= 900, `${s.exit?.at - s.started} ms`);
check('it says why', s.stderr.includes('stopped: nothing has needed the service'));
check('its socket is gone', !fs.existsSync(socketPath));

// 2. A session keeps it alive; so does the target it leaves behind, for the profile's idle time.
s = start(['--idle-exit', '1']);
await sleep(300);
const sock = net.connect(socketPath);
await new Promise((r) => sock.on('connect', r));
send(sock, { id: 1, method: 'hello', params: { protocol: 2 } });
send(sock, { id: 2, method: 'attach', params: { profile: 'held' } });
await sleep(2500);
check('an attached session keeps it running', s.exit === null);
sock.destroy();
const left = Date.now();
await sleep(1500);
check('the open target keeps it running', s.exit === null, s.stderr.includes('scheduleIdleClose') ? '' : 'no idle close scheduled');
await Promise.race([s.exited, sleep(5000)]);
const took = s.exit ? s.exit.at - left : -1;
check('it exits once the target is closed and the wait is over', s.exit?.code === 0 && took >= 2900 && took < 4500, `${took} ms after the session left`);

// 3. Without --idle-exit it stays.
s = start([]);
await sleep(2500);
check('without --idle-exit it stays', s.exit === null);
s.proc.kill('SIGINT');
await s.exited;

// 4. Options that do not go together.
const bad = spawnSync(DAEMON, ['serve', '--launchd', '--socket', socketPath]);
check('--launchd refuses --socket', bad.status !== 0 && String(bad.stderr).includes('--launchd takes its socket from launchd'));
const alone = spawnSync(DAEMON, ['serve', '--launchd'], { timeout: 5000 });
check('--launchd outside launchd fails', alone.status !== 0, String(alone.stderr).trim().split('\n')[0]);
const printed = spawnSync(DAEMON, ['service', 'print']);
const plist = String(printed.stdout);
check('service print shows the plist', printed.status === 0 && plist.includes('com.claude-kvm.daemon') && plist.includes('--launchd'));
check('the plist holds no password', !/password/i.test(plist));

fs.rmSync(dir, { recursive: true, force: true });
console.log(`\n${passed}/${passed + failed} passed`);
process.exit(failed ? 1 : 0);
