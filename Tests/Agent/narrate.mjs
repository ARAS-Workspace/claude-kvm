// Reads the stream of a headless Claude Code session on standard input and tells it as it happens: one line
// per thing the agent said or did, on standard output; every picture a tool returned, as a file; and at the
// end the whole run as a Markdown table.
//   claude -p ... --output-format stream-json --verbose | node Tests/Agent/narrate.mjs <output directory>
// Leaves in the directory: frames/NNN.png, steps.md, result.json.
// Exits 0 when the session ended without an error and its last line says `RESULT: done`.
import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';

const OUT = process.argv[2];
if (!OUT) { console.error('Usage: node Tests/Agent/narrate.mjs <output directory>'); process.exit(2); }
fs.mkdirSync(path.join(OUT, 'frames'), { recursive: true });

const started = Date.now();
const clock = () => { const s = Math.floor((Date.now() - started) / 1000); return `${String(Math.floor(s / 60)).padStart(2, '0')}:${String(s % 60).padStart(2, '0')}`; };
const oneLine = (text, limit = 160) => { const t = String(text).replace(/\s+/g, ' ').trim(); return t.length > limit ? `${t.slice(0, limit - 1)}…` : t; };
const cell = (text) => oneLine(text, 200).replace(/\|/g, '\\|');
const short = (name) => name.replace(/^mcp__[^_]+(?:-[^_]+)*__/, '');

// What a tool was asked to do, in a few words
function describe(input = {}) {
  if (Array.isArray(input.actions)) return input.actions.map((a) => describe(a)).join(' → ');
  const { action, ...rest } = input;
  const details = Object.entries(rest).map(([k, v]) => `${k}=${typeof v === 'string' ? JSON.stringify(v) : JSON.stringify(v)}`).join(' ');
  return [action, details].filter(Boolean).join(' ');
}

const rows = [];
const pending = new Map();
let frames = 0, steps = 0, result = null, model = null, lastText = '';

function say(kind, text) { console.log(`[${clock()}] ${kind.padEnd(6)} ${text}`); }

function onAssistant(message) {
  for (const block of message.content ?? []) {
    if (block.type === 'text' && block.text.trim()) {
      lastText = block.text;
      say('agent', oneLine(block.text, 300));
      rows.push({ at: clock(), who: 'agent', what: cell(block.text), frame: '' });
    } else if (block.type === 'tool_use') {
      steps++;
      const what = `${short(block.name)} ${describe(block.input)}`.trim();
      say('tool', oneLine(what, 300));
      const row = { at: clock(), who: `step ${steps}`, what: cell(what), frame: '' };
      rows.push(row);
      pending.set(block.id, row);
    }
  }
}

function onUser(message) {
  if (!Array.isArray(message.content)) return;
  for (const block of message.content) {
    if (block.type !== 'tool_result') continue;
    const row = pending.get(block.tool_use_id);
    pending.delete(block.tool_use_id);
    const parts = Array.isArray(block.content) ? block.content : [{ type: 'text', text: String(block.content ?? '') }];
    const texts = [], saved = [];
    for (const part of parts) {
      if (part.type === 'text' && part.text.trim()) texts.push(part.text);
      if (part.type === 'image' && part.source?.data) {
        frames++;
        const name = `${String(frames).padStart(3, '0')}.png`;
        fs.writeFileSync(path.join(OUT, 'frames', name), Buffer.from(part.source.data, 'base64'));
        saved.push(name);
      }
    }
    const told = [block.is_error ? 'refused:' : '', oneLine(texts.join(' '), 200), saved.length ? `[${saved.join(', ')}]` : ''].filter(Boolean).join(' ');
    say(block.is_error ? 'error' : 'saw', told || '(nothing)');
    if (row) { row.frame = saved.join(', '); if (block.is_error) row.what += ` — refused: ${cell(texts.join(' '))}`; }
  }
}

for await (const line of readline.createInterface({ input: process.stdin })) {
  if (!line.trim()) continue;
  let event;
  try { event = JSON.parse(line); } catch { console.log(line); continue; }
  if (event.type === 'system' && event.subtype === 'init') {
    model = event.model;
    const servers = (event.mcp_servers ?? []).map((s) => `${s.name}: ${s.status}`).join(', ');
    say('start', `model ${event.model}; MCP ${servers || 'none'}; ${(event.tools ?? []).length} tool(s)`);
  } else if (event.type === 'assistant') onAssistant(event.message ?? {});
  else if (event.type === 'user') onUser(event.message ?? {});
  else if (event.type === 'result') result = event;
}

const verdict = /^RESULT:\s*(done|failed)\b\s*-?\s*(.*)$/m.exec(result?.result ?? lastText ?? '');
const done = !!result && result.is_error !== true && verdict?.[1] === 'done';
const summary = {
  done,
  verdict: verdict ? `${verdict[1]} - ${verdict[2]}` : null,
  model,
  steps,
  frames,
  turns: result?.num_turns ?? null,
  seconds: Math.round((Date.now() - started) / 1000),
  cost_usd: result?.total_cost_usd ?? null,
  ended: result ? (result.subtype ?? 'result') : 'the stream ended without a result',
};
fs.writeFileSync(path.join(OUT, 'result.json'), `${JSON.stringify(summary, null, 2)}\n`);

const table = [
  `**${done ? 'Done' : 'Not done'}** — ${summary.verdict ?? summary.ended}`,
  '',
  `Model \`${model ?? 'unknown'}\` · ${steps} step(s) · ${frames} picture(s) · ${summary.turns ?? '?'} turn(s) · ${summary.seconds} s${summary.cost_usd != null ? ` · $${summary.cost_usd.toFixed(2)}` : ''}`,
  '',
  '| Time | | What | Picture |',
  '|---|---|---|---|',
  ...rows.map((r) => `| ${r.at} | ${r.who} | ${r.what} | ${r.frame} |`),
  '',
].join('\n');
fs.writeFileSync(path.join(OUT, 'steps.md'), table);

say('end', `${summary.verdict ?? summary.ended}; ${steps} step(s), ${summary.seconds} s`);
process.exit(done ? 0 : 1);
