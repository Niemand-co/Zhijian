import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, realpathSync, rmSync } from 'node:fs';
import { randomBytes, randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { connect } from 'node:tls';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { privateAddress, startDirect } from '../direct.mjs';
import { pairingPayload } from '../pairing.mjs';
import { pairingPNG } from '../windows-qr.mjs';

const pairing = {
  type: 'zhijian-codex-v1', url: 'wss://192.168.10.52:8788', token: 'fixture-'.repeat(6),
  pin: '0123456789abcdef'.repeat(4), name: '家里 🖥 Mac'
};

test('direct startup accepts private IPv4 only, QR round-trips a Unicode machine name', () => {
  for (const address of ['0.0.0.0', '1.2.3.4', '127.0.0.1', '::', 'localhost', '10.10.10.10:9000']) {
    assert.throws(() => privateAddress(address));
  }
  assert.equal(privateAddress('192.168.1.2'), '192.168.1.2');
  const payload = pairingPayload({ ...pairing, skip: 1 });
  assert.deepEqual(JSON.parse(payload), pairing);
  assert.match(payload, /^[\x20-\x7e]+$/);
  assert.ok(pairingPNG(payload).length > 400);
});

test('Swift and Windows direct QR images decode with Apple Core Image', {
  skip: process.platform !== 'darwin' || !!process.env.SKIP_MAC_QR
}, () => {
  const payload = pairingPayload(pairing);
  const verify = (file, args, input) => {
    const result = spawnSync('/usr/bin/swift', [
      '-module-cache-path', join(tmpdir(), 'zhijian-direct-module-cache'),
      fileURLToPath(new URL(file, import.meta.url)), ...args
    ], { input: input + '\n', encoding: 'utf8', timeout: 90000 });
    assert.equal(result.status, 0, result.stderr || result.error?.message);
    return result.stdout.trim();
  };
  assert.equal(verify('../qr.swift', ['--verify'], payload), 'OK');
  assert.equal(verify('./verifyPNG.swift', [], pairingPNG(payload).toString('base64')), payload);
});

// Minimal test-only WebSocket client for a loopback fixture. It checks the
// exact leaf pin before sending a disposable test token and never logs it.
async function handshake(t, {url, pin, token}) {
  const { hostname, port } = new URL(url);
  assert.equal(hostname, '127.0.0.1');
  const socket = connect({ host: hostname, port, rejectUnauthorized: false });
  t.after(() => socket.destroy());
  await once(socket, 'secureConnect');
  const fingerprint = socket.getPeerCertificate().fingerprint256.replaceAll(':', '').toLowerCase();
  if (fingerprint !== pin) {
    socket.destroy();
    throw Error('certificate mismatch');
  }
  socket.write([
    // Send the Host header the iPad would set while the actual socket stays on loopback.
    'GET / HTTP/1.1', 'Host: 192.168.10.52:8788', 'Connection: Upgrade', 'Upgrade: websocket',
    'Sec-WebSocket-Version: 13', 'Sec-WebSocket-Key: ' + randomBytes(16).toString('base64'),
    'Authorization: Bearer ' + token, '', ''
  ].join('\r\n'));

  const stream = socket[Symbol.asyncIterator]();
  let buf = Buffer.alloc(0);
  async function grow() {
    const {value, done} = await stream.next();
    if (done) throw Error('connection closed');
    buf = Buffer.concat([buf, value]);
  }
  async function take(count) {
    while (buf.length < count) await grow();
    const data = buf.subarray(0, count);
    buf = buf.subarray(count);
    return data;
  }
  while (buf.indexOf('\r\n\r\n') === -1) await grow();
  const headers = (await take(buf.indexOf('\r\n\r\n') + 4)).toString();
  const status = Number(headers.split(' ')[1]);
  async function rpc(id, method, params) {
    const outgoing = Buffer.from(JSON.stringify({id, method, params}));
    const length = outgoing.length;
    assert(length < 65536);
    const header = length < 126 ? [129, 128 + length] : [129, 254, length >> 8, length & 255];
    const mask = randomBytes(4);
    socket.write(Buffer.concat([Buffer.from(header), mask, outgoing.map((b,i) => b ^ mask[i % 4])]));
    if (id === undefined) return;
    while (true) {
      const [op, size] = await take(2);
      assert.equal(op, 129);
      assert(size <= 126);
      const bytes = size < 126 ? size : (await take(2)).readUInt16BE();
      const message = JSON.parse((await take(bytes)).toString());
      if (message.id !== id) continue;
      if (message.error) throw Error(method + ': ' + message.error.message);
      return message.result;
    }
  }
  return {status, socket, rpc};
}

test('actual Codex App Server via WSS checks auth and lists an isolated project, then stops', {
  skip: !process.env.TEST_REAL_CLI || !!process.env.SKIP_LOOPBACK, timeout: 30000
}, async t => {
  const base = realpathSync(mkdtempSync(join(tmpdir(), 'zhijian-codex-direct-')));
  const env = {
    HOME: base, USERPROFILE: base, CODEX_HOME: base, PATH: process.env.PATH, TMPDIR: base,
    OPENAI_BASE_URL: 'http://127.0.0.1:1/v1'
  };
  const abort = new AbortController();
  t.after(() => { abort.abort(); rmSync(base, { recursive: true, force: true }); });
  const session = await startDirect({
    address: '127.0.0.1', port: 0, name: '本机测试', cwd: base, env, signal: abort.signal
  });
  assert.match(session.pairing.token, /^[a-zA-Z0-9_-]{43}$/);
  await assert.rejects(handshake(t, { ...session.pairing, pin: '0'.repeat(64) }), /certificate mismatch/);
  const invalid = await handshake(t, { ...session.pairing, token: 'wrong-fixture-token' });
  assert.equal(invalid.status, 401);
  invalid.socket.destroy();
  const {rpc, status, socket} = await handshake(t, session.pairing);
  assert.equal(status, 101);
  await rpc(1, 'initialize', {clientInfo:{name:'zhijian_test',version:'0.3.0'},capabilities:{experimentalApi:true}});
  await rpc(undefined, 'initialized', {});
  assert.equal((await rpc(2, 'project/list', {})).data.length, 0);
  const name = '纸间回环测试';
  await rpc(3, 'project/create', {name, roots:[{path:base}], idempotencyKey:randomUUID()});
  const result = await rpc(4, 'project/list', {});
  assert.equal(result.data[0]?.name, name);
  const closed = once(socket, 'close');
  abort.abort();
  socket.resume();
  await closed;
  session.close();
});
