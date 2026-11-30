// The link between the daemon and its target, as something a test can break: cut it, freeze it, bring it back.
// Two of them. sshLink is the real one, an SSH tunnel to the VNC port of a Mac; relayLink is a TCP relay on this
// machine, for rehearsing the same suite against the fake server of Tests/EndToEnd.
import { spawn, spawnSync } from 'node:child_process';
import net from 'node:net';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function answers(port) {
  return new Promise((resolve) => {
    const sock = net.connect({ host: '127.0.0.1', port });
    sock.once('connect', () => { sock.destroy(); resolve(true); });
    sock.once('error', () => resolve(false));
  });
}

// An SSH tunnel: 127.0.0.1:<localPort> here is 127.0.0.1:5900 on the Mac. The host key is the one known
// beforehand, and only the key given is offered; nothing is asked at a terminal.
export function sshLink({ user, host, keyFile, knownHostsFile, localPort }) {
  const options = [
    '-i', keyFile,
    '-o', 'IdentitiesOnly=yes', '-o', 'BatchMode=yes',
    '-o', 'StrictHostKeyChecking=yes', '-o', `UserKnownHostsFile=${knownHostsFile}`,
    '-o', 'ConnectTimeout=15', '-o', 'LogLevel=ERROR',
  ];
  const destination = `${user}@${host}`;
  let tunnel = null;

  async function up() {
    if (tunnel) return;
    tunnel = spawn('ssh', [
      ...options, '-N',
      '-o', 'ExitOnForwardFailure=yes', '-o', 'ServerAliveInterval=5', '-o', 'ServerAliveCountMax=3',
      '-L', `127.0.0.1:${localPort}:127.0.0.1:5900`, destination,
    ], { stdio: ['ignore', 'ignore', 'inherit'] });
    const mine = tunnel;
    mine.once('exit', () => { if (tunnel === mine) tunnel = null; });
    for (let i = 0; i < 100; i++) {
      if (await answers(localPort)) return;
      if (tunnel !== mine) break;
      await sleep(200);
    }
    throw new Error('the SSH tunnel did not come up');
  }

  async function cut() {
    if (!tunnel) return;
    const mine = tunnel;
    const gone = new Promise((resolve) => mine.once('exit', resolve));
    mine.kill('SIGKILL');
    await gone;
  }

  return {
    kind: 'ssh',
    up, cut,
    // Stopped, ssh keeps every socket open and moves nothing: to the daemon the target has gone silent.
    freeze() { tunnel?.kill('SIGSTOP'); },
    thaw() { tunnel?.kill('SIGCONT'); },
    // A command on the Mac, over a connection of its own.
    remote(command, input) {
      const done = spawnSync('ssh', [...options, destination, command], { input, encoding: 'utf8', timeout: 30000 });
      return { ok: done.status === 0, stdout: done.stdout ?? '', stderr: done.stderr ?? '' };
    },
  };
}

// The same four moves over a relay on this machine.
export function relayLink({ localPort, remotePort }) {
  let server = null;
  let frozen = false;
  const pairs = new Set();

  function up() {
    if (server) return Promise.resolve();
    server = net.createServer((near) => {
      const far = net.connect({ host: '127.0.0.1', port: remotePort });
      const pair = { near, far };
      pairs.add(pair);
      const drop = () => { near.destroy(); far.destroy(); pairs.delete(pair); };
      near.on('error', drop); far.on('error', drop);
      near.on('close', drop); far.on('close', drop);
      near.on('data', (d) => { if (!frozen) far.write(d); });
      far.on('data', (d) => { if (!frozen) near.write(d); });
    });
    return new Promise((resolve) => server.listen(localPort, '127.0.0.1', resolve));
  }

  function cut() {
    if (!server) return Promise.resolve();
    const closing = server; server = null;
    for (const { near, far } of pairs) { near.destroy(); far.destroy(); }
    pairs.clear();
    return new Promise((resolve) => closing.close(resolve));
  }

  return {
    kind: 'relay',
    up, cut,
    // What arrives while frozen is dropped: a connection made then stays silent, as one through a stopped ssh.
    freeze() { frozen = true; },
    thaw() { frozen = false; for (const { near, far } of pairs) { near.destroy(); far.destroy(); } pairs.clear(); },
    remote: null,
  };
}
