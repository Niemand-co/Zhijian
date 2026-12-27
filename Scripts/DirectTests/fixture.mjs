// Two actual Codex WSS instances with fresh homes and a loopback-only model.
import { spawn } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { once } from 'node:events'
import { createServer } from 'node:http'
import { realpathSync, mkdtempSync, mkdirSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { AppServer, findCodex } from '../../Bridge/codex.mjs'
import { startDirect } from '../../Bridge/direct.mjs'

const sandbox = realpathSync(mkdtempSync(join(tmpdir(),'zhijian-direct-test-')))
const sessions = []
let count = 0
const model = createServer(async (req, res) => {
  if (req.method !== 'POST' || !req.url.endsWith('/responses')) { res.writeHead(404); res.end(); return }
  const chunks = []
  for await (const chunk of req) chunks.push(chunk)
  const prompt = JSON.stringify(JSON.parse(Buffer.concat(chunks).toString('utf8')).input.findLast(i => i.role === 'user'))
  res.writeHead(200, {'Content-Type':'text/event-stream'})
  const emit = (type, data) => res.write('event: ' + type + '\ndata: ' + JSON.stringify({type,...data}) + '\n\n')
  const id = 'resp_' + ++count
  const item = { id:'item_' + count, type:'message', role:'assistant', content:[] }
  emit('response.created',{response:{id}})
  if (prompt?.includes('stop-test-turn')) return  // wait for turn/interrupt
  emit('response.output_item.added',{output_index:0,item})
  emit('response.output_text.delta',{output_index:0,content_index:0,item_id:item.id,delta:'模拟回复'})
  if (prompt?.includes('stop-test-delta')) return  // wait for turn/interrupt after streaming begins
  item.content = [{type:'output_text',text:'模拟回复',annotations:[]}]
  emit('response.output_item.done',{output_index:0,item})
  emit('response.completed',{response:{id,status:'completed',output:[item]}})
  res.end()
})
try {
  model.listen(0,'127.0.0.1')
  await once(model,'listening')
  const baseURL = 'http://127.0.0.1:' + model.address().port + '/v1'
  for (const name of ['first','second']) {
    const base = join(sandbox,name)
    const cwd = join(base,'第一个目录'), other = join(base,'second root')
    mkdirSync(cwd,{recursive:true})
    mkdirSync(other)
    writeFileSync(join(base,'config.toml'),[
      'model_provider = "fixture"', 'model = "local-test"', 'web_search = "disabled"',
      '[model_providers.fixture]', 'name = "Fixture"', 'base_url = "' + baseURL + '"',
      'wire_api = "responses"', 'supports_websockets = false', 'requires_openai_auth = false',
      'request_max_retries = 0', 'stream_max_retries = 0'
    ].join('\n'))
    const env = {HOME:base,CODEX_HOME:base,TMPDIR:base,PATH:process.env.PATH,OPENAI_BASE_URL:baseURL}
    const command = findCodex()
    const rpc = new AppServer({command,cwd,env})
    try {
      await rpc.initialize()
      for (const title of name === 'first' ? ['纸间 A','B'] : ['Other']) {
        await rpc.call('project/create',{name:title,roots:[{path:cwd},{path:other}],idempotencyKey:randomUUID()})
      }
    } finally { rpc.close() }
    sessions.push(await startDirect({address:'127.0.0.1',port:0,name,command,cwd,env}))
  }
  const client = spawn(process.argv[2],[],{stdio:['pipe','inherit','inherit'],timeout:60000})
  const done = once(client,'exit')
  client.stdin.end(JSON.stringify(sessions.map(s=>s.pairing)))
  const [code] = await done
  process.exitCode = code ?? 1
} finally {
  sessions.forEach(s=>s.close())
  model.closeAllConnections()
  model.close()
  // App Server may still be releasing thread-writer locks on shutdown.
  rmSync(sandbox,{recursive:true,force:true,maxRetries:5,retryDelay:100})
}
