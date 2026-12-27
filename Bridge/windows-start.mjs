import { spawnSync } from 'node:child_process';
import { realpathSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { findCodex } from './codex.mjs';

function chooseProject() {
  // Only this fixed command goes to PowerShell. The selected path returns over UTF-8 stdout.
  const shell = join(process.env.SystemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
  const result = spawnSync(shell, ['-NoProfile', '-NonInteractive', '-STA', '-Command', `
    $ErrorActionPreference = 'Stop'
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = '选择允许纸间读取的具体 Codex 项目，确认后会在私网启动工作站。'
    $dialog.ShowNewFolderButton = $false
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
      [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
      [Console]::Write($dialog.SelectedPath)
    }
  `], { encoding: 'utf8' });
  if (result.status !== 0) throw Error('无法打开文件夹选择器。请将工程文件夹拖到 Start-Zhijian.cmd 上。');
  return result.stdout;
}

export function runWindowsLauncher({
  settings = process.env, folder = process.argv[2] || settings.ZHIJIAN_FOLDER,
  pick = chooseProject, run = spawnSync, command = findCodex(settings)
} = {}) {
  const [major, minor] = process.versions.node.split('.').map(Number);
  if (major < 22 || (major === 22 && minor < 13)) throw Error('请安装 Node.js 22.13 或更高版本。');
  if (!command) throw Error('未找到 Codex CLI。请安装后运行 codex login，确认 codex --version 可用。');
  console.log('纸间工作站将以只读方式连接 Codex。请仅在可信私网使用，保持窗口开启，按 Ctrl+C 结束。');
  const chosen = folder || pick();
  if (!chosen) return 0;
  const project = realpathSync(chosen);
  if (!statSync(project).isDirectory() || dirname(project) === project ||
      relative(realpathSync(homedir()), project) === '') {
    throw Error('请选择具体项目文件夹，不能选择磁盘根目录或个人主目录。');
  }

  // Keep the parent shell untouched. Always generate a fresh pairing code and certificate.
  const env = { ...settings };
  for (const key of Object.keys(env)) {
    if (/^(ZHIJIAN_FOLDER|OPENAI_API_KEY|OPENAI_MODEL|CANVAS_(EDIT|TOKEN|TLS_CERT|TLS_KEY))$/i.test(key)) delete env[key];
  }
  env.CANVAS_EDIT = '0';
  const server = fileURLToPath(new URL('./server.mjs', import.meta.url));
  const child = run(process.execPath, [server, project, '--lan'], { env, stdio: 'inherit' });
  if (child.error) throw child.error;
  return child.status ?? 1;
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  try { process.exitCode = runWindowsLauncher(); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}
