// A small MCP client over the standard streams of a child process: enough to
// initialize, list and call tools, and count tool-list notifications. It
// checks nothing against the MCP schemas; the tests look at what comes back.
import { spawn } from 'node:child_process';

export async function connect({ command, args = [], env = {}, timeoutMs = 30000 }) {
  const child = spawn(command, args, { env, stdio: ['pipe', 'pipe', 'inherit'] });
  const waiting = new Map();
  const state = { listChanged: 0 };
  let buffer = '', nextId = 1, closed = false;

  child.stdout.on('data', (chunk) => {
    buffer += chunk;
    let end;
    while ((end = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, end); buffer = buffer.slice(end + 1);
      if (!line.trim()) continue;
      const message = JSON.parse(line);
      if (message.id !== undefined && waiting.has(message.id)) {
        waiting.get(message.id)(message); waiting.delete(message.id);
      } else if (message.method === 'notifications/tools/list_changed') {
        state.listChanged++;
      }
    }
  });
  const exited = new Promise((resolve) => child.on('exit', () => {
    closed = true;
    for (const settle of waiting.values()) settle({ error: { code: -1, message: 'the server exited' } });
    resolve();
  }));

  const request = (method, params) => new Promise((resolve, reject) => {
    if (closed) return reject(new Error('the server exited'));
    const id = nextId++;
    const timer = setTimeout(() => { waiting.delete(id); reject(new Error(`${method}: no answer in ${timeoutMs} ms`)); }, timeoutMs);
    waiting.set(id, (message) => {
      clearTimeout(timer);
      message.error ? reject(new Error(`${method}: ${message.error.message}`)) : resolve(message.result);
    });
    child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n');
  });

  const initialized = await request('initialize', {
    protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'end-to-end', version: '0.0.0' },
  });
  child.stdin.write(JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' }) + '\n');

  return {
    state,
    getServerVersion: () => initialized.serverInfo,
    getInstructions: () => initialized.instructions,
    listTools: () => request('tools/list', {}),
    callTool: ({ name, arguments: input = {} }) => request('tools/call', { name, arguments: input }),
    close: async () => { child.stdin.end(); await exited; },
  };
}
