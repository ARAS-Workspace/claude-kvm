// A minimal RFB 3.8 server with classic VNC authentication, for tests.
//   const rfb = createRfb(5998, 'testpw12'); await rfb.startServer(); ... await rfb.stopServer();
import net from 'node:net';
import crypto from 'node:crypto';

export function createRfb(PORT, PASSWORD) {
let size = { w: 1600, h: 1000 };
let server = null;
const sockets = new Set();
const pointerEvents = [];
const keyEvents = [];
let authOK = 0;
let hasDES = true;

function vncAuthExpected(challenge) {
  const key = Buffer.alloc(8);
  Buffer.from(PASSWORD).copy(key, 0, 0, 8);
  for (let i = 0; i < 8; i++) { let b = key[i], r = 0; for (let k = 0; k < 8; k++) { r = (r << 1) | (b & 1); b >>= 1; } key[i] = r; }
  const c = crypto.createCipheriv('des-ede3-ecb', Buffer.concat([key, key, key]), null); c.setAutoPadding(false);
  return Buffer.concat([c.update(challenge), c.final()]);
}

// When set to a number, a button press repaints the screen in another shade after that many ms,
// the way a real desktop shows the effect of a click a moment later. When set to 'silent' the
// screen changes but no update is sent: only a request for the whole frame shows it.
let repaintDelay = null;
let shade = 0x7f;
function fbUpdate(w, h, fill = shade) {
  const hdr = Buffer.alloc(16);
  hdr[0] = 0; hdr.writeUInt16BE(1, 2);
  hdr.writeUInt16BE(0, 4); hdr.writeUInt16BE(0, 6); hdr.writeUInt16BE(w, 8); hdr.writeUInt16BE(h, 10);
  hdr.writeInt32BE(0, 12);
  return Buffer.concat([hdr, Buffer.alloc(w * h * 4, fill)]);
}
// One rectangle of the screen, for a request that asked for less than all of it.
function fbRect(x, y, w, h) {
  const hdr = Buffer.alloc(16);
  hdr[0] = 0; hdr.writeUInt16BE(1, 2);
  hdr.writeUInt16BE(x, 4); hdr.writeUInt16BE(y, 6); hdr.writeUInt16BE(w, 8); hdr.writeUInt16BE(h, 10);
  hdr.writeInt32BE(0, 12);
  return Buffer.concat([hdr, Buffer.alloc(w * h * 4, shade)]);
}
// A frozen server keeps its sockets open and answers nothing: a paused or sleeping machine.
let frozen = false;
// How the server misbehaves, for the outage suite:
//   'mute'   accepts a connection and never says a word, not even its greeting
//   'drop'   completes the handshake and closes when the first whole frame is asked for
//   'stall'  answers a request for a whole frame with half of it, and then nothing
let fault = null;
// Every connection accepted before `greetLateUntil` gets its greeting `greetLate` ms late. A window rather
// than a count: the daemon makes a probe connection before the real one, and both must be slow.
let greetLate = 0;
let greetLateUntil = 0;
// When set, the server keeps one request per client and answers it that many ms after it came, unless a newer
// request came meanwhile and took its place. A request for changes only is never answered: the screen is still.
let answerLate = 0;
function desktopSize(w, h) {
  const b = Buffer.alloc(16);
  b[0] = 0; b.writeUInt16BE(1, 2); b.writeUInt16BE(w, 8); b.writeUInt16BE(h, 10); b.writeInt32BE(-223, 12);
  return b;
}

function handle(sock) {
  sockets.add(sock);
  sock.on('close', () => sockets.delete(sock));
  sock.on('error', () => {});
  let buf = Buffer.alloc(0);
  let stage = 'version';
  let challenge = null;
  let pending = null;
  if (fault === 'mute') return;
  if (Date.now() < greetLateUntil) { setTimeout(() => { if (!sock.destroyed) sock.write('RFB 003.008\n'); }, greetLate); }
  else sock.write('RFB 003.008\n');
  const take = (n) => { const b = buf.subarray(0, n); buf = buf.subarray(n); return b; };
  sock.on('data', (d) => {
    if (frozen) return;
    buf = Buffer.concat([buf, d]);
    for (;;) {
      if (stage === 'version') {
        if (buf.length < 12) return; take(12);
        sock.write(Buffer.from([1, hasDES ? 2 : 1])); stage = 'sectype';
      } else if (stage === 'sectype') {
        if (buf.length < 1) return; const t = take(1)[0];
        if (t === 2) { challenge = crypto.randomBytes(16); sock.write(challenge); stage = 'auth'; }
        else { sock.write(Buffer.from([0, 0, 0, 0])); stage = 'clientinit'; }
      } else if (stage === 'auth') {
        if (buf.length < 16) return; const resp = take(16);
        if (resp.equals(vncAuthExpected(challenge))) { authOK++; sock.write(Buffer.from([0, 0, 0, 0])); stage = 'clientinit'; }
        else { sock.write(Buffer.from([0, 0, 0, 1, 0, 0, 0, 3, 98, 97, 100])); sock.end(); return; }
      } else if (stage === 'clientinit') {
        if (buf.length < 1) return; take(1);
        const init = Buffer.alloc(24 + 4);
        init.writeUInt16BE(size.w, 0); init.writeUInt16BE(size.h, 2);
        init[4] = 32; init[5] = 24; init[6] = 0; init[7] = 1;
        init.writeUInt16BE(255, 8); init.writeUInt16BE(255, 10); init.writeUInt16BE(255, 12);
        init[14] = 16; init[15] = 8; init[16] = 0;
        init.writeUInt32BE(4, 20); init.write('test', 24);
        sock.write(init); stage = 'msgs';
      } else {
        if (buf.length < 1) return;
        const t = buf[0];
        if (t === 0) { if (buf.length < 20) return; take(20); }
        else if (t === 2) { if (buf.length < 4) return; const n = buf.readUInt16BE(2); if (buf.length < 4 + 4 * n) return; take(4 + 4 * n); }
        else if (t === 3) { if (buf.length < 10) return; const m = take(10); if (answerLate > 0) { clearTimeout(pending); const whole = m[1] === 0; const x = m.readUInt16BE(2), y = m.readUInt16BE(4), w = m.readUInt16BE(6), h = m.readUInt16BE(8); pending = setTimeout(() => { if (whole && !sock.destroyed) sock.write(w >= size.w && h >= size.h ? fbUpdate(size.w, size.h) : fbRect(x, y, w, h)); }, answerLate); } else if (m[1] === 0) { const w = m.readUInt16BE(6), h = m.readUInt16BE(8); if (fault === 'drop') { sock.destroy(); return; } if (fault === 'stall') { const whole = fbUpdate(size.w, size.h); sock.write(whole.subarray(0, whole.length >> 1)); return; } sock.write(w >= size.w && h >= size.h ? fbUpdate(size.w, size.h) : fbRect(m.readUInt16BE(2), m.readUInt16BE(4), w, h)); } }
        else if (t === 4) { if (buf.length < 8) return; const m = take(8); keyEvents.push({ down: m[1], key: m.readUInt32BE(4) }); }
        else if (t === 5) { if (buf.length < 6) return; const m = take(6); pointerEvents.push({ mask: m[1], x: m.readUInt16BE(2), y: m.readUInt16BE(4) }); if (m[1] !== 0 && repaintDelay === 'silent') { shade = (shade + 0x20) & 0xff; } else if (m[1] !== 0 && repaintDelay !== null) { setTimeout(() => { shade = (shade + 0x20) & 0xff; if (!sock.destroyed) sock.write(fbUpdate(size.w, size.h)); }, repaintDelay); } }
        else if (t === 6) { if (buf.length < 8) return; const n = buf.readUInt32BE(4); if (buf.length < 8 + n) return; take(8 + n); }
        else { console.log('unknown client msg', t); sock.destroy(); return; }
      }
    }
  });
}
const startServer = () => new Promise((r) => { server = net.createServer(handle); server.listen(PORT, '127.0.0.1', r); });
const stopServer = () => new Promise((r) => { for (const s of sockets) s.destroy(); server.close(() => r()); });
function resize(w, h) { size = { w, h }; for (const s of sockets) { s.write(desktopSize(w, h)); s.write(fbUpdate(w, h)); } }


try { crypto.createCipheriv('des-ede3-ecb', Buffer.alloc(24), null); } catch { hasDES = false; }
return {
  startServer, stopServer, resize, pointerEvents, keyEvents,
  repaintAfterClick(ms) { repaintDelay = ms; },
  // What was copied on the target, sent to every client as a real server would.
  sendClipboard(text) { const t = Buffer.from(text, 'latin1'); const h = Buffer.alloc(8); h[0] = 3; h.writeUInt32BE(t.length, 4); for (const s of sockets) s.write(Buffer.concat([h, t])); },
  misbehave(how) { fault = how; },
  greetLateFor(windowMs, lateMs) { greetLate = lateMs; greetLateUntil = Date.now() + windowMs; },
  answerLateBy(ms) { answerLate = ms; },
  freeze() { frozen = true; },
  unfreeze() { frozen = false; },
  get authOK() { return authOK; },
  get hasDES() { return hasDES; },
  get connections() { return sockets.size; },
};
}
