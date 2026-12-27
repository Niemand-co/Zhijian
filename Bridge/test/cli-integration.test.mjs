import { test } from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { createServer } from 'node:http';
import { mkdtempSync, mkdirSync, rmSync, writeFileSync, realpathSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { AppServer, findCodex, runCodex, readMessages, projectThreads } from '../codex.mjs';

test('real CLI against a local HTTP fixture, no account or external model', {
  skip: !process.env.TEST_REAL_CLI || !!process.env.SKIP_LOOPBACK, timeout: 40000
}, async t => {
  const base = realpathSync(mkdtempSync(join(tmpdir(), 'ipad-fake-provider-')));
  const project = join(base, 'workspace');
  mkdirSync(project);
  const bodies = [];
  const provider = createServer(async (req, res) => {
    if (req.method !== 'POST' || !req.url.endsWith('/responses')) { res.writeHead(404); res.end(); return; }
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    bodies.push(JSON.parse(Buffer.concat(chunks).toString()));
    res.writeHead(200, { 'Content-Type': 'text/event-stream' });
    const emit = (type, data) => res.write('event: ' + type + '\ndata: ' + JSON.stringify({ type, ...data }) + '\n\n');
    const id = 'resp_' + bodies.length;
    const item = { id: 'msg_' + bodies.length, type: 'message', role: 'assistant', content: [] };
    emit('response.created', { response: { id } });
    emit('response.output_item.added', { output_index: 0, item });
    emit('response.output_text.delta', { output_index: 0, item_id: item.id, content_index: 0, delta: '模拟回复' });
    item.content = [{ type: 'output_text', text: '模拟回复', annotations: [] }];
    emit('response.output_item.done', { output_index: 0, item });
    emit('response.completed', { response: { id, output: [item], status: 'completed' } });
    res.end();
  });
  t.after(() => {
    provider.close();
    provider.closeAllConnections();
    rmSync(base, { recursive: true, force: true });
  });
  provider.listen(0, '127.0.0.1');
  await once(provider, 'listening');
  const baseURL = 'http://127.0.0.1:' + provider.address().port + '/v1';
  writeFileSync(join(base, 'config.toml'), [
    'model_provider = "fixture"', 'model = "local-test"', 'model_auto_compact_token_limit = 32000',
    'web_search = "disabled"', '[model_providers.fixture]', 'name = "LocalFixture"',
    'base_url = "' + baseURL + '"', 'wire_api = "responses"', 'supports_websockets = false',
    'requires_openai_auth = false', 'request_max_retries = 0', 'stream_max_retries = 0'
  ].join('\n'));
  const codexEnv = { HOME: base, CODEX_HOME: base, PATH: process.env.PATH, TMPDIR: base, OPENAI_BASE_URL: baseURL };
  const command = findCodex();
  const config = { project, command, codexEnv, edit: false };
  const run = async (mode, threadId) => {
    const rows = [];
    await runCodex(config, { mode, threadId, text: '本地测试', images: [], history: [] },
      { send: e => rows.push(e), signal: AbortSignal.timeout(12000) });
    assert.equal(rows.filter(e => e.type === 'delta').map(e => e.text).join(''), '模拟回复');
    return rows.find(e => e.type === 'thread')?.threadId;
  };
  assert.equal(await run('chat'), undefined);
  assert.equal(bodies.length, 1);
  assert.deepEqual(bodies[0].tools ?? [], []);
  const id = await run('codex');
  assert(id);
  const rpc = new AppServer({ command, cwd: project, env: codexEnv });
  try {
    await rpc.initialize();
    assert.equal((await projectThreads(rpc, project))[0]?.id, id);
    assert.equal((await readMessages(rpc, project, id)).at(-1).text, '模拟回复');
  } finally { rpc.close(); }
  assert.equal(await run('codex', id), id);
  assert.equal(bodies.length, 3);
});
