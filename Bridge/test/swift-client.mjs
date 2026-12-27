import { randomBytes, X509Certificate } from 'node:crypto';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { fileURLToPath } from 'node:url';
import { mkdtempSync, realpathSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createBridge } from '../server.mjs';
import { ephemeralTLS } from '../pairing.mjs';

const tls = ephemeralTLS('127.0.0.1');
const pairing = {
  token: randomBytes(24).toString('base64url'),
  pin: new X509Certificate(tls.cert).fingerprint256.replaceAll(':', '').toLowerCase()
};
const fixture = fileURLToPath(new URL('fake-codex.mjs', import.meta.url));
const boardRoot = mkdtempSync(join(tmpdir(),'zhijian-swift-'));
const server = createBridge({
  boardRoot,
  project: realpathSync(fileURLToPath(new URL('.', import.meta.url))),
  command: [process.execPath, fixture], tls, pairing, codexEnv: {}
});
server.listen(0, '127.0.0.1');
await once(server, 'listening');
try {
  const child = spawn('.build/check/swift-client', [], {
    stdio: ['pipe', 'inherit', 'inherit'], timeout: 30000
  });
  const done = once(child, 'exit');
  child.stdin.end(JSON.stringify({ ...pairing, url: 'https://127.0.0.1:' + server.address().port }));
  const [code] = await done;
  process.exitCode = code ?? 1;
} finally {
  server.cancelAll();
  server.closeAllConnections();
  server.close();
  rmSync(boardRoot, { recursive:true, force:true });
}
