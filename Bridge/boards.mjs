import { createHash, randomUUID } from 'node:crypto';
import { closeSync, lstatSync, mkdirSync, openSync, realpathSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, isAbsolute, join, relative, resolve, sep } from 'node:path';
import { AppServer, projectThreads } from './codex.mjs';

const limit = 64 * 1024 * 1024;
class BoardError extends Error {
  constructor(status, message) { super(message); this.status = status; }
}

function storageDirectory() {
  const home = homedir();
  const base = process.platform === 'darwin' ? join(home, 'Library', 'Application Support')
    : process.platform === 'win32' ? join(home, 'AppData', 'Local') : join(home, '.local', 'share');
  return join(base, 'Zhijian', 'Boards');
}

function contains(parent, location) {
  const path = relative(parent, location);
  return !isAbsolute(path) && path !== '..' && !path.startsWith('..' + sep);
}

function checkPrivate(stat) {
  if (process.getuid && (stat.uid !== process.getuid() || (stat.mode & 0o077) !== 0)) {
    throw new BoardError(500, '工作站画布目录或文件的权限不符合要求。');
  }
}

// Resolve the closest existing ancestor before creating anything. A folder
// chosen as the project must never also become the destination for boards.
function databasePath(config, writing) {
  const project = realpathSync(config.project);
  const root = resolve(config.boardRoot ?? storageDirectory());
  let parent = root;
  while (!lstatSync(parent, { throwIfNoEntry: false })) {
    if (!writing) return null;
    if (parent === dirname(parent)) throw new BoardError(500, '无法访问工作站画布目录。');
    parent = dirname(parent);
  }
  const destination = resolve(realpathSync(parent), relative(parent, root));
  if (contains(project, destination) || contains(destination, project)) {
    throw new BoardError(500, '工作站画布目录必须与工程分开。');
  }
  if (parent !== root) mkdirSync(root, { recursive: true, mode: 0o700 });
  const folder = lstatSync(root);
  if (!folder.isDirectory() || realpathSync(root) !== destination) throw new BoardError(500, '画布目录无效。');
  checkPrivate(folder);
  const name = createHash('sha256').update(project).digest('hex') + '.sqlite3';
  const file = join(root, name);
  if (writing) {
    try { closeSync(openSync(file, 'wx', 0o600)); }
    catch (error) { if (error.code !== 'EEXIST') throw error; }
  }
  const stat = lstatSync(file, { throwIfNoEntry: false });
  if (!stat) return null;
  if (!stat.isFile() || stat.nlink !== 1) throw new BoardError(500, '画布文件无效。');
  checkPrivate(stat);
  return file;
}

async function checkOwnership(config, id) {
  let rpc, threads;
  try {
    rpc = new AppServer({ command: config.command, cwd: config.project, env: config.codexEnv });
    await rpc.initialize(5000);
    threads = await projectThreads(rpc, config.project, id, { persistentOnly: true, timeout: 7000 });
  } catch {
    throw new BoardError(503, '无法核实任务归属，请检查工作站的 Codex 登录状态。');
  } finally { rpc?.close(); }
  if (!threads.length) throw new BoardError(404, '当前工程和账号不可访问此任务。');
}

async function upload(req) {
  const match = req.headers['if-match'];
  const create = req.headers['if-none-match'];
  if (match == null && create == null) throw new BoardError(428, '保存画布需要指定版本。');
  if (create != null && (create !== '*' || match != null)) throw new BoardError(412, '画布版本条件无效。');
  if (req.headers['content-type']?.split(';')[0].trim().toLowerCase() !== 'application/octet-stream') {
    throw new BoardError(415, '画布需要使用二进制格式。');
  }
  const tooLarge = new BoardError(413, '画布文件超过 64 MiB。');
  if (Number(req.headers['content-length']) > limit) throw tooLarge;
  let size = 0;
  const chunks = [];
  for await (const chunk of req.iterator({ destroyOnReturn: false })) {
    size += chunk.length;
    if (size > limit) throw tooLarge;
    chunks.push(chunk);
  }
  return { match, bytes: Buffer.concat(chunks, size) };
}

// The conditional change is a single SQLite statement, including when two
// independent bridge processes point at the same workspace.
async function accessBoard(config, id, input) {
  const { DatabaseSync } = await import('node:sqlite').catch(() => {
    throw new BoardError(503, '工作站保存画布需要带 SQLite 的 Node.js 22.13 或更新版本。');
  });
  const path = databasePath(config, !!input);
  if (!path) return null;
  const db = new DatabaseSync(path);
  try {
    db.exec(`PRAGMA busy_timeout=3000;
      PRAGMA trusted_schema=OFF;
      PRAGMA secure_delete=ON;
      CREATE TABLE IF NOT EXISTS boards (
        thread TEXT PRIMARY KEY, etag TEXT NOT NULL, body BLOB NOT NULL
      ) WITHOUT ROWID;`);
    if (!input) return db.prepare('SELECT etag, body FROM boards WHERE thread=?').get(id);
    const etag = '"' + randomUUID() + '"';
    const result = input.match == null
      ? db.prepare('INSERT INTO boards(thread, etag, body) VALUES(?,?,?) ON CONFLICT(thread) DO NOTHING')
        .run(id, etag, input.bytes)
      : db.prepare('UPDATE boards SET etag=?, body=? WHERE thread=? AND etag=?')
        .run(etag, input.bytes, id, input.match);
    if (result.changes !== 1) throw new BoardError(412, '工作站画布版本已变化，请先获取最新画布。');
    return { etag };
  } finally { db.close(); }
}

export async function serveBoard(req, res, config, id) {
  try {
    const input = req.method === 'PUT' ? await upload(req) : null;
    // Only metadata from the project and the requested ID reach app-server.
    await checkOwnership(config, id);
    if (res.destroyed) return;
    const record = await accessBoard(config, id, input);
    if (!record) { res.writeHead(204); res.end(); return; }
    res.setHeader('ETag', record.etag);
    if (input) {
      res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
      res.end('{"ok":true}');
    } else {
      res.writeHead(200, { 'Content-Type': 'application/octet-stream', 'Content-Length': record.body.byteLength });
      res.end(record.body);
    }
  } catch (error) {
    if (res.destroyed) return;
    if (res.headersSent) { res.destroy(); return; }
    const known = error instanceof BoardError;
    res.writeHead(known ? error.status : 500, { 'Content-Type': 'application/json; charset=utf-8' });
    res.end(JSON.stringify({ error: known ? error.message : '工作站无法读写此画布。' }));
  }
}
