// Simulator-only data. No real Codex process, credentials, files, or outbound calls.
import { createHash, randomBytes, X509Certificate } from 'node:crypto';
import { once } from 'node:events';
import { createServer as httpServer } from 'node:http';
import { createServer as httpsServer } from 'node:https';
import { ephemeralTLS } from '../../Bridge/pairing.mjs';

const address = '127.0.0.1';
const servers = [], clients = new Set(), fixtures = [];
const time = 1798000000;
const paged = data => ({ data, nextCursor: null });
const entries = [
  ['Mac Studio', ['设计白板', '产品手册']],
  ['Windows PC', ['游戏原型', '地图编辑器']]
];

function responder(index, names) {
  const root = index === 0 ? '/Users/fixture' : 'C:\\Users\\fixture';
  const separator = index === 0 ? '/' : '\\';
  const projects = names.map((name, i) => ({
    id: '01a2b705-1d68-79d3-b3db-32dfdc17473' + i, name,
    roots: [{path: root + separator + name}], metadata: {},
    createdAt: time, updatedAt: time, recencyAt: time
  }));
  // Repeat both IDs on each device to exercise machine-specific routing.
  const threads = projects.map((p, i) => {
    const id = '01a2b705-1d68-79d3-b3db-32dfdc17474' + i;
    return {
      id, sessionId: id, projectId: p.id, cwd: p.roots[0].path,
      name: p.name + '测试任务', preview: p.name + '测试任务', source: 'appServer',
      status: {type:'idle'}, canAcceptDirectInput: true, ephemeral: false,
      historyMode:'legacy', path: null, modelProvider:'openai', model: null,
      createdAt: time, updatedAt: time, recencyAt: time, cliVersion:'0.180.0',
      environments:null, extra:null, forkedFromId:null, attachedToThreadId:null,
      parentThreadId:null, section:null, sectionEnteredAt:null, reasoningEffort:null,
      originator:null, threadSource:null, agentNickname:null, agentRole:null,
      gitInfo:null, daybreakEnabled:null, daybreakProgramPropagationEnrolled:null, turns:[]
    };
  });
  const turn = thread => ({
    id:'fixture-turn', clientTurnId:null, rootTurnId:null, status:'completed', error:null,
    startedAt:time, completedAt:time+1, durationMs:1000, itemsView:'summary',
    items:[
      { type:'userMessage', id:'user-1', clientId:null, content:[{type:'text',text:'查看项目',text_elements:[]}] },
      { type:'agentMessage', id:'agent-1', text: projects.find(p=>p.id===thread.projectId).name+'历史内容',
        moderation:null, phase:'final_answer', memoryCitation:null, delivery:null, questions:null }
    ]
  });
  const limits = {
    limitId:'codex', limitName:null, normalModelSlug:null, primary:{usedPercent:20,windowDurationMins:300,resetsAt:time+18000},
    secondary:null, credits:null, individualLimit:null, spendControlReached:null, planType:'plus', rateLimitReachedType:null
  };
  return ({method, params}) => {
    const p = params ?? {};
    const thread = threads.find(t=>t.id===p.threadId);
    switch (method) {
      case 'initialize': return {
        userAgent:'zhijian-fixture/1.0', codexHome:root+separator+'.codex',
        platformFamily:index ? 'windows' : 'unix', platformOs:index ? 'windows' : 'macos'
      };
      case 'account/read': return {
        account:{type:'chatgpt', email:'fixture'+index+'@example.invalid', planType:'plus', workspaceName:null},
        userId:null, requiresOpenaiAuth:true, workspaceRouting:null
      };
      case 'account/rateLimits/read': return {
        ordinaryUsageAllowed:true,rateLimits:limits,rateLimitsByLimitId:{codex:limits},
        rateLimitResetCredits:null,accountId:null,rateLimitUpsell:null
      };
      case 'project/list': return paged(p.cursor ? [] : projects);
      case 'project/read': {
        const project=projects.find(project=>project.id===p.projectId);
        return project && {project};
      }
      case 'thread/list': return paged(p.cursor || p.archived ? [] : threads.filter(t =>
        (p.projectId===undefined || p.projectId===t.projectId) &&
        (p.cwd==null || [p.cwd].flat().includes(t.cwd)) &&
        (!p.includedThreadIds || p.includedThreadIds.includes(t.id))));
      case 'thread/read': return thread && {thread:{...thread,turns:p.includeTurns ? [turn(thread)] : []}, readState:null};
      case 'thread/turns/list': return thread && {
        ...paged(p.cursor ? [] : [{...turn(thread),metadata:null}]),backwardsCursor:null
      };
    }
  };
}

