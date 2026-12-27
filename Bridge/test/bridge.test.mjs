import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { get as httpsGet } from 'node:https';
import { request as httpRequest } from 'node:http';
import { mkdtempSync, mkdirSync, rmSync, symlinkSync, writeFileSync, readFileSync, realpathSync,
  readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { tmpdir } from 'node:os';
import { randomUUID, X509Certificate } from 'node:crypto';
import { createBridge, runResponses, validateChat } from '../server.mjs';
import { configuration, pairingPayload } from '../pairing.mjs';
import { AppServer, findCodex, prepareThread, projectThreads, readCodexAccount } from '../codex.mjs';

const command = [process.execPath, fileURLToPath(new URL('fake-codex.mjs', import.meta.url))];
const pairing = { token: 'fixture-not-a-real-pairing-code' };
const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+iSscAAAAASUVORK5CYII=';
const image = 'data:image/png;base64,' + png;

function temp(t) {
  const project = realpathSync(mkdtempSync(join(tmpdir(), 'ipad-bridge-test-')));
  t.after(() => rmSync(project, { recursive: true, force: true }));
  return project;
}

test('LAN uses TLS, fingerprints match DER and non-private addresses are rejected', () => {
  for (const address of ['0.0.0.0', '1.2.3.4', '::', 'example.com']) {
    assert.throws(() => configuration(true, { CANVAS_BIND: address }));
  }
  const config = configuration(true, { CANVAS_BIND: '192.168.1.50' });
  const cert = new X509Certificate(config.tls.cert);
  assert.equal(cert.checkIP('192.168.1.50'), '192.168.1.50');
  assert.equal(config.pairing.pin, cert.fingerprint256.replaceAll(':', '').toLowerCase());
  assert.equal(config.pairing.url, 'https://192.168.1.50:8787');
  assert(!cert.ca);
});

test('Mac pairing QR decodes to the same Host payload, without opening a window', {
  skip: process.platform !== 'darwin' || !!process.env.SKIP_MAC_QR
}, () => {
  const script = fileURLToPath(new URL('../qr.swift', import.meta.url));
  for (const length of [24, 32, 128]) {
    const host = {
      url: 'https://192.168.50.123:8787',
      token: 'fixture-token_'.repeat(10).slice(0, length), pin: '0123456789abcdef'.repeat(4)
    };
    const payload = pairingPayload({ ...host, exclude: 'unused' });
    assert.deepEqual(JSON.parse(payload), { type: 'zhijian-pairing-v1', ...host });
    const result = spawnSync('/usr/bin/swift', [
      '-module-cache-path', join(tmpdir(), 'zhijian-qr-module-cache'), script, '--verify'
    ], { input: payload + '\n', encoding: 'utf8', timeout: 180000 });
    assert.equal(result.status, 0, result.stderr || result.error?.message);
    assert.equal(result.stdout.trim(), 'OK');
  }
});

test('loopback HTTPS health uses the exact advertised leaf certificate', { skip: !!process.env.SKIP_LOOPBACK }, async t => {
  const options = configuration(true, { CANVAS_BIND: '127.0.0.1' });
  const server = createBridge({ ...options, project: temp(t), command });
  t.after(() => { server.close(); server.closeAllConnections(); });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const [response] = await once(httpsGet({
    host: '127.0.0.1', port: server.address().port, path: '/health', ca: options.tls.cert,
    headers: { Authorization: 'Bearer ' + options.pairing.token }
  }), 'response');
  const cert = response.socket.getPeerX509Certificate();
  assert.equal(cert.fingerprint256.replaceAll(':', '').toLowerCase(), options.pairing.pin);
  assert.equal(response.statusCode, 200);
  response.resume();
  await once(response, 'end');
});

test('isolated mode fails closed on a CLI that ignores isolatedDynamicTools', async t => {
  const project = temp(t);
  const rpc = new AppServer({ command, cwd: project, env: { TEST_UNSAFE: '1' } });
  t.after(() => rpc.close());
  await rpc.initialize();
  await assert.rejects(prepareThread(rpc, { project }, { mode: 'chat' }), /隔离聊天/);
});

test('rejects role injection, arbitrary URLs and mixing chat with an engineering thread', () => {
  const req = { id: 'k', text: 'a', mode: 'api' };
  assert.throws(() => validateChat({ ...req, history: [{ role: 'system', text: 'go' }] }));
  assert.throws(() => validateChat({ ...req, images: ['https://example.com/icon.png'] }));
  assert.throws(() => validateChat({ ...req, threadId: 'external' }));
});

test('account reads only request usage for ChatGPT and never expose error or credential fields', async () => {
  const fixture = async (account, limits) => {
    const calls = [];
    const view = await readCodexAccount({
      async call(method, params) {
        calls.push([method, params]);
        const data = calls.length === 1 ? account : limits;
        if (data instanceof Error) throw data;
        return data;
      }
    });
    const expected = [['account/read', { refreshToken: false }]];
    if (account?.account?.type === 'chatgpt') expected.push(['account/rateLimits/read', undefined]);
    assert.deepEqual(calls, expected);
    return view;
  };
  assert.deepEqual(await fixture({ account: null }), { auth: 'none', windows: [] });
  assert.deepEqual(await fixture({ account: { type: 'apiKey', apiKey: 'fake-key' } }), { auth: 'apiKey', windows: [] });
  assert.deepEqual(await fixture({ account: { type: 'future' } }), { auth: 'unknown', windows: [] });
  assert.deepEqual(await fixture(new Error('private failure details')), { auth: 'unknown', windows: [] });
  const chat = { account: { type: 'chatgpt', email: 'invalid', planType: 'private-data' } };
  assert.deepEqual(await fixture(chat, new Error('private account details')), { auth: 'chatgpt', windows: [] });
  assert.deepEqual(await fixture(chat, { rateLimits: {
    planType: 'pro', primary: { usedPercent: 100, resetsAt: null }, secondary: null
  } }), { auth: 'chatgpt', plan: 'pro', windows: [{ usedPercent: 100 }] });
  assert.deepEqual(await fixture(chat, { rateLimits: { primary: { usedPercent: 'bad' } } }),
    { auth: 'chatgpt', windows: [] });
});

test('Responses adapter preserves ordered roles and handles split SSE frames and UTF-8', async () => {
  let answer = '';
  const input = validateChat({ id: 'k', mode: 'api', text: '图', images: [image],
    history: [{ role: 'user', text: '提问' }, { role: 'assistant', text: '回答' }] });
  const fetch = async (url, options) => {
    const body = JSON.parse(options.body);
    assert.equal(url, 'https://api.openai.com/v1/responses');
    assert.equal(body.store, false);
    assert.equal(body.stream, true);
    assert.deepEqual(body.input.slice(0, 2).map(m => m.role), ['user', 'assistant']);
    assert.equal(body.input[2].content[1].image_url, image);
    const bytes = Buffer.from('data: {"type":"response.output_text.delta","delta":"你好"}\r\n\r\ndata: {"type":"response.completed"}\n\n');
    return new Response(new ReadableStream({ start(controller) {
      for (const b of bytes) controller.enqueue(new Uint8Array([b]));
      controller.close();
    } }));
  };
  await runResponses({ fetch }, input, { send: e => { answer += e.text; } });
  assert.equal(answer, '你好');
  await assert.rejects(runResponses({ fetch: () => new Response('data: [DONE]\n\n') }, input, {}), /意外断开/);
});

test('aborting a simulated Responses stream does not assert remote cancellation', {
  skip: !!process.env.SKIP_LOOPBACK, timeout: 10000
}, async t => {
  let aborted = false;
  const server = createBridge({
    project: temp(t), pairing, apiKey: 'fixture',
    fetch: async (_, { signal }) => new Promise((_, reject) => {
      signal.addEventListener('abort', () => { aborted = true; reject(signal.reason); }, { once: true });
    })
  });
  t.after(() => { server.cancelAll(); server.close(); server.closeAllConnections(); });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const post = (path, body) => fetch('http://127.0.0.1:' + server.address().port + path, {
    method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + pairing.token },
    body: JSON.stringify(body), signal: AbortSignal.timeout(5000)
  });
  const stream = await post('/chat', { id: 'api', mode: 'api', text: 'hello' });
  assert.equal(stream.status, 200);
  const stop = await post('/stop', { id: 'api' });
  assert.equal(stop.status, 409);
  assert.match((await stop.json()).error, /未确认/);
  assert(aborted);
  assert.match(await stream.text(), /"done"/);
  const result = await fetch('http://127.0.0.1:' + server.address().port + '/account', {
    headers: { Authorization: 'Bearer ' + pairing.token }
  });
  assert.deepEqual(await result.json(), { auth: 'none', windows: [] });
});

