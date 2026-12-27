// Isolated desktop protocol probe. Never opens an authorization URL, performs
// inference online, reads a real board, or starts a remote control service.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { once } from 'node:events'
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { AppServer, findCodex } from '../../Bridge/codex.mjs'

const command = findCodex()
assert.ok(command, 'Codex CLI required')
const work = mkdtempSync(join(tmpdir(), 'zhijian-codex-probe-'))
const home = join(work, 'codex')
const blocked = 'http://127.0.0.1:1'
const env = {
  HOME: work, CODEX_HOME: home, TMPDIR: work, PATH: process.env.PATH,
  HTTP_PROXY: blocked, HTTPS_PROXY: blocked, ALL_PROXY: blocked,
  OPENAI_BASE_URL: blocked + '/v1', NO_PROXY: 'localhost,127.0.0.1'
}

function methods(experimental) {
  const path = join(work, experimental ? 'full' : 'default')
  execFileSync(command[0], [...command.slice(1), 'app-server', 'generate-json-schema',
    '--out', path, ...(experimental ? ['--experimental'] : [])], {cwd: work, env, timeout: 15000})
  const schema = JSON.parse(readFileSync(join(path, 'ClientRequest.json'), 'utf8'))
  return schema.oneOf.map(entry => entry.properties.method.enum[0])
}

async function checkLogin(rpc) {
  const signedOut = async () => (await rpc.call('account/read', {refreshToken: false})).account === null
  assert.ok(await signedOut())
  const login = await rpc.call('account/login/start', {type: 'chatgpt'})
  const url = new URL(login.authUrl)
  const callback = new URL(url.searchParams.get('redirect_uri'))
  assert.equal((await rpc.call('account/login/cancel', {loginId: login.loginId})).status, 'canceled')
  assert.ok(url.protocol === 'https:' && ['localhost', '127.0.0.1'].includes(callback.hostname))
  assert.ok(await signedOut())
  console.log('PASS ChatGPT login started, local callback detected, canceled, still signed out')
}

// Use a scripted Responses stream in place of a model. Only the two named
// tools exist on the client side. A draft is never treated as an applied edit.
const selection = {revision: 7, text: 'iPad storyboard'}
const draft = {revision: 7, text: 'iPad storyboard — v2'}
const actions = ['read_selection', 'propose_note']
const dynamicTools = [{type: 'namespace', name: 'board', description: 'Selected objects only',
  tools: actions.map((name, i) => ({type: 'function', name, description: name,
    inputSchema: {type: 'object', additionalProperties: false,
      properties: i ? {revision: {type: 'integer'}, text: {type: 'string'}} : {},
      required: i ? ['revision', 'text'] : []}}))}]

let requests = 0, proposal
let mockError
const mock = createServer((req, res) => {
  reply(req, res).catch(error => {
    mockError ??= error
    res.writeHead(400).end()
  })
})
async function reply(req, res) {
  if (req.method !== 'POST' || req.url !== '/v1/responses') return res.writeHead(404).end()
  let body = ''
  req.setEncoding('utf8')
  for await (const chunk of req) body += chunk
  const {input, tools} = JSON.parse(body)
  const step = requests++
  assert.ok(step < 3)
  const boardTools = tools.find(t => t.name === 'board' && t.type === 'namespace')
  assert.deepEqual(boardTools.tools.map(t => t.name).sort(), [...actions].sort())
  if (step > 0) {
    const last = input.find(x => x.type === 'function_call_output' && x.call_id === 'call_' + (step - 1))
    assert.ok(last && JSON.stringify(last.output).includes(step === 1 ? selection.text : 'preview_pending'))
  }
  const item = step < 2
    ? {type: 'function_call', id: 'fc_' + step, call_id: 'call_' + step, namespace: 'board',
       name: actions[step], arguments: JSON.stringify(step ? draft : {})}
    : {type: 'message', id: 'msg_2', role: 'assistant', content: [{type: 'output_text', text: 'Preview ready'}]}
  const response = {id: 'resp_' + step, object: 'response', status: 'completed', output: [item]}
  res.writeHead(200, {'Content-Type': 'text/event-stream'})
  for (const event of [
    {type: 'response.created', response: {...response, status: 'in_progress', output: []}},
    {type: 'response.output_item.added', output_index: 0, item},
    {type: 'response.output_item.done', output_index: 0, item},
    {type: 'response.completed', response}
  ]) res.write('event: ' + event.type + '\ndata: ' + JSON.stringify(event) + '\n\n')
  res.end()
}

