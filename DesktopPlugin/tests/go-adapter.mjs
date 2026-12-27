// Staged in place of the Node bridge. Both Codex instances inherit the same
// isolated process environments as the upstream Swift integration tests.
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { fileURLToPath } from 'node:url'

export async function startDirect({address, port, command, cwd, env}) {
  if (address !== '127.0.0.1' || port !== 0 || command?.length !== 1) {
    throw Error('Requires loopback and an absolute native Codex executable')
  }
  const transport = fileURLToPath(new URL('../transport', import.meta.url))
  const useRelay = process.env.ZH_RELAY_TEST === '1'
  const isolated = {...env, ZH_RELAY_TEST: useRelay ? '1' : '0'}
  const host = spawn(transport, command, {cwd, env:isolated, stdio:['pipe','ignore','ignore','pipe']})
  const done = once(host,'close')
  const close = async () => {
    host.stdin.end()
    const [code] = await done
    if (code !== 0) throw Error('Go test transport exited with code ' + code)
  }
  try {
    let raw = ''
    for await (const chunk of host.stdio[3].setEncoding('utf8')) raw += chunk
    const pairing = JSON.parse(raw)
    const expected = useRelay ? 'zhijian-relay-v1' : 'zhijian-codex-v1'
    if (pairing.type !== expected || !/^wss:\/\/127\.0\.0\.1:\d+$/.test(pairing.url) ||
        pairing.deviceProof != null || useRelay !== !!(pairing.admission && pairing.relayID)) {
      throw Error()
    }
    return {pairing, close}
  } catch {
    await close()
    throw Error('Invalid loopback test pairing')
  }
}