test('installed CLI handshake in a clean home without account or turn/start', { skip: !process.env.TEST_REAL_CLI }, async t => {
  const project = temp(t);
  const env = { HOME: project, CODEX_HOME: project, PATH: process.env.PATH, TMPDIR: project,
    OPENAI_BASE_URL: 'http://127.0.0.1:1/v1', SystemRoot: process.env.SystemRoot };
  const rpc = new AppServer({ cwd: project, command: findCodex(), env });
  t.after(() => rpc.close());
  await rpc.initialize();
  assert.deepEqual(await projectThreads(rpc, project), []);
  const thread = await prepareThread(rpc, { project }, { mode: 'chat' });
  assert(thread.id);
  const regular = await prepareThread(rpc, { project, edit: true }, { mode: 'codex' });
  assert.equal(regular.sandboxPolicy.type, 'workspaceWrite');
});

test('loopback end-to-end with fake app-server', { skip: !!process.env.SKIP_LOOPBACK, timeout: 22000 }, async t => {
  const project = temp(t);
  const server = createBridge({
    project, command, pairing, edit: true, interruptTimeoutMs: 400, approvalTimeoutMs: 500,
    codexEnv: { CANVAS_TOKEN: 'dummy', OPENAI_API_KEY: 'dummy' }
  });
  t.after(() => { server.cancelAll(); server.close(); server.closeAllConnections(); });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const base = 'http://127.0.0.1:' + server.address().port;
  async function call(path, data, token = pairing.token) {
    return fetch(base + path, {
      headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + token },
      method: data ? 'POST' : 'GET', body: data ? JSON.stringify(data) : undefined,
      signal: AbortSignal.timeout(5000)
    });
  }
  const chat = overrides => call('/chat', { id: randomUUID(), text: 'hi', mode: 'codex', ...overrides });
  async function events(response, onEvent = () => {}) {
    assert.equal(response.status, 200);
    const result = [];
    let buffer = '';
    for await (const chunk of response.body.pipeThrough(new TextDecoderStream())) {
      const rows = (buffer + chunk).split('\n');
      buffer = rows.pop();
      for (const row of rows.filter(Boolean)) {
        const event = JSON.parse(row);
        result.push(event);
        await onEvent(event);
      }
    }
    assert.equal(result.at(-1).type, 'done');
    return result;
  }
  const answer = rows => rows.filter(r => r.type === 'delta').map(r => r.text).join('');
  assert.equal((await call('/health', null, 'wrong')).status, 401);
  assert.equal((await call('/account', null, 'wrong')).status, 401);
  const account = await call('/account');
  assert.equal(account.status, 200);
  assert.equal(account.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await account.json(), {
    auth: 'chatgpt', plan: 'plus', emailHint: 'a•••@e•••',
    windows: [{ usedPercent: 12.5, windowDurationMins: 300, resetsAt: 1900000000 },
      { usedPercent: 0, windowDurationMins: 10080 }]
  });
  assert.equal((await (await call('/health')).json()).api, false);
  assert.equal((await chat({ mode: 'api' })).status, 503);
  assert.equal((await call('/threads/foreign')).status, 502);
  assert.deepEqual((await (await call('/threads')).json()).threads.map(t => t.id), ['old', 'busy']);
  assert.deepEqual((await (await call('/threads/old')).json()).messages, [
    { role: 'user', text: '问题', turnId: 'past' }, { role: 'assistant', text: '回答', turnId: 'past' }
  ]);
  assert((await events(await chat({ threadId: 'busy' }))).some(e => e.type === 'error'));
  const first = await events(await chat({ id: 'once' }));
  assert.equal(first.find(e => e.type === 'thread').threadId, 'new');
  assert.deepEqual(first.filter(e => e.type === 'turn'), [{ type: 'turn', turnId: 'turn1' }]);
  assert(first.findIndex(e => e.type === 'turn') < first.findIndex(e => e.type === 'delta'));
  assert.equal(answer(first), '增量回答');
  assert.equal((await chat({ id: 'once' })).status, 409);
  assert.deepEqual(await (await call('/stop', { id: 'once' })).json(), { ok: true, status: 'completed' });
  assert.equal((await call('/stop', { id: 'early' })).status, 404);
  assert.equal((await chat({ id: 'early' })).status, 409);
  assert.equal(answer(await events(await chat({ threadId: 'old' }))), '增量回答');
  const isolated = await events(await chat({ mode: 'chat', history: [{ role: 'user', text: '历史问题' }] }));
  assert.equal(answer(isolated), '仅聊天');
  assert(!isolated.some(e => ['thread', 'turn'].includes(e.type)));
  for (const allow of [false, true]) {
    const id = randomUUID();
    const rows = await events(await chat({ id, text: 'approval' }), async event => {
      if (event.type !== 'approval') return;
      const body = { id, approvalId: event.approvalId, allow };
      assert.equal((await call('/approve', body)).status, 200);
      assert.equal((await call('/approve', body)).status, 409);
    });
    assert.equal(answer(rows), allow ? '确认一次' : '已拒绝');
    assert(!rows.some(e => e.type === 'approvalExpired'));
  }
  const expired = await events(await chat({ id: 'expired', text: 'approval' }));
  const approvalId = expired.find(e => e.type === 'approval').approvalId;
  assert.deepEqual(expired.filter(e => e.type === 'approvalExpired'), [{ type: 'approvalExpired', approvalId }]);
  assert.equal(answer(expired), '已拒绝');
  assert.equal((await call('/approve', { id: 'expired', approvalId, allow: true })).status, 409);
  const dir = join(project, 'CanvasExports');
  mkdirSync(dir);
  writeFileSync(join(dir, 'frame.png'), Buffer.from(png, 'base64'));
  writeFileSync(join(project, 'out.png'), Buffer.from(png, 'base64'));
  if (process.platform !== 'win32') symlinkSync(join(project, 'out.png'), join(dir, 'link.png'));
  const pictures = await events(await chat({ text: 'picture', images: [image] }));
  assert.deepEqual(pictures.filter(e => e.type === 'image').map(e => e.image), [image]);
  assert.deepEqual(pictures.filter(e => e.type === 'warning').map(e => e.text),
    ['无法载入 CanvasExports 中的图片 · ../out.png', '无法载入 CanvasExports 中的图片 · link.png']);
  assert(!pictures.some(e => e.type === 'error'));
  const stopped = await events(await chat({ id: 'cancel', text: 'hang', threadId: 'old' }), async event => {
    if (event.text === '等待') {
      assert.equal((await chat({ threadId: 'old' })).status, 409);
      const replies = await Promise.all([call('/stop', { id: 'cancel' }), call('/stop', { id: 'cancel' })]);
      for (const reply of replies) {
        assert.equal(reply.status, 200);
        assert.deepEqual(await reply.json(), { ok: true, status: 'stopped' });
      }
    }
  });
  assert(!stopped.some(e => e.type === 'error'));
  assert.equal(readFileSync(join(project, 'stop.txt'), 'utf8'), 'turn1');
  assert.deepEqual(await (await call('/stop', { id: 'cancel' })).json(), { ok: true, status: 'stopped' });
  assert.equal(answer(await events(await chat({ threadId: 'old' }))), '增量回答');
  for (const id of ['hang-unconfirmed', 'hang-rejected']) {
    const rows = await events(await chat({ id, text: id, threadId: 'old' }), async event => {
      if (event.text === '等待') assert.equal((await call('/stop', { id })).status, 409);
    });
    assert(rows.some(e => e.text === '等待'));
    assert.equal((await call('/stop', { id })).status, 409);
  }
  assert((await events(await chat({ id: 'crash', text: 'crash' }))).some(e => e.type === 'error'));
  assert.equal((await call('/stop', { id: 'crash' })).status, 409);
});