function send(socket,opcode,data) {
  const header=Buffer.alloc(data.length<126 ? 2 : 4);
  header[0]=0x80|opcode;
  if(header.length===2) header[1]=data.length;
  else { header[1]=126; header.writeUInt16BE(data.length,2); }
  socket.write(Buffer.concat([header,data]));
}

// Small loopback WebSocket fixture. Accept masked, bounded UTF-8 JSON frames.
function serveSocket(socket,head,respond) {
  clients.add(socket);
  socket.on('close',()=>clients.delete(socket));
  socket.on('error',()=>socket.destroy());
  let bytes=Buffer.alloc(0), parts=[];
  const read = chunk => {
    bytes=Buffer.concat([bytes,chunk]);
    while(bytes.length>=2) {
      const fin=bytes[0]&128, opcode=bytes[0]&15;
      if(!(bytes[1]&128) || (bytes[0]&112)) return socket.destroy();
      let n=bytes[1]&127, start=2;
      if(n===127) return socket.destroy();
      if(n===126) {
        if(bytes.length<4) return;
        n=bytes.readUInt16BE(2); start=4;
      }
      if(bytes.length<start+4+n) return;
      const mask=bytes.subarray(start,start+4);
      const frame=bytes.subarray(start+4,start+4+n);
      bytes=bytes.subarray(start+4+n);
      for(let i=0;i<frame.length;i++) frame[i]^=mask[i%4];
      if(opcode===8) { send(socket,8,frame); return socket.end(); }
      if(opcode===9) { send(socket,10,frame); continue; }
      if(opcode===10) continue;
      if(![0,1,2].includes(opcode) || parts.length>10) return socket.destroy();
      parts.push(frame);
      if(!fin) continue;
      try {
        const req=JSON.parse(Buffer.concat(parts).toString());
        parts=[];
        if(req.id==null) continue;
        const result=respond(req);
        const reply=result ? {id:req.id,result} : {id:req.id,error:{code:-32601,message:'Read-only fixture: method or item unavailable'}};
        send(socket,1,Buffer.from(JSON.stringify(reply)));
      } catch {return socket.destroy();}
    }
  };
  socket.on('data',read);
  if(head.length) read(head);
}

async function listen(server,port) {
  servers.push(server);
  server.listen(port,address);
  await once(server,'listening');
}
function stop() {
  for(const c of clients) c.destroy();
  for(const s of servers) {s.close();s.closeAllConnections();}
}
process.once('SIGTERM',stop);
process.once('SIGINT',stop);

try {
  for(const [index,[name,names]] of entries.entries()) {
    const port=18781+index, tls=ephemeralTLS(address), token=randomBytes(32).toString('base64url');
    const pin=new X509Certificate(tls.cert).fingerprint256.replaceAll(':','').toLowerCase();
    const respond=responder(index,names);
    const server=httpsServer(tls,(_req,res)=>{res.writeHead(404); res.end();});
    server.on('upgrade',(req,socket,head)=>{
      const key=req.headers['sec-websocket-key'];
      if(!key || req.headers.authorization!=='Bearer '+token) return socket.end('HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n');
      const accept=createHash('sha1').update(key+'258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
      socket.write('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: '+accept+'\r\n\r\n');
      serveSocket(socket,head,respond);
    });
    await listen(server,port);
    fixtures.push({url:'wss://'+address+':'+port,pin,token,name});
  }
  const discovery=httpServer((req,res)=>{
    if(req.method!=='GET'||req.url!=='/fixtures'||req.headers.host!==address+':18780'||req.headers.origin) {
      res.writeHead(404); res.end(); return;
    }
    res.writeHead(200,{'Content-Type':'application/json','Cache-Control':'no-store'});
    res.end(JSON.stringify(fixtures));
  });
  await listen(discovery,18780);
  console.log('ready');
} catch(err) {stop();throw err;}
