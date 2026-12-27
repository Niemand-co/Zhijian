import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { inflateSync } from 'node:zlib';
import { pairingPayload } from '../pairing.mjs';
import { windowsWindow, pairingPNG } from '../windows-qr.mjs';

const samples = [24, 32, 128].map(length => pairingPayload({
  url: 'https://192.168.50.123:8787', token: 'fixture-token_'.repeat(10).slice(0, length),
  pin: '0123456789abcdef'.repeat(4)
}));

test('Windows QR is a local PNG with quiet margins and no secret in the process arguments', () => {
  for (const payload of samples) {
    const image = pairingPNG(payload);
    assert.equal(image.subarray(0, 8).toString('hex'), '89504e470d0a1a0a');
    assert.equal(image.readUInt32BE(16), image.readUInt32BE(20));
    const data = inflateSync(image.subarray(41, 41 + image.readUInt32BE(33)));
    const width = image.readUInt32BE(16);
    assert.equal(data.length, (width + 1) * width);
    assert(data.subarray(1, width + 1).every(value => value === 255));
    const args = windowsWindow().join(' ');
    assert(!args.includes(JSON.parse(payload).token));
    assert(!args.includes(image.toString('base64')));
  }
});

test('Apple independently decodes the Windows QR exactly, including the longest pairing', {
  skip: process.platform !== 'darwin' || !!process.env.SKIP_MAC_QR
}, () => {
  const script = fileURLToPath(new URL('./verifyPNG.swift', import.meta.url));
  const result = spawnSync('/usr/bin/swift', [
    '-module-cache-path', join(tmpdir(), 'zhijian-png-module-cache'), script
  ], { input: samples.map(p => pairingPNG(p).toString('base64')).join('\n') + '\n',
       encoding: 'utf8', timeout: 90000 });
  assert.equal(result.status, 0, result.stderr || result.error?.message);
  assert.deepEqual(result.stdout.trim().split('\n'), samples);
});
