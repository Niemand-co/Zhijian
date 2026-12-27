import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { createHash } from 'node:crypto';
import assert from 'node:assert/strict';
const [root,arch,mode]=process.argv.slice(2);
const p='plugins/zhijian-ipad/';
const files=['.agents/plugins/marketplace.json',p+'plugin.json',p+'mcp.json',p+'skills/ipad-connection/SKILL.md',p+'bin/zhijian-ipad.exe'];
const load=filename=>readFileSync(join(root,filename));
const packageHash=createHash('sha256');
for(const item of files)packageHash.update(createHash('sha256').update(load(item)).digest());
const digest=packageHash.digest('hex');
if(mode==='digest'){console.log(digest)}
else{
 const exe=filename=>{
  const data=load(filename);
  const offset=data.readUInt32LE(0x3c);
  assert.equal(data.readUInt32LE(offset),0x4550);
  assert.equal(data.readUInt16LE(offset+4),arch==='arm64'?0xaa64:0x8664);
  assert.equal(data.readUInt16LE(offset+24+68),2,'Windows GUI subsystem expected');
  return data
 };
 assert.ok(exe('Install-Zhijian.exe').includes(Buffer.from(digest)));
 exe(files.at(-1));
 const manifest=JSON.parse(load(p+'plugin.json'));
 const mcp=JSON.parse(load(p+'mcp.json')).mcpServers.zhijian_ipad;
 assert.equal(mcp.command,'./bin/zhijian-ipad.exe');
 assert.deepEqual(mcp.args,['--mcp']);
 assert.equal(mcp.cwd,'./');
 assert.equal(manifest.name,'zhijian-ipad');
 console.log('PASS',arch,manifest.version,'Windows GUI installer, host, plugin manifest, package digest')
}
