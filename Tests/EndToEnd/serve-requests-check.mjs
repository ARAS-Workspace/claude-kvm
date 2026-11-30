// The requests of protocol v2 against a fake VNC server: screen, mouse, keyboard, batch, control.
//   node serve-requests-check.mjs <path to claude-kvm-daemon>
import { spawn } from 'node:child_process';
import net from 'node:net';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRfb } from './fake-rfb.mjs';

const DAEMON = process.argv[2];
const PORT = 5997, PASSWORD = 'testpw12';
const rfb = createRfb(PORT, PASSWORD);
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ckvm-req-'));
const socketPath = path.join(dir, 'daemon.sock');
const profilesPath = path.join(dir, 'profiles.json');
fs.writeFileSync(path.join(dir, 'pw'), PASSWORD + '\n', { mode: 0o600 });
fs.writeFileSync(profilesPath, JSON.stringify({ version: 1, profiles: { t: { host: '127.0.0.1', port: PORT, idle_timeout: 0, password_file: path.join(dir, 'pw') } } }));

let passed = 0, failed = 0;
const check = (name, ok, detail = '') => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${name} ${detail}`); ok ? passed++ : failed++; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
setTimeout(() => { console.log('TIMEOUT'); proc?.kill('SIGKILL'); process.exit(2); }, 150000).unref();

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
    async open() { await s.ready; await s.call('hello', { protocol: 2 }); const st = (await s.call('attach', { profile: 't' })).result; if (st.state !== 'connected') await s.note((n) => n.method === 'state_changed' && n.params.state === 'connected'); },
  };
  return s;
}
const pngSize = (b64) => { const b = Buffer.from(b64, 'base64'); return { ok: b.subarray(1, 4).toString() === 'PNG', w: b.readUInt32BE(16), h: b.readUInt32BE(20) }; };

await rfb.startServer();
const proc = spawn(DAEMON, ['serve', '--socket', socketPath, '--profiles', profilesPath, '--log']);
let stderr = '';
proc.stderr.on('data', (d) => { stderr += d; });
const exited = new Promise((r) => proc.on('exit', (code, sig) => r({ code, sig })));
for (let i = 0; i < 50 && !fs.existsSync(socketPath); i++) await sleep(50);

const a = session(); await a.open();

// Screen
let r = (await a.call('screenshot')).result;
let png = pngSize(r.image);
check('screenshot at native size', png.ok && png.w === 1600 && png.h === 1000 && r.width === 1600 && r.native_width === 1600, `${png.w}x${png.h}`);
r = (await a.call('screenshot', { max_dimension: 1280 })).result;
png = pngSize(r.image);
check('screenshot scaled for this request only', png.w === 1280 && png.h === 800 && r.width === 1280 && r.height === 800 && r.native_width === 1600 && r.native_height === 1000, `${png.w}x${png.h}`);
r = (await a.call('screenshot', { max_dimension: 4000 })).result;
check('screenshot is never scaled up', r.width === 1600);
check('reading did not take control', (await a.call('status')).result.controller === 'none');
check('bad max_dimension is invalid_params', (await a.call('screenshot', { max_dimension: 2 })).error?.code === 'invalid_params');

// Mouse, in native pixels
rfb.pointerEvents.length = 0;
check('click answers', (await a.call('mouse_click', { x: 1500, y: 900 })).result !== undefined);
await sleep(100);
check('click reaches the target at the same native point', rfb.pointerEvents.some((e) => e.x === 1500 && e.y === 900 && e.mask === 1) && rfb.pointerEvents.at(-1)?.mask === 0, JSON.stringify(rfb.pointerEvents.slice(-2)));
check('input took control', (await a.call('status')).result.controller === 'self');
rfb.pointerEvents.length = 0;
const oob = await a.call('mouse_click', { x: 1600, y: 10 });
check('point outside the display is out_of_bounds', oob.error?.code === 'out_of_bounds' && oob.error.data.width === 1600 && rfb.pointerEvents.length === 0);
check('click without coordinates is invalid_params, nothing sent', (await a.call('mouse_click')).error?.code === 'invalid_params' && rfb.pointerEvents.length === 0);
await a.call('mouse_click', { x: 10, y: 10, button: 'right' });
await sleep(100);
check('right button', rfb.pointerEvents.some((e) => e.mask === 4));
rfb.pointerEvents.length = 0;
await a.call('mouse_drag', { x: 100, y: 100, toX: 400, toY: 300 });
await sleep(100);
check('drag ends at its target with the button released', rfb.pointerEvents.some((e) => e.mask === 1) && rfb.pointerEvents.at(-1)?.x === 400 && rfb.pointerEvents.at(-1)?.y === 300 && rfb.pointerEvents.at(-1)?.mask === 0, `${rfb.pointerEvents.length} events`);
await a.call('mouse_move', { x: 800, y: 500 });
r = (await a.call('nudge', { dx: -5, dy: 3 })).result;
check('nudge reports the native cursor', r?.x === 795 && r?.y === 503, JSON.stringify(r));
r = (await a.call('cursor_crop', { radius: 100 })).result;
png = pngSize(r.image);
check('cursor_crop around the cursor', png.w === 200 && png.h === 200 && r.x === 795 && r.left === 695 && r.top === 403, JSON.stringify({ ...r, image: undefined }));
await a.call('scroll', { x: 800, y: 500, direction: 'down', amount: 2 });
await sleep(100);
check('scroll', rfb.pointerEvents.filter((e) => e.mask === 16).length === 2);

// Keyboard
rfb.keyEvents.length = 0;
await a.call('key_type', { text: 'aB\nc' });
await sleep(100);
const downs = rfb.keyEvents.filter((e) => e.down).map((e) => e.key);
check('key_type keeps the line break', JSON.stringify(downs) === JSON.stringify([0x61, 0xffe1, 0x42, 0xff0d, 0x63]), JSON.stringify(downs.map((k) => k.toString(16))));
check('every key was released', rfb.keyEvents.filter((e) => e.down).length === rfb.keyEvents.filter((e) => !e.down).length);
rfb.keyEvents.length = 0;
await a.call('key_combo', { key: 'ctrl+shift+a' });
await sleep(100);
check('key_combo presses in order and releases in reverse', JSON.stringify(rfb.keyEvents.map((e) => `${e.down ? '+' : '-'}${e.key.toString(16)}`)) === JSON.stringify(['+ffe3', '+ffe1', '+61', '-61', '-ffe1', '-ffe3']), JSON.stringify(rfb.keyEvents));
check('unknown key is invalid_params', (await a.call('key_tap', { key: 'hyper' })).error?.code === 'invalid_params');
check('key_type without text is invalid_params', (await a.call('key_type')).error?.code === 'invalid_params');

// Diff
await a.call('set_baseline');
check('diff_check sees no change', (await a.call('diff_check')).result?.changed === false);

// A picture taken right after input shows what the input did
rfb.repaintAfterClick(100);
await a.call('set_baseline');
await a.call('mouse_click', { x: 20, y: 20 });
let t0 = Date.now();
r = (await a.call('diff_check')).result;
check('a look right after a click waits for the screen to change', r?.changed === true && Date.now() - t0 < 1500, `${Date.now() - t0} ms`);
rfb.repaintAfterClick('silent');
await a.call('mouse_click', { x: 20, y: 20 });
r = (await a.call('diff_check')).result;
check('and sees a change the target never announced', r?.changed === true);
rfb.repaintAfterClick(null);
await sleep(1700);
t0 = Date.now();
r = (await a.call('diff_check')).result;
check('a look long after input does not wait', r?.changed === false && Date.now() - t0 < 150, `${Date.now() - t0} ms`);

// Batch
rfb.pointerEvents.length = 0;
r = (await a.call('batch', { steps: [
  { method: 'mouse_click', params: { x: 50, y: 60 } },
  { method: 'wait', params: { ms: 50 } },
  { method: 'screenshot', params: { max_dimension: 400 } },
] })).result;
check('batch runs its steps in order', r?.completed === 3 && r.steps.length === 3 && r.steps[2].result.width === 400 && rfb.pointerEvents.some((e) => e.x === 50 && e.y === 60));
const badBatch = await a.call('batch', { steps: [{ method: 'mouse_click', params: { x: 50, y: 60 } }, { method: 'mouse_click', params: { x: 9999, y: 1 } }] });
check('a batch with a bad step is refused whole', badBatch.error?.code === 'out_of_bounds' && badBatch.error.data.step === 1);

// Timing
r = (await a.call('configure', { click_hold_ms: 200 })).result;
check('configure', r?.changed?.[0] === 'click_hold_ms' && r.timing.click_hold_ms === 200);
let t = Date.now();
await a.call('mouse_click', { x: 5, y: 5 });
check('the new timing is used', Date.now() - t >= 190, `${Date.now() - t} ms`);
await a.call('configure', { reset: true });

// Control between two sessions, with real gestures
const b = session(); await b.open();
check('second session reads freely', (await b.call('screenshot', { max_dimension: 200 })).result?.width === 200);
check('second session cannot send input', (await b.call('key_tap', { key: 'a' })).error?.code === 'not_controller');
const long = a.call('batch', { steps: [{ method: 'key_tap', params: { key: 'a' } }, { method: 'wait', params: { ms: 1200 } }, { method: 'key_tap', params: { key: 'b' } }] });
await sleep(200);
t = Date.now();
const take = await b.call('take_control');
const waited = Date.now() - t;
check('take_control waits for the gesture to end', take.result?.controller === 'self' && waited > 700, `${waited} ms`);
check('the gesture finished whole', (await long).result?.completed === 3);
check('old controller was told', !!(await a.note((n) => n.method === 'control_changed' && n.params.controller === 'other')));
check('old controller is now denied', (await a.call('key_tap', { key: 'a' })).error?.code === 'not_controller');

// take_control does not wait for ever: after ten seconds the gesture is cut at a step.
// b controls. It starts a batch that would run for 40 s; a asks for control during it.
const hog = b.call('batch', { steps: [{ method: 'key_tap', params: { key: 'a' } }, { method: 'wait', params: { ms: 40000 } }, { method: 'key_tap', params: { key: 'b' } }] });
await sleep(300);
const busy = await a.call('key_tap', { key: 'a' });
check('a denial during a gesture says a gesture is running', busy.error?.code === 'not_controller' && busy.error.data.busy === true);
rfb.keyEvents.length = 0;
t = Date.now();
const forced = await a.call('take_control');
const forcedAfter = Date.now() - t;
check('take_control is granted after ten seconds', forced.result?.controller === 'self' && forcedAfter > 9000 && forcedAfter < 12000, `${forcedAfter} ms`);
const cut = await hog;
check('the gesture was cut at a step and told why', cut.result?.completed === 1 && cut.result.steps.at(-1)?.error?.data?.interrupted === true && Date.now() - t < 13000, JSON.stringify(cut.result?.steps?.at(-1)));
check('its remaining input never reached the target', !rfb.keyEvents.some((e) => e.key === 0x62));
check('the new controller can act at once', (await a.call('key_tap', { key: 'c' })).result !== undefined);
check('the old controller was told', !!(await b.note((n) => n.method === 'control_changed' && n.params.controller === 'other')));
await a.call('release_control');
check('status knows nobody controls', (await b.call('status')).result?.controller === 'none');
await b.call('take_control');

// Loss in the middle of a request
const pending = b.call('batch', { steps: [{ method: 'wait', params: { ms: 600 } }, { method: 'mouse_click', params: { x: 5, y: 5 } }] });
await sleep(150);
await rfb.stopServer();
r = await pending;
check('a request cut by a lost connection says so', r.result?.steps?.at(-1)?.error?.code === 'not_connected' || r.error?.code === 'not_connected', JSON.stringify(r).slice(0, 160));

check('log never holds the password', !stderr.includes(PASSWORD));
proc.kill('SIGTERM');
const ex = await exited;
check('SIGTERM → clean exit', ex.code === 0, JSON.stringify(ex));
fs.rmSync(dir, { recursive: true, force: true });
console.log(`\n${passed}/${passed + failed} passed`);
process.exit(failed ? 1 : 0);
