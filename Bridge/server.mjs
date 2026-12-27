import { timingSafeEqual } from 'node:crypto';
import { once } from 'node:events';
import { realpathSync, statSync } from 'node:fs';
import { createServer as httpServer } from 'node:http';
import { createServer as httpsServer } from 'node:https';
import { basename, dirname, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { AppServer, findCodex, projectThreads, readCodexAccount, readMessages, runCodex } from './codex.mjs';
import { configuration, displayQR } from './pairing.mjs';
import { serveBoard } from './boards.mjs';

const idPattern = /^[a-zA-Z0-9_-]{1,128}$/;
const maxRequest = 18 * 1024 * 1024;
const maxImageBytes = 12 * 1024 * 1024;

function requireField(condition, message, status = 400) {
  if (!condition) throw Object.assign(Error(message), { status });
}
function authorized(req, token) {
  const expected = Buffer.from('Bearer ' + token);
  const actual = Buffer.from(req.headers.authorization || '');
  return actual.length === expected.length && timingSafeEqual(expected, actual);
}
async function readBody(req) {
  requireField(req.headers['content-type']?.split(';')[0].toLowerCase() === 'application/json', '需要 JSON 请求。', 415);
  requireField(!(Number(req.headers['content-length']) > maxRequest), '请求过大。', 413);
  let size = 0;
  const chunks = [];
  for await (const chunk of req.iterator({ destroyOnReturn: false })) {
    size += chunk.length;
    requireField(size <= maxRequest, '请求过大。', 413);
    chunks.push(chunk);
  }
  let body;
  try { body = JSON.parse(Buffer.concat(chunks).toString('utf8')); }
  catch { throw Object.assign(Error('JSON 无效。'), { status: 400 }); }
  requireField(typeof body?.id === 'string' && idPattern.test(body.id), '请求 ID 无效。');
  return body;
}

export function validateChat({ id, threadId, mode, text, images = [], history = [] }) {
  requireField(['codex', 'chat', 'api'].includes(mode), '未知聊天模式。');
  requireField(threadId == null || (mode === 'codex' && typeof threadId === 'string' && idPattern.test(threadId)), '任务编号无效。');
  requireField(typeof text === 'string' && text.length <= 65536, '消息格式或长度不支持。');
  requireField(Array.isArray(images) && images.length <= 6 && (text.trim() || images.length), '请输入消息或选择至多 6 张图。');
  let bytes = 0;
  for (const url of images) {
    requireField(typeof url === 'string' && /^data:image\/(?:png|jpeg|webp);base64,[A-Za-z0-9+/]+={0,2}$/.test(url), '图片不是有效的 PNG、JPEG 或 WebP Data URL。');
    bytes += Buffer.byteLength(url.slice(url.indexOf(',') + 1), 'base64');
    requireField(bytes <= maxImageBytes, '图片总量不能超过 12 MiB。', 413);
  }
  requireField(Array.isArray(history) && history.length <= 256, '最多接受最近 256 条历史消息。');
  const prior = history.map(m => {
    requireField(m && ['user', 'assistant'].includes(m.role) && typeof m.text === 'string', '历史消息格式无效。');
    return { role: m.role, text: m.text };
  });
  requireField(prior.reduce((n, m) => n + m.text.length, 0) <= 250000, '历史内容过长，请另开新对话。');
  return { id, threadId, mode, text, images, history: prior };
}

export async function runResponses(config, req, { send, signal }) {
  const content = [];
  if (req.text) content.push({ type: 'input_text', text: req.text });
  for (const image_url of req.images) content.push({ type: 'input_image', image_url });
  const input = req.history.map(({ role, text }) => ({ role, content: text }));
  input.push({ role: 'user', content });
  const response = await (config.fetch ?? fetch)('https://api.openai.com/v1/responses', {
    method: 'POST', signal, redirect: 'error',
    headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + config.apiKey },
    body: JSON.stringify({ model: config.model || 'gpt-5.4-mini', stream: true, store: false, input })
  });
  if (!response.ok || !response.body) {
    await response.body?.cancel();
    throw Error('Responses API 返回 HTTP ' + response.status + '，请在主机检查模型、额度和 API 配置。');
  }
  let buffer = '';
  for await (const text of response.body.pipeThrough(new TextDecoderStream())) {
    buffer += text;
    const events = buffer.split(/\r?\n\r?\n/);
    buffer = events.pop();
    for (const event of events) {
      const data = event.split(/\r?\n/).filter(l => l.startsWith('data:')).map(l => l.slice(5).trimStart()).join('\n');
      if (!data || data === '[DONE]') continue;
      const item = JSON.parse(data);
      if (['response.output_text.delta', 'response.refusal.delta'].includes(item.type)) send({ type: 'delta', text: item.delta });
      if (item.type === 'response.completed') return;
      if (['error', 'response.failed', 'response.incomplete'].includes(item.type)) {
        throw Error('Responses API 未能完成本次回复 · ' + item.type);
      }
    }
  }
  throw Error('Responses API 意外断开。');
}

