import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, realpathSync, rmSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { join, parse } from 'node:path';
import { fileURLToPath } from 'node:url';
import { runWindowsLauncher } from '../windows-start.mjs';

// Never invoke the system picker, actual Codex or a real network listener.
const options = { settings: {}, command: ['codex.exe'], run: assert.fail, pick: assert.fail };

test('pass a Unicode project directly to Node and always pair in read-only mode', t => {
  const folder = realpathSync(mkdtempSync(join(tmpdir(), '纸间 项目 (A & B)! ')));
  t.after(() => rmSync(folder, { recursive: true, force: true }));
  const settings = {
    CANVAS_EDIT: '1', canvas_token: 'fixture', CANVAS_TLS_CERT: 'fixture',
    CANVAS_TLS_KEY: 'fixture', OPENAI_API_KEY: 'fixture', CANVAS_PORT: '8790'
  };
  function run(executable, args, opts) {
    assert.equal(executable, process.execPath);
    assert.deepEqual(args, [fileURLToPath(new URL('../server.mjs', import.meta.url)), folder, '--lan']);
    assert.deepEqual(opts, { env: { CANVAS_EDIT: '0', CANVAS_PORT: '8790' }, stdio: 'inherit' });
    return { status: 7 };
  }
  assert.equal(runWindowsLauncher({ ...options, settings, folder, run }), 7);
  assert.equal(runWindowsLauncher({ ...options, settings, folder: '', pick: () => folder, run }), 7);
  assert.equal(settings.CANVAS_EDIT, '1');
});

test('cancel without launching and reject invalid folders or missing CLI', () => {
  assert.equal(runWindowsLauncher({ ...options, folder: '', pick: () => '' }), 0);
  for (const folder of [homedir(), parse(homedir()).root, fileURLToPath(import.meta.url)]) {
    assert.throws(() => runWindowsLauncher({ ...options, folder }), /具体项目文件夹/);
  }
  assert.throws(() => runWindowsLauncher({ ...options, command: null }), /Codex CLI/);
});