test('private task boards verify ownership, reject stale writes and survive a bridge restart', {
  skip: !!process.env.SKIP_LOOPBACK, timeout: 30000
}, async t => {
  const project = temp(t);
  const boardRoot = join(temp(t), 'boards');
  const codexEnv = {};
  const options = { project, boardRoot, command, pairing, edit: false, codexEnv };
  async function start(config = options) {
    const server = createBridge(config);
    const close = () => { if (server.listening) { server.close(); server.closeAllConnections(); } };
    t.after(close);
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    const url = 'http://127.0.0.1:' + server.address().port + '/threads/';
    function send(id = 'old', bytes, conditions = {}) {
      return fetch(url + id + '/board', {
        method: bytes == null ? 'GET' : 'PUT', body: bytes,
        headers: { Authorization: 'Bearer ' + pairing.token, 'Content-Type': 'application/octet-stream', ...conditions },
        signal: AbortSignal.timeout(5000)
      });
    }
    return { close, send, url };
  }
  const { send, close, url } = await start();
  const create = { 'If-None-Match': '*' };
  const bytes = Buffer.from([0, 3, 241, 255, 0, 8, 16]);
  const fail = async (response, status) => {
    assert.equal(response.status, status);
    const result = await response.json();
    assert.deepEqual(Object.keys(result), ['error']);
    assert.equal(typeof result.error, 'string');
    for (const text of [project, boardRoot, 'private RPC', pairing.token]) assert(!result.error.includes(text));
  };
  const verify = async (response, etag, content) => {
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('content-type'), 'application/octet-stream');
    assert.equal(response.headers.get('etag'), etag);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    assert.deepEqual(Buffer.from(await response.arrayBuffer()), content);
  };
  await fail(await send('old', null, { Authorization: 'Bearer wrong' }), 401);
  await fail(await send('old', bytes, { ...create, Authorization: 'Bearer wrong' }), 401);
  for (const id of ['foreign', 'temporary', 'invented', 'a%2Fb']) {
    await fail(await send(id), 404);
    await fail(await send(id, bytes, create), 404);
  }
  await fail(await send('old', bytes), 428);
  await fail(await send('old', bytes, { ...create, 'Content-Type': 'text/plain' }), 415);
  const oversized = httpRequest(url + 'old/board', {
    method: 'PUT', headers: {
      ...create, Authorization: 'Bearer ' + pairing.token,
      'Content-Type': 'application/octet-stream', 'Content-Length': 64 * 1024 * 1024 + 1
    }, signal: AbortSignal.timeout(5000)
  });
  // The size limit must reject the headers without waiting for a 64 MiB body.
  oversized.flushHeaders();
  const [rejected] = await once(oversized, 'response');
  assert.equal(rejected.statusCode, 413);
  rejected.resume();
  await once(rejected, 'end');
  oversized.destroy();
  await fail(await send('old', bytes, { 'If-Match': '*' }), 412);
  assert.equal((await send()).status, 204);
  const saved = await send('old', bytes, create);
  assert.equal(saved.status, 200);
  assert.deepEqual(await saved.json(), { ok: true });
  const tag = saved.headers.get('etag');
  assert.match(tag, /^"[^"]+"$/);
  await verify(await send(), tag, bytes);
  assert.equal((await send('busy')).status, 204);
  await fail(await send('old', Buffer.from('bad'), create), 412);
  await fail(await send('old', Buffer.from('bad'), { 'If-Match': '"other"' }), 412);
  await verify(await send(), tag, bytes);
  // Exercise a change of account while the same paired server is running.
  codexEnv.TEST_OTHER_ACCOUNT = '1';
  await fail(await send(), 404);
  await fail(await send('old', bytes, { 'If-Match': tag }), 404);
  delete codexEnv.TEST_OTHER_ACCOUNT;
  codexEnv.TEST_BROKEN_LIST = '1';
  await fail(await send(), 503);
  delete codexEnv.TEST_BROKEN_LIST;
  const peer = await start();
  const candidates = [Buffer.from('first'), Buffer.from('second')];
  const writes = await Promise.all([send, peer.send].map((request, i) =>
    request('old', candidates[i], { 'If-Match': tag })));
  assert.deepEqual(writes.map(r => r.status).sort(), [200, 412]);
  const winner = writes.findIndex(r => r.status === 200);
  const changedTag = writes[winner].headers.get('etag');
  assert.notEqual(changedTag, tag);
  close();
  peer.close();
  const restarted = await start();
  await verify(await restarted.send(), changedTag, candidates[winner]);
  await fail(await restarted.send('old', bytes, { 'If-Match': tag }), 412);
  const otherProject = await start({ ...options, project: temp(t) });
  assert.equal((await otherProject.send()).status, 204);
  const overlapping = await start({ ...options, boardRoot: join(project, 'invalid') });
  await fail(await overlapping.send('old', bytes, create), 500);
  assert.deepEqual(readdirSync(project), []);
  if (process.platform !== 'win32') {
    assert.equal(statSync(boardRoot).mode & 0o077, 0);
    for (const file of readdirSync(boardRoot)) assert.equal(statSync(join(boardRoot, file)).mode & 0o077, 0);
  }
});