function json(res, code, data) {
  res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(data));
}

export function createBridge(config) {
  const { pairing, project, command, tls } = config;
  if (!pairing?.token || pairing.token.length < 24) throw Error('需要安全的配对码。');
  const active = new Map();
  const completed = new Map();
  function remember(id, status) {
    completed.set(id, status);
    if (completed.size > 500) completed.delete(completed.keys().next().value);
  }
  const reservedThreads = new Set();
  let readers = 0;
  const server = tls ? httpsServer({ ...tls, minVersion: 'TLSv1.2' }) : httpServer();
  server.on('request', async (req, res) => {
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    const { url, method } = req;
    try {
      requireField(!req.headers.origin, '只接受原生客户端。', 403);
      requireField(authorized(req, pairing.token), '配对码无效或主机已重启。', 401);
      if (method === 'GET' && url === '/health') {
        return json(res, 200, { ok: true, project: basename(project), api: !!config.apiKey, codex: !!command, edit: !!config.edit });
      }
      const board = /^\/threads\/([a-zA-Z0-9_-]{1,128})\/board$/.exec(url);
      if (board && (method === 'GET' || method === 'PUT')) {
        requireField(readers < 4, '画布请求过于频繁，请稍后重试。', 429);
        readers++;
        try { return await serveBoard(req, res, config, board[1]); }
        finally { readers--; }
      }
      const match = /^\/threads(?:\/([a-zA-Z0-9_-]{1,128}))?$/.exec(url);
      const account = url === '/account';
      if (method === 'GET' && (match || account)) {
        requireField(readers < 4, '读取任务过于频繁。', 429);
        if (account && !command) return json(res, 200, { auth: 'none', windows: [] });
        let rpc;
        readers++;
        try {
          rpc = new AppServer({ command, cwd: project, env: config.codexEnv });
          await rpc.initialize(account ? 4000 : undefined);
          if (account) return json(res, 200, await readCodexAccount(rpc));
          if (match[1]) return json(res, 200, { messages: await readMessages(rpc, project, match[1]) });
          const threads = await projectThreads(rpc, project);
          for (const t of threads) if (reservedThreads.has(t.id)) t.active = true;
          return json(res, 200, { threads });
        } catch (error) {
          if (account) return json(res, 200, { auth: 'unknown', windows: [] });
          throw error;
        } finally { readers--; rpc?.close(); }
      }
      requireField(method === 'POST' && ['/stop', '/approve', '/chat'].includes(url), '无此接口。', 404);
      const body = await readBody(req);
      const current = active.get(body.id);
      if (url === '/stop') {
        let status = completed.get(body.id);
        if (current) {
          let timeout;
          try {
            status = await Promise.race([
              current.cancel(),
              new Promise(resolve => { timeout = setTimeout(() => resolve('unknown'), 5000); })
            ]);
          } finally { clearTimeout(timeout); }
        }
        // A stop can arrive before the larger /chat upload. Block that late request.
        if (!status) remember(body.id, 'missing');
        requireField(status && status !== 'missing', '找不到本轮请求，无法确认停止状态。', 404);
        requireField(status !== 'unknown', '已请求停止，未确认远端是否停止。请检查任务状态。', 409);
        return json(res, 200, { ok: true, status });
      }
      if (url === '/approve') {
        requireField(typeof body.allow === 'boolean' && typeof body.approvalId === 'string', '审批格式无效。');
        requireField(current?.approve?.(body.approvalId, body.allow), '审批已失效。', 409);
        return json(res, 200, { ok: true });
      }
      if (res.destroyed) return;
      const request = validateChat(body);
      requireField(!current && !completed.has(request.id), '本轮已提交，请勿重复发送。', 409);
      requireField(active.size < 4, '同时进行的请求过多。', 429);
      requireField(!request.threadId || !reservedThreads.has(request.threadId), '此任务正在运行。', 409);
      if (request.mode === 'api') requireField(config.apiKey, '主机没有启用付费 API。', 503);
      else requireField(command, '主机没有找到 Codex。', 503);

      const controller = new AbortController();
      const finished = Promise.withResolvers();
      const { signal } = controller;
      let threadId = request.threadId;
      if (threadId) reservedThreads.add(threadId);
      const session = {
        signal,
        cancel() { controller.abort(); return finished.promise; },
        send(event) {
          if (signal.aborted || res.destroyed || res.writableEnded) return;
          if (event.type === 'thread') { threadId = event.threadId; reservedThreads.add(threadId); }
          if (res.writableLength > maxRequest) { session.cancel(); return; }
          const ready = res.write(JSON.stringify(event) + '\n');
          if (!ready && event.type === 'image') {
            const deadline = AbortSignal.any([signal, AbortSignal.timeout(60000)]);
            return once(res, 'drain', { signal: deadline }).catch(() => {
              if (!signal.aborted) { session.cancel(); res.destroy(); }
            });
          }
        }
      };
      active.set(request.id, session);
      res.once('close', () => { if (!res.writableEnded) session.cancel(); });
      res.writeHead(200, { 'Content-Type': 'application/x-ndjson; charset=utf-8', 'X-Accel-Buffering': 'no' });
      session.send({ type: 'status', text: request.mode === 'api' ? '连接 Responses API' : '连接 Codex' });
      const heartbeat = setInterval(() => { if (!res.destroyed && !res.writableEnded) res.write('\n'); }, 15000);
      try {
        if (request.mode === 'api') {
          await runResponses(config, request, session);
          session.stopStatus = 'completed';
        } else await runCodex(config, request, session);
      } catch (error) {
        session.stopStatus ??= 'unknown';
        if (!signal.aborted) session.send({ type: 'error', text: error.message });
      } finally {
        clearInterval(heartbeat);
        active.delete(request.id);
        if (threadId) reservedThreads.delete(threadId);
        const status = session.stopStatus ?? (signal.aborted ? 'unknown' : 'completed');
        remember(request.id, status);
        finished.resolve(status);
        if (!res.destroyed && !res.writableEnded) res.end('{"type":"done"}\n');
      }
    } catch (error) {
      if (!res.headersSent && !res.destroyed) json(res, error.status || 502, { error: error.message });
      else res.destroy();
    }
  });
  server.cancelAll = () => { for (const s of active.values()) s.cancel(); };
  return server;
}

