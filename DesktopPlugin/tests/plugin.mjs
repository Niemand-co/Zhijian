// Exercise actual Codex marketplace discovery and MCP resolution in an isolated home.
// Supply a native build for this OS. No model, network listener, or personal config.
import { mkdtempSync, mkdirSync, cpSync, copyFileSync, rmSync, chmodSync } from 'node:fs';
import { resolve, join } from 'node:path';
import { spawnSync } from 'node:child_process';
import assert from 'node:assert/strict';
import { AppServer,findCodex } from '../../Bridge/codex.mjs';
const codex=findCodex();
const stage=mkdtempSync(join(resolve('.build'),'plugin-smoke-'));
const marketplace=join(stage,'纸间 Codex'), bin=join(marketplace,'plugins/zhijian-ipad/bin'), config=join(stage,'codex'), temp=join(stage,'tmp');
const env={HOME:stage,CODEX_HOME:config,TMPDIR:temp,PATH:process.env.PATH,OPENAI_BASE_URL:'http://127.0.0.1:1/v1'};
const run=(...argv)=>{
 const response=spawnSync(codex[0],[...codex.slice(1),'plugin',...argv,'--json'],{cwd:stage,env,encoding:'utf8',timeout:15000});
 if(response.status!==0)throw Error(response.stderr.slice(-560));
 return JSON.parse(response.stdout)
}
let rpc;
try {
 mkdirSync(config);mkdirSync(temp);
 cpSync(resolve(process.argv[3]??'DesktopPlugin/marketplace'),marketplace,{recursive:true});
 mkdirSync(bin,{recursive:true});
 copyFileSync(resolve(process.argv[2]),join(bin,'zhijian-ipad.exe'));
 chmodSync(join(bin,'zhijian-ipad.exe'),0o755);
 assert.equal(run('marketplace','add',marketplace).marketplaceName,'zhijian-local');
 const added=run('add','zhijian-ipad@zhijian-local');
 assert.equal(added.pluginId,'zhijian-ipad@zhijian-local');
 const plugin=run('list','-m','zhijian-local').installed[0];
 assert.ok(plugin.enabled&&plugin.installed);
 console.log('PASS installed and enabled',added.pluginId,added.version)
 rpc=new AppServer({command:codex,cwd:stage,env});
 await rpc.initialize();
 const summary=await rpc.call('plugin/read',{marketplacePath:join(marketplace,'.agents/plugins/marketplace.json'),pluginName:'zhijian-ipad'});
 const detail=summary.plugin??summary;
 assert.equal(detail.summary?.interface?.displayName,'纸间 · 连接 iPad');
 assert.deepEqual(detail.mcpServers,['zhijian_ipad']);
 assert.ok(detail.skills.some(s=>s.name.includes('ipad-connection')));
 const read=await rpc.call('mcpServerStatus/list',{});
 const server=read.data.find(s=>s.name.includes('zhijian'));
 assert.ok(server);
 assert.equal(server.toolsError,null);
 assert.deepEqual(Object.keys(server.tools).sort(),['connection_status','open_panel','stop_connection']);
 console.log('PASS Codex discovered all three MCP controls via installed manifest');
 const {thread}=await rpc.call('thread/start',{cwd:stage,ephemeral:true,sandbox:'read-only',approvalPolicy:'never'});
 const result=await rpc.call('mcpServer/tool/call',{threadId:thread.id,server:server.name,tool:'connection_status',arguments:{}});
 assert.match(result.content[0].text,/Windows 本地会话/);
 console.log('PASS Codex invoked status, non-Windows host declined without opening a listener');
 rpc.close();rpc=null;
 run('remove','zhijian-ipad@zhijian-local');
 assert.equal(run('list','-m','zhijian-local').installed.length,0);
 console.log('PASS uninstall')
}finally{
 rpc?.close();
 await new Promise(r=>setTimeout(r,250));
 rmSync(stage,{recursive:true,force:true,maxRetries:4})
}
