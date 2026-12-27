import { spawn, spawnSync } from 'node:child_process';
import { createHash, randomBytes, X509Certificate } from 'node:crypto';
import { request } from 'node:http';
import { connect } from 'node:net';
import { createServer } from 'node:tls';
import { hostname, tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { createInterface } from 'node:readline/promises';
import { findCodex } from './codex.mjs';
import { defaultIP, displayQR, ephemeralTLS, isPrivateIP } from './pairing.mjs';

export function privateAddress(value = defaultIP()) {
  if (!isPrivateIP(value)) throw Error('请指定本机的私网 IPv4 地址。');
  return value;
}

// Use the actual Codex WebSocket listener. Boot with port 0 so no other
// process can race a probe-and-release port choice. Discard CLI diagnostics.
function launch(command, token, cwd, env) {
  const digest = createHash('sha256').update(token).digest('hex');
  const childEnv = { ...env };
  for (const key of Object.keys(childEnv)) {
    if (/^(CANVAS_|OPENAI_API_KEY$|CODEX_API_KEY$|CODEX_ACCESS_TOKEN$)/i.test(key)) delete childEnv[key];
  }
  const proc = spawn(command[0], [...command.slice(1), 'app-server',
    '--listen', 'ws://127.0.0.1:0', '--ws-auth', 'capability-token', '--ws-token-sha256', digest
  ], { env: childEnv, windowsHide: true, cwd, stdio: ['ignore', 'ignore', 'pipe'] });
  return proc;
}

function waitForListener(proc) {
  return new Promise((resolve, reject) => {
    let last = '';
    const fail = () => {
      cleanup();
      reject(Error('Codex 未启用带认证的 WebSocket。请检查 CLI 安装和版本。'));
    };
    const timer = setTimeout(fail, 15000);
    const read = data => {
      last = (last + data).slice(-8192);
      const port = Number(/listening on:\s*ws:\/\/127\.0\.0\.1:(\d+)\s/.exec(last)?.[1]);
      if (port >= 1 && port <= 65535) { cleanup(); resolve(port); }
    };
    function cleanup() {
      clearTimeout(timer);
      proc.off('error', fail);
      proc.off('exit', fail);
      proc.stderr.off('data', read);
      proc.stderr.resume();
    }
    proc.once('error', fail);
    proc.once('exit', fail);
    proc.stderr.setEncoding('utf8').on('data', read);
  });
}

// Fail closed if the installed version starts without enforcing authentication.
// No user data, token or project information is used for this negative check.
function checkAuth(port) {
  return new Promise((resolve, reject) => {
    const unavailable = () => reject(Error('未能确认 Codex 的配对保护，已停止启动。'));
    const req = request({
      host: '127.0.0.1', port, agent: false, timeout: 4000,
      headers: { Connection: 'Upgrade', Upgrade: 'websocket',
        'Sec-WebSocket-Version': 13, 'Sec-WebSocket-Key': randomBytes(16).toString('base64') }
    });
    req.on('response', response => {
      response.resume();
      if (response.statusCode === 401) resolve();
      else unavailable();
    });
    req.on('upgrade', (_, socket) => { socket.destroy(); unavailable(); });
    req.on('error', unavailable);
    req.on('timeout', () => req.destroy(Error('timeout')));
    req.end();
  });
}

function stopChild(proc) {
  if (!proc.pid || proc.exitCode !== null || proc.signalCode !== null) return;
  if (process.platform === 'win32') {
    // npm installations can launch codex.exe underneath their node entrypoint.
    const taskkill = join(process.env.SystemRoot, 'System32', 'taskkill.exe');
    const result = spawnSync(taskkill, ['/PID', String(proc.pid), '/T', '/F'],
      { windowsHide: true, timeout: 3000, stdio: 'ignore' });
    if (result.status === 0) return;
  }
  proc.kill();
  const force = setTimeout(() => {
    if (proc.exitCode === null && proc.signalCode === null) proc.kill('SIGKILL');
  }, 3000);
  force.unref();
  proc.once('exit', () => clearTimeout(force));
}

export async function startDirect({
  address, port = 8788, name = hostname(), command = findCodex(),
  cwd = tmpdir(), env = process.env, signal, onExit
}) {
  if (!command) throw Error('找不到 Codex CLI。请安装并用自己的账号登录后重新打开。');
  if (address !== '127.0.0.1') privateAddress(address);
  if (!address || !Number.isInteger(port) || port < 0 || port > 65535) throw Error('直连地址或端口无效。');
  const tls = ephemeralTLS(address);
  const pin = new X509Certificate(tls.cert).fingerprint256.replaceAll(':', '').toLowerCase();
  const token = randomBytes(32).toString('base64url');
  signal?.throwIfAborted();
  const proc = launch(command, token, cwd, env);
  let server, stopped = false;
  const sockets = new Set();
  function close() {
    if (stopped) return;
    stopped = true;
    signal?.removeEventListener('abort', close);
    server?.close();
    for (const socket of sockets) socket.destroy();
    stopChild(proc);
    onExit?.();
  }
  function track(socket) {
    sockets.add(socket);
    socket.once('close', () => sockets.delete(socket));
    socket.on('error', () => socket.destroy());
  }
  signal?.addEventListener('abort', close, { once: true });
  proc.on('error', close);
  proc.once('exit', close);
  try {
    const localPort = await waitForListener(proc);
    await checkAuth(localPort);
    if (stopped) throw Error('Codex 已停止。');
    // Terminate TLS and copy bytes. Codex handles WebSocket negotiation, bearer
    // authentication, RPC, project visibility, history and all permissions.
    server = createServer({ ...tls, minVersion: 'TLSv1.2', handshakeTimeout: 10000 }, client => {
      if (stopped) return client.destroy();
      const upstream = connect(localPort, '127.0.0.1');
      track(upstream);
      client.once('close', () => upstream.destroy());
      upstream.once('close', () => client.destroy());
      client.on('error', () => upstream.destroy());
      client.pipe(upstream).pipe(client);
    });
    server.maxConnections = 32;
    server.on('connection', track);
    await new Promise((resolve, reject) => {
      server.once('error', reject);
      server.once('close', () => reject(Error('连接已关闭。')));
      server.listen(port, address, () => {
        server.off('error', reject);
        server.on('error', close);
        resolve();
      });
    });
    if (stopped) throw Error('连接已关闭。');
    // Bound the escaped payload to the maximum size of the bundled encoder.
    const safeName = name.replace(/[\x00-\x1f\x7f]/g, '').trim().slice(0, 40).toWellFormed();
    const pairing = { type: 'zhijian-codex-v1', url: 'wss://' + address + ':' + server.address().port,
      token, pin, name: safeName || address };
    return { pairing, close };
  } catch (error) {
    close();
    throw error;
  }
}

async function main() {
  if (process.argv.length !== 2 || !process.stdin.isTTY || !process.stdout.isTTY) {
    throw Error('请直接在本机终端打开 Codex 直连并确认。');
  }
  const command = findCodex();
  if (!command) throw Error('请先安装 Codex CLI，执行 codex login，并确认 codex --version 可用。');
  const address = privateAddress(process.env.CANVAS_BIND);
  console.log('纸间 · Codex 直连    ' + address + ':8788');
  console.log('配对后可使用此用户的完整 Codex App Server，查看项目、对话，发起任务并消耗额度。');
  console.log('权限包括本机工具和可能的文件修改。只在自己信任的私网使用，请勿转发二维码。');
  console.log('本次启用持续到进程结束。按 Ctrl+C 关闭，重新启动后需要重新配对。');
  const rl = createInterface({ input: process.stdin, output: process.stdout });
  let response;
  try {
    response = await rl.question('输入 YES 并回车启用，直接回车取消。 ');
  } finally { rl.close(); }
  if (response.trim() !== 'YES') return;
  const shutdown = new AbortController();
  let hide;
  const stop = () => shutdown.abort();
  for (const event of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.once(event, stop);
  process.stdin.once('end', stop);
  const session = await startDirect({
    address, command, signal: shutdown.signal,
    onExit() {
      hide?.();
      if (!shutdown.signal.aborted) {
        console.error('Codex 或加密连接已停止，请检查终端并重新启动。');
        process.exitCode = 1;
      }
    }
  });
  try {
    console.log('电脑', session.pairing.name);
    console.log('直连', session.pairing.url);
    console.log('证书 SHA-256', session.pairing.pin);
    hide = displayQR(session.pairing);
  } catch (error) {
    session.close();
    throw error;
  }
}

if (process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url) {
  main().catch(error => { console.error(error.message); process.exitCode = 1; });
}