function main() {
  const args = process.argv.slice(2);
  const projects = args.filter(s => !s.startsWith('--'));
  if (projects.length !== 1 || args.some(a => a.startsWith('--') && a !== '--lan')) {
    throw Error('用法为 node Bridge/server.mjs <项目路径> [--lan]。');
  }
  const project = realpathSync(resolve(projects[0]));
  if (dirname(project) === project || !statSync(project).isDirectory()) throw Error('请选择具体项目目录。');
  const options = configuration(args.includes('--lan'));
  const { address, port, pairing } = options;
  const config = {
    ...options, command: findCodex(), project, edit: process.env.CANVAS_EDIT === '1',
    apiKey: process.env.OPENAI_API_KEY, model: process.env.OPENAI_MODEL
  };
  if (!config.command && !config.apiKey) throw Error('请先安装并登录 Codex，或显式配置主机 API。');
  const server = createBridge(config);
  let closePairing;
  server.on('error', e => { console.error('主机服务出错', e.code || e.message); process.exitCode = 1; });
  server.listen(port, address, () => {
    console.log('纸间工作站', pairing.url);
    console.log('项目', project, config.edit ? '可编辑' : '只读');
    console.log('仅向自己的 iPad 展示配对信息。按 Ctrl+C 停止服务。');
    closePairing = displayQR(pairing);
  });
  const shutdown = () => {
    closePairing?.();
    server.cancelAll();
    server.close();
    server.closeAllConnections();
  };
  process.once('SIGINT', shutdown);
  process.once('SIGTERM', shutdown);
  process.once('SIGHUP', shutdown);
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  try { main(); } catch (error) { console.error(error.message); process.exitCode = 1; }
}
