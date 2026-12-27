import { join } from 'node:path';
import { createRequire } from 'node:module';
import zlib from 'node:zlib';

// Encode the same ASCII JSON as the Swift generator. Never use a web-based
// QR service, a data URL in a browser, or a file on the host.
const require = createRequire(import.meta.url);
function chunk(type, data) {
  const bytes = Buffer.alloc(12 + data.length);
  bytes.writeUInt32BE(data.length, 0);
  bytes.write(type, 4, 'ascii');
  data.copy(bytes, 8);
  bytes.writeUInt32BE(zlib.crc32(bytes.subarray(4, -4)), bytes.length - 4);
  return bytes;
}

export function pairingPNG(payload) {
  if (!/^[\x20-\x7e]{1,512}$/.test(payload)) throw Error('配对信息格式不正确。');
  const QRCode = require('./vendor/QRCode/index.js');
  const levels = require('./vendor/QRCode/QRErrorCorrectLevel.js');
  const code = new QRCode(0, levels.M);
  code.addData(payload);
  code.make();
  const count = code.getModuleCount();
  const scale = Math.floor(480 / (count + 8));
  const width = (count + 8) * scale;
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0);
  header.writeUInt32BE(width, 4);
  header[8] = 8; // 8-bit grayscale, no alpha
  const stride = width + 1;
  const pixels = Buffer.alloc(stride * width, 255);
  for (let y = 0; y < width; y++) {
    pixels[y * stride] = 0; // unfiltered row
    const row = Math.floor(y / scale) - 4;
    if (row < 0 || row >= count) continue;
    for (let x = 0; x < count; x++) {
      if (!code.isDark(row, x)) continue;
      const start = y * stride + 1 + (x + 4) * scale;
      pixels.fill(0, start, start + scale);
    }
  }
  return Buffer.concat([Buffer.from('89504e470d0a1a0a', 'hex'), chunk('IHDR', header),
    chunk('IDAT', zlib.deflateSync(pixels)), chunk('IEND', Buffer.alloc(0))]);
}

// Only this fixed program appears in the process arguments. The rendered QR
// arrives on stdin. A lost parent pipe closes the window just like Ctrl+C.
const showWindow = String.raw`
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$reader = [System.IO.StreamReader]::new([Console]::OpenStandardInput(), [Text.Encoding]::ASCII)
$bytes = [Convert]::FromBase64String($reader.ReadLine())
$stream = [System.IO.MemoryStream]::new($bytes)
$image = [System.Drawing.Image]::FromStream($stream)
$form = [System.Windows.Forms.Form]::new()
$form.Text = '纸间 · 工作站配对'
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.BackColor = [Drawing.Color]::White
$form.ClientSize = [Drawing.Size]::new($image.Width, ($image.Height + 48))
$picture = [Windows.Forms.PictureBox]::new()
$picture.Image = $image
$picture.Size = $image.Size
$label = [Windows.Forms.Label]::new()
$label.Text = '在纸间设置中扫描此码。请勿转发或截图。'
$label.TextAlign = 'MiddleCenter'
$label.Dock = 'Bottom'
$label.Height = 48
$form.Controls.Add($picture)
$form.Controls.Add($label)
$timer = [Windows.Forms.Timer]::new()
$timer.Interval = 300
$script:pending = $reader.ReadLineAsync()
$timer.Add_Tick({
  if ($script:pending.IsCompleted) {
    if ($script:pending.IsFaulted -or $null -eq $script:pending.Result) { $form.Close(); return }
    $form.WindowState = 'Normal'
    $form.Activate()
    $script:pending = $reader.ReadLineAsync()
  }
})
try {
  $timer.Start()
  [void]$form.ShowDialog()
} finally {
  $timer.Dispose()
  $form.Dispose()
  $image.Dispose()
  $stream.Dispose()
  $reader.Dispose()
}
`;

export function windowsWindow(direct = false) {
  const script = direct ? showWindow
    .replace('纸间 · 工作站配对', '纸间 · Codex 直连')
    .replace('在纸间设置中扫描此码。请勿转发或截图。', '仅用自己的 iPad 扫码。此码可访问完整 Codex。') : showWindow;
  return [join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
    '-NoProfile', '-NonInteractive', '-STA', '-Command', script];
}