async function checkBoard(rpc) {
  const {thread, modelProvider} = await rpc.call('thread/start', {
    environments: [], selectedCapabilityRoots: [], sandbox: 'read-only', approvalPolicy: 'never', ephemeral: true,
    baseInstructions: 'Assist the user with their board selection.',
    developerInstructions: 'Read only the selection. Suggest edits for preview only.',
    modelProvider: 'fixture', model: 'gpt-5.4', dynamicTools
  })
  assert.equal(modelProvider, 'fixture')
  const calls = []
  const done = new Promise((resolve, reject) => {
    rpc.onFailure = reject
    rpc.onRequest = ({id, method, params: p}) => {
      if (method !== 'item/tool/call' || p.threadId !== thread.id || p.namespace !== 'board') return false
      assert.equal(p.tool, actions[calls.length])
      calls.push(p.tool)
      if (p.tool === 'propose_note') {
        assert.deepEqual(p.arguments, draft)
        proposal = p.arguments
      }
      const text = proposal ? 'preview_pending' : JSON.stringify(selection)
      rpc.write({id, result: {success: true, contentItems: [{type: 'inputText', text}]}})
      return true
    }
    rpc.onEvent = ({method, params}) => {
      if (method === 'turn/completed' && params.threadId === thread.id) resolve(params.turn)
    }
  })
  const timeout = setTimeout(() => rpc.fail(Error('Board turn timed out')), 15000)
  try {
    const [started, completed] = await Promise.all([
      rpc.call('turn/start', {threadId: thread.id, input: [{type: 'text', text: 'Suggest a note for the selection.'}]}),
      done
    ])
    if (mockError) throw mockError
    assert.equal(completed.id, started.turn.id)
    assert.equal(completed.status, 'completed', completed.error?.message)
    assert.deepEqual(calls, actions)
    assert.ok(completed.items.some(item => item.type === 'agentMessage' && item.text === 'Preview ready'))
    assert.deepEqual(proposal, draft)
    assert.equal(requests, 3)
    console.log('PASS real App Server, mock inference, board.read_selection → board.propose_note → preview pending')
  } finally { clearTimeout(timeout) }
}

let rpc
try {
  mkdirSync(home, {mode: 0o700})
  const standard = methods(false), full = methods(true)
  console.log('ClientRequest JSON schema methods (default / with experimental)', standard.length, full.length)
  console.log('Remote control methods (inspection only)', full.filter(m => m.startsWith('remoteControl/')))
  mock.listen(0, '127.0.0.1')
  await once(mock, 'listening')
  writeFileSync(join(home, 'config.toml'), `
cli_auth_credentials_store = "file"
[analytics]
enabled = false
[model_providers.fixture]
name = "Local scripted Responses"
base_url = "http://127.0.0.1:${mock.address().port}/v1"
wire_api = "responses"
requires_openai_auth = false
supports_websockets = false
`)
  rpc = new AppServer({command, cwd: work, env})
  await rpc.initialize()
  await checkLogin(rpc)
  for (const method of ['project/list', 'thread/list']) {
    assert.deepEqual((await rpc.call(method, {limit: 5})).data, [])
  }
  console.log('PASS project/list and thread/list on the fresh local instance (both empty)')
  await checkBoard(rpc)
} finally {
  if (rpc && rpc.child.exitCode === null && !rpc.child.signalCode) {
    const stopped = once(rpc.child, 'close')
    rpc.close()
    await stopped
  }
  mock.close()
  mock.closeAllConnections()
  rmSync(work, {recursive: true, force: true, maxRetries: 3})
}
