// `claude-kvm-daemon profile …` end to end, in the test mode, against a fake VNC server.
//   node profile-check.mjs <path to claude-kvm-daemon>
import { spawn } from 'node:child_process';
import net from 'node:net';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRfb } from './fake-rfb.mjs';

const DAEMON = process.argv[2];
const PORT = 5994, PASSWORD = 'testpw12';
const rfb = createRfb(PORT, PASSWORD);
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ckvm-prof-'));
const profiles = path.join(dir, 'profiles.json');
const passwordFile = (name) => path.join(dir, 'passwords', name);
// Asynchronous on purpose: the fake VNC server lives in this process and must keep answering.
const run = (args, input) => new Promise((resolve) => {
  const p = spawn(DAEMON, ['profile', ...args, '--profiles', profiles]);
  let out = '', err = '';
  p.stdout.on('data', (d) => { out += d; }); p.stderr.on('data', (d) => { err += d; });
  const timer = setTimeout(() => p.kill('SIGKILL'), 20000);
  p.on('exit', (code) => { clearTimeout(timer); resolve({ code, out, err, all: out + err }); });
  p.stdin.end(input ?? '');
});
let passed = 0, failed = 0;
const check = (name, ok, detail = '') => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${name} ${detail}`); ok ? passed++ : failed++; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
setTimeout(() => { console.log('TIMEOUT'); process.exit(2); }, 60000).unref();

let r = (await run(['list']));
check('list with no profiles says how to create one', r.code === 0 && r.out.includes('profile add'));

r = (await run(['add', 'vm', '--host', '127.0.0.1', '--port', String(PORT), '--password-stdin'], PASSWORD + '\n'));
check('add with --password-stdin', r.code === 0 && r.out.includes("Profile 'vm' created: 127.0.0.1:" + PORT), r.all.trim());
check('password is in its own file, mode 0600', fs.existsSync(passwordFile('vm')) && (fs.statSync(passwordFile('vm')).mode & 0o777) === 0o600 && (fs.statSync(path.join(dir, 'passwords')).mode & 0o777) === 0o700);
check('profiles file holds no password, mode 0600', !fs.readFileSync(profiles, 'utf8').includes(PASSWORD) && (fs.statSync(profiles).mode & 0o777) === 0o600);
check('add never prints the password', !r.all.includes(PASSWORD));

r = (await run(['add', 'vm', '--host', 'h', '--password-stdin'], 'x\n'));
check('add refuses a name that exists', r.code !== 0 && r.err.includes('already exists'));
r = (await run(['add', 'bad name', '--host', 'h', '--password-stdin'], 'x\n'));
check('add refuses an invalid name', r.code !== 0 && r.err.includes('not a profile name'));
r = (await run(['add', 'p2', '--host', 'h', '--port', '99999', '--password-stdin'], 'x\n'));
check('add refuses an invalid field and stores nothing', r.code !== 0 && r.err.includes('port') && !fs.existsSync(passwordFile('p2')) && !(await run(['list'])).out.includes('p2'));
r = (await run(['add', 'p3', '--password-stdin'], 'x\n'));
check('add needs --host', r.code !== 0 && r.err.includes('--host'));
check('a failure is reported without the usage of the whole program', !r.err.includes('Usage:'), r.err.trim());
r = (await run(['add', 'p4', '--host', 'h'], ''));
check('without a terminal the password must come from stdin', r.code !== 0 && r.err.includes('--password-stdin') && !(await run(['list'])).out.includes('p4'), r.err.trim().split('\n')[0]);
r = (await run(['add', 'open', '--host', '127.0.0.1', '--port', '5993', '--no-password', '--idle-timeout', '0']));
check('add --no-password stores none', r.code === 0 && !fs.existsSync(passwordFile('open')));

r = (await run(['list']));
check('list shows names and targets', r.out.includes('vm') && r.out.includes(`127.0.0.1:${PORT}`) && r.out.includes('open'), JSON.stringify(r.out));
r = (await run(['show', 'vm']));
check('show says the password is stored and does not show it', /password\s+stored/.test(r.out) && !r.out.includes(PASSWORD) && /max_dimension\s+1280/.test(r.out));
check('show says when there is none', /password\s+none/.test((await run(['show', 'open'])).out));
check('show of a missing profile fails', (await run(['show', 'nope'])).code !== 0);

await rfb.startServer();
r = (await run(['test', 'vm']));
check('test connects with the stored password', r.code === 0 && r.out.includes('1600×1000') && (!rfb.hasDES || rfb.authOK === 1), r.all.trim());

r = (await run(['set', 'vm', '--password-stdin'], 'wrongpw1\n'));
check('set changes the password', r.code === 0 && fs.readFileSync(passwordFile('vm'), 'utf8') === 'wrongpw1\n');
if (rfb.hasDES) {
  r = (await run(['test', 'vm']));
  check('test explains a refused password and exits 1', r.code === 1 && r.err.includes('refused the password') && r.err.includes('profile set vm --password'), r.err.trim());
}
r = (await run(['set', 'vm', '--password-stdin', '--username', 'emre', '--max-dimension', '800'], PASSWORD + '\n'));
check('set changes fields and password together', r.code === 0 && r.out.includes(`emre@127.0.0.1:${PORT}`) && /max_dimension\s+800/.test((await run(['show', 'vm'])).out));
check('set with nothing to change says so', (await run(['set', 'vm'])).code !== 0);
r = (await run(['set', 'vm', '--control-idle', '120']));
check('control_idle is a profile setting', r.code === 0 && /control_idle\s+120 s/.test((await run(['show', 'vm'])).out));
check('and has its limits', (await run(['set', 'vm', '--control-idle', '2'])).code !== 0);
check('set refuses an invalid value and keeps the profile', (await run(['set', 'vm', '--port', '0'])).code !== 0 && (await run(['show', 'vm'])).out.includes(String(PORT)));

r = (await run(['test', 'open']));
check('test explains an unreachable target', r.code === 1 && r.err.includes('could not be reached'), r.err.trim());

// The service finds the stored password without any password_file.
const sockPath = `/tmp/ckvm-prof-${process.pid}.sock`;
const serve = spawn(DAEMON, ['serve', '--socket', sockPath, '--profiles', profiles]);
for (let i = 0; i < 50 && !fs.existsSync(sockPath); i++) await sleep(50);
const before = rfb.authOK;
const state = await new Promise((resolve) => {
  const sock = net.connect(sockPath); let buf = '';
  sock.on('data', (d) => { buf += d; let i; while ((i = buf.indexOf('\n')) >= 0) { const m = JSON.parse(buf.slice(0, i)); buf = buf.slice(i + 1); if (m.method === 'state_changed' && m.params.state !== 'connecting') { sock.destroy(); resolve(m.params.state); } } });
  sock.write('{"id":1,"method":"hello","params":{"protocol":2}}\n{"id":2,"method":"attach","params":{"profile":"vm"}}\n');
});
check('serve connects with the password profile add stored', state === 'connected' && (!rfb.hasDES || rfb.authOK === before + 1), state);
serve.kill('SIGTERM'); await sleep(300);

r = (await run(['remove', 'vm']));
check('remove deletes the profile and its password', r.code === 0 && !fs.existsSync(passwordFile('vm')) && !(await run(['list'])).out.includes('vm '));
check('remove of a missing profile fails', (await run(['remove', 'vm'])).code !== 0);

await rfb.stopServer();
fs.rmSync(dir, { recursive: true, force: true });
console.log(`\n${passed}/${passed + failed} passed`);
process.exit(failed ? 1 : 0);
