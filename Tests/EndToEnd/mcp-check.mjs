// `claude-kvm-daemon mcp` driven over its standard streams, through the service, against a fake VNC server.
//   node mcp-check.mjs <path to claude-kvm-daemon>
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRfb } from './fake-rfb.mjs';
import { connect } from './mcp-client.mjs';

const DAEMON = process.argv[2];
const PORT = 5992, PASSWORD = 'testpw12';
const rfb = createRfb(PORT, PASSWORD);
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ckvm-mcp-'));
const socketPath = `/tmp/ckvm-mcp-${process.pid}.sock`;
const profilesPath = path.join(dir, 'profiles.json');
fs.writeFileSync(path.join(dir, 'pw'), PASSWORD + '\n', { mode: 0o600 });
fs.writeFileSync(profilesPath, JSON.stringify({ version: 1, profiles: { t: { host: '127.0.0.1', port: PORT, idle_timeout: 0, max_dimension: 1280, password_file: path.join(dir, 'pw') } } }));

let passed = 0, failed = 0;
const check = (name, ok, detail = '') => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${name} ${detail}`); ok ? passed++ : failed++; };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
setTimeout(() => { console.log('TIMEOUT'); serve?.kill('SIGKILL'); process.exit(2); }, 90000).unref();
const pngSize = (b64) => { const b = Buffer.from(b64, 'base64'); return { w: b.readUInt32BE(16), h: b.readUInt32BE(20) }; };
const text = (r) => r.content.filter((c) => c.type === 'text').map((c) => c.text).join('\n');

async function mcp(env = { CLAUDE_KVM_PROFILE: 't' }) {
  const client = await connect({ command: DAEMON, args: ['mcp', '--socket', socketPath], env: { PATH: process.env.PATH, ...env } });
  return { client, state: client.state, call: (name, args = {}) => client.callTool({ name, arguments: args }) };
}

// Before the service runs
let a = await mcp();
check('initialize without the service', a.client.getServerVersion()?.name === 'claude-kvm');
const told = a.client.getInstructions() ?? '';
check('the server says how its tools go together', told.includes('take_control only when the user') && told.includes('do not call reconnect in a loop') && told.length < 2500, `${told.length} characters`);
let tools = (await a.client.listTools()).tools;
check('six tools, none of the test-harness ones', tools.map((t) => t.name).join() === 'vnc_command,action_queue,status,reconnect,take_control,configure');
let r = await a.call('status');
check('service not running is explained', r.isError === true && text(r).includes('claude-kvm-daemon serve'), text(r).split('\n')[0]);

await rfb.startServer();
let serve = spawn(DAEMON, ['serve', '--socket', socketPath, '--profiles', profilesPath]);
for (let i = 0; i < 50 && !fs.existsSync(socketPath); i++) await sleep(50);

r = await a.call('status');
check('the next call finds the service', !r.isError && text(r).includes('profile: t'), text(r).replace(/\n/g, ' | '));
for (let i = 0; i < 40 && !text(r).includes('state: connected'); i++) { await sleep(100); r = await a.call('status'); }
check('status shows the scaled and native display', text(r).includes('display: 1280×800 (native 1600×1000)'), text(r).replace(/\n/g, ' | '));
check('client was told the tool list changed', a.state.listChanged >= 1);
tools = (await a.client.listTools()).tools;
check('vnc_command now names the display', tools[0].description.includes('Display: 1280×800px.'));

// Screenshot and coordinates
r = await a.call('vnc_command', { action: 'screenshot' });
const shot = r.content.find((c) => c.type === 'image');
check('screenshot is an image at the session size', shot?.mimeType === 'image/png' && pngSize(shot.data).w === 1280 && pngSize(shot.data).h === 800 && text(r) === 'display: 1280×800');
rfb.pointerEvents.length = 0;
r = await a.call('vnc_command', { action: 'mouse_click', x: 640, y: 400 });
await sleep(100);
check('a click in the view lands on the matching native pixel', text(r) === 'OK' && rfb.pointerEvents.some((e) => e.x === 800 && e.y === 500 && e.mask === 1), JSON.stringify(rfb.pointerEvents.slice(0, 2)));
r = await a.call('vnc_command', { action: 'mouse_click', x: 1280, y: 5 });
check('a point outside the view is refused here', r.isError === true && text(r).includes('outside the 1280×800 display'));
r = await a.call('vnc_command', { action: 'nudge', dx: 8, dy: -4 });
check('nudge answers with the cursor in the view', text(r) === 'OK\ncursor: (648, 396)', JSON.stringify(text(r)));
r = await a.call('vnc_command', { action: 'cursor_crop' });
check('cursor_crop', r.content[0].type === 'image' && text(r) === 'cursor: (648, 396)');
rfb.keyEvents.length = 0;
r = await a.call('vnc_command', { action: 'key_type', text: 'a\nb' });
await sleep(100);
check('key_type keeps the line break', JSON.stringify(rfb.keyEvents.filter((e) => e.down).map((e) => e.key)) === JSON.stringify([0x61, 0xff0d, 0x62]));
r = await a.call('vnc_command', { action: 'key_tap', key: 'hyper' });
check('an unknown key comes back as a tool error', r.isError === true);
r = await a.call('vnc_command', { action: 'diff_check' });
check('diff_check', text(r).startsWith('changeDetected:'));
let t = Date.now();
r = await a.call('vnc_command', { action: 'wait', ms: 200 });
check('wait', text(r) === 'OK' && Date.now() - t >= 190);

// Queue
rfb.pointerEvents.length = 0;
r = await a.call('action_queue', { actions: [{ action: 'mouse_click', x: 100, y: 100 }, { action: 'key_tap', key: 'tab' }, { action: 'wait', ms: 50 }] });
await sleep(100);
check('action_queue reports each step', text(r) === '1. mouse_click: OK\n2. key_tap: OK\n3. wait: OK' && rfb.pointerEvents.some((e) => e.x === 125 && e.y === 125), JSON.stringify(text(r)));
r = await a.call('action_queue', { actions: [{ action: 'screenshot' }] });
check('action_queue takes no picture actions', r.isError === true);

// This session's size
const before = a.state.listChanged;
tools = (await a.client.listTools()).tools;
const configureTool = tools.find((t) => t.name === 'configure');
check('every timing setting says what it does', Object.values(configureTool.inputSchema.properties).every((p) => p.description.length > 15) && new Set(Object.values(configureTool.inputSchema.properties).map((p) => p.description)).size === Object.keys(configureTool.inputSchema.properties).length);
r = await a.call('configure', { reset: true });
check('configure reset says what it changed', text(r).startsWith('Changed: reset'), text(r).split('\n')[0]);
r = await a.call('configure', { max_dimension: 800 });
check('configure max_dimension changes this session only', text(r).includes('Changed: max_dimension') && text(r).includes('display: 800×500'), text(r).split('\n').slice(0, 3).join(' | '));
await sleep(50);
check('and announces the new tool list', a.state.listChanged === before + 1);
r = await a.call('vnc_command', { action: 'screenshot' });
check('screenshots follow', pngSize(r.content[0].data).w === 800);
rfb.pointerEvents.length = 0;
await a.call('vnc_command', { action: 'mouse_click', x: 400, y: 250 });
await sleep(100);
check('coordinates follow', rfb.pointerEvents.some((e) => e.x === 800 && e.y === 500));

// A second session: its own size, shared control
const b = await mcp();
r = await b.call('vnc_command', { action: 'screenshot' });
check('another session keeps its own size', pngSize(r.content[0].data).w === 1280);
r = await b.call('vnc_command', { action: 'key_tap', key: 'a' });
check('and is told how to take control', r.isError === true && text(r).includes('take_control'), text(r));
r = await b.call('take_control');
check('take_control', text(r).includes('now controls'));
r = await a.call('vnc_command', { action: 'key_tap', key: 'a' });
check('the first session is now the one denied', r.isError === true && text(r).includes('Another session'));
check('status says who controls', text(await a.call('status')).includes('controller: another session'));
await b.client.close();

// Profiles that do not exist
const c = await mcp({ CLAUDE_KVM_PROFILE: 'nope' });
r = await c.call('status');
check('a missing profile names the command that creates it', r.isError === true && text(r).includes('claude-kvm-daemon profile add nope --host <host>'), text(r).split('\n')[0]);
await c.client.close();
const d = await mcp({ VNC_HOST: '10.9.8.7', VNC_USERNAME: 'emre', VNC_PASSWORD: 'hunter2' });
r = await d.call('vnc_command', { action: 'screenshot' });
check('VNC_* variables are turned into the exact command, without the password', r.isError === true && text(r).includes('profile add <name> --host 10.9.8.7 --username emre') && !text(r).includes('hunter2'), text(r).split('\n')[2]);
await d.client.close();
const unnamed = await mcp({});
r = await unnamed.call("status");
check('a session that names no profile is told how to name one', r.isError === true && text(r).includes('names no profile') && text(r).includes('profile list'), text(r).split('\n')[0]);
await unnamed.client.close();

// The service restarts under a live session
serve.kill('SIGTERM'); await sleep(400);
r = await a.call('status');
check('a stopped service is explained to a live session', r.isError === true, text(r).split('\n')[0]);
for (let i = 0; i < 30 && rfb.connections > 0; i++) await sleep(100);
serve = spawn(DAEMON, ['serve', '--socket', socketPath, '--profiles', profilesPath]);
for (let i = 0; i < 50 && !fs.existsSync(socketPath); i++) await sleep(50);
// No tool is called here: the session finds the service again in the background.
for (let i = 0; i < 80 && rfb.connections === 0; i++) await sleep(100);
check('the session finds the service again without being asked', rfb.connections === 1);
r = await a.call('status');
for (let i = 0; i < 40 && !text(r).includes('state: connected'); i++) { await sleep(100); r = await a.call('status'); }
check('and is attached by the time it is asked', text(r).includes('state: connected'));
r = await a.call('vnc_command', { action: 'screenshot' });
check('keeping its own size', pngSize(r.content[0].data).w === 800);

await a.client.close();

// A session attaches when it starts, before any tool is called.
for (let i = 0; i < 30 && rfb.connections > 0; i++) await sleep(100);
check('with no session left the target is released', rfb.connections === 0);
const e = await mcp();
for (let i = 0; i < 40 && rfb.connections === 0; i++) await sleep(100);
check('a new session reaches the target without a tool call', rfb.connections === 1);
for (let i = 0; i < 20 && e.state.listChanged === 0; i++) await sleep(100);
tools = (await e.client.listTools()).tools;
check('and its tool list names the display from the start', tools[0].description.includes('Display: 1280×800px.') && e.state.listChanged >= 1);
await e.client.close();
serve.kill('SIGTERM'); await sleep(300);
await rfb.stopServer();
fs.rmSync(dir, { recursive: true, force: true });
console.log(`\n${passed}/${passed + failed} passed`);
process.exit(failed ? 1 : 0);
