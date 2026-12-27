import { spawn, spawnSync } from 'node:child_process';
import { randomBytes, X509Certificate } from 'node:crypto';
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { isIPv4 } from 'node:net';
import { networkInterfaces, tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { pairingPNG, windowsWindow } from './windows-qr.mjs';

export function isPrivateIP(address) {
  if (!isIPv4(address)) return false;
  const [a, b] = address.split('.').map(Number);
  return a === 10 || (a === 192 && b === 168) || (a === 172 && b >= 16 && b < 32)
    || (a === 100 && b >= 64 && b < 128);
}

export function defaultIP() {
  const entries = Object.values(networkInterfaces()).flat()
    .filter(n => n && !n.internal && isPrivateIP(n.address));
  if (!entries.length) throw Error('找不到私网 IPv4 地址，请先连接局域网。');
  return entries[0].address;
}

export function ephemeralTLS(address) {
  if (!isIPv4(address)) throw Error('自签证书需要 IPv4 地址。');
  const dir = mkdtempSync(join(tmpdir(), 'canvas-tls-'));
  const paths = process.platform === 'win32'
    ? [join(process.env.ProgramFiles || 'C:\\Program Files', 'Git', 'usr', 'bin', 'openssl.exe')]
    : ['/usr/bin/openssl'];
  const openssl = paths.find(p => existsSync(p)) || 'openssl';
  try {
    const key = join(dir, 'key.pem');
    const cert = join(dir, 'cert.pem');
    const p = spawnSync(openssl, [
      'req', '-x509', '-nodes', '-newkey', 'rsa:2048', '-sha256', '-days', '7', '-batch',
      '-subj', '/CN=iPadCanvas', '-keyout', key, '-out', cert,
      '-addext', 'subjectAltName=IP:' + address, '-addext', 'basicConstraints=critical,CA:FALSE',
      '-addext', 'keyUsage=critical,digitalSignature,keyEncipherment',
      '-addext', 'extendedKeyUsage=serverAuth'
    ], { cwd: dir, windowsHide: true, timeout: 20000 });
    if (p.status !== 0) throw Error('无法生成临时 HTTPS 证书。请安装支持 req -addext 的 OpenSSL 或提供 CANVAS_TLS_CERT 和 CANVAS_TLS_KEY。');
    return { key: readFileSync(key), cert: readFileSync(cert) };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

export function configuration(lan, env = process.env) {
  const address = env.CANVAS_BIND || (lan ? defaultIP() : '127.0.0.1');
  if (address !== '127.0.0.1' && !isPrivateIP(address)) {
    throw Error('仅允许 127.0.0.1 或指定的私网 IPv4 地址，不能监听所有网卡。');
  }
  const port = Number(env.CANVAS_PORT ?? 8787);
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw Error('端口不合法。');
  const token = env.CANVAS_TOKEN || randomBytes(24).toString('base64url');
  if (!/^[A-Za-z0-9_-]{24,128}$/.test(token)) throw Error('配对码应为 24 至 128 个随机字母、数字、横线或下划线。');
  let tls;
  if (env.CANVAS_TLS_CERT || env.CANVAS_TLS_KEY) {
    if (!env.CANVAS_TLS_CERT || !env.CANVAS_TLS_KEY) throw Error('需同时设置证书和私钥文件。');
    tls = { cert: readFileSync(env.CANVAS_TLS_CERT), key: readFileSync(env.CANVAS_TLS_KEY) };
  } else if (lan || address !== '127.0.0.1') {
    tls = ephemeralTLS(address);
  }
  const pin = tls ? new X509Certificate(tls.cert).fingerprint256.replaceAll(':', '').toLowerCase() : '';
  const url = (tls ? 'https://' : 'http://') + address + ':' + port;
  return { tls, address, port, pairing: { url, token, pin } };
}

export function pairingPayload({ type, url, token, pin, name }) {
  if (type === 'zhijian-codex-v1') {
    // Windows' embedded encoder accepts bytes. Escape non-ASCII machine names
    // as JSON so iPad decodes exactly the same Unicode string on both systems.
    return JSON.stringify({ type, url, token, pin, name })
      .replace(/[^\x20-\x7e]/g, c => '\\u' + c.charCodeAt(0).toString(16).padStart(4, '0'));
  }
  return JSON.stringify({ type: 'zhijian-pairing-v1', url, token, pin });
}

// The QR child is asynchronous so its window never blocks the HTTPS listener.
// Only the private stdin pipe carries the payload. EOF also closes an orphaned window.
export function displayQR(pairing) {
  const direct = pairing.type === 'zhijian-codex-v1';
  const title = direct ? 'Codex 直连' : '工作站配对';
  const manual = () => {
    console.log(direct ? '纸间 Codex 直连手动配对' : '纸间工作站手动配对');
    console.log('主机', pairing.url);
    console.log('配对码', pairing.token);
    if (pairing.pin) console.log('证书指纹', pairing.pin);
  };
  const windows = process.platform === 'win32';
  const fallback = () => {
    if (!direct) return manual();
    console.log('如需显示手动配对信息，请输入 M 并回车。');
  };
  const manualOnly = () => {
    if (!direct) { manual(); return () => {}; }
    if (!process.stdout.isTTY || !process.stdin.isTTY) return () => {};
    fallback();
    const input = data => { if (data.toString().trim().toLowerCase() === 'm') manual(); };
    process.stdin.on('data', input);
    process.stdin.resume();
    return () => { process.stdin.off('data', input); process.stdin.pause(); };
  };
  if ((!windows && process.platform !== 'darwin') || !process.stdout.isTTY || !process.stdin.isTTY || !pairing.pin) {
    return manualOnly();
  }
  let command, inputLine;
  try {
    const payload = pairingPayload(pairing);
    if (windows) {
      command = windowsWindow(direct);
      inputLine = pairingPNG(payload).toString('base64');
    } else {
      command = ['/usr/bin/swift', fileURLToPath(new URL('./qr.swift', import.meta.url))];
      inputLine = payload;
    }
  } catch {
    console.log('无法生成本机二维码，请手动配对。');
    return manualOnly();
  }
  let window;
  function show() {
    if (window) {
      if (window.stdin.writable) window.stdin.write('\n');
      return;
    }
    const child = spawn(command[0], command.slice(1), {
      stdio: ['pipe', 'ignore', 'ignore'], windowsHide: true
    });
    window = child;
    child.on('error', () => {}); // 'close' handles startup failure as well.
    child.stdin.on('error', () => {});
    child.stdin.write(inputLine + '\n');
    child.once('close', (code, signal) => {
      if (window !== child) return;
      window = undefined;
      if (code !== 0 && !signal) {
        console.log(windows ? '无法打开 Windows 配对窗口，可手动配对。' : '无法打开配对窗口。请检查 Xcode 或 Swift，也可手动配对。');
        fallback();
      }
      console.log(direct ? 'Codex 直连仍在运行。按回车可再次显示二维码。' : '纸间工作站仍在运行。按回车可再次显示二维码。');
    });
  }
  const input = data => data.toString().trim().toLowerCase() === 'm' ? manual() : show();
  process.stdin.on('data', input);
  process.stdin.resume();
  console.log('请在「纸间 · ' + title + '」窗口扫码。按回车重新显示，输入 M 再按回车查看手动配对信息。');
  show();
  return () => {
    process.stdin.off('data', input);
    process.stdin.pause();
    window?.stdin.end();
    window?.kill();
    window = undefined;
  };
}
