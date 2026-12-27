// Transport fixture. Does not execute commands, open a network connection or read user credentials.
import { createInterface } from 'node:readline';
import { appendFileSync } from 'node:fs';
import { join } from 'node:path';
import { strict as assert } from 'node:assert';

const send = value => process.stdout.write(JSON.stringify(value) + '\n');
const event = (method, params) => send({ method, params: { threadId, turnId: 'turn1', ...params } });
let threadId;
let hangMode;
let isolated = false;
const item = (text, id = 'a') => ({ id, type: 'agentMessage', text });
function complete(text) {
  event('item/agentMessage/delta', { itemId: 'a', delta: text.slice(0, 1) });
  event('item/agentMessage/delta', { itemId: 'a', delta: text.slice(1) });
  event('item/completed', { item: item(text) });
  event('turn/completed', { turn: { id: 'turn1', status: 'completed', items: [item(text)] } });
}
for await (const line of createInterface({ input: process.stdin })) {
  const { id, method, params: p, result } = JSON.parse(line);
  const reply = value => send({ id, result: value });
  if (!method && id === 100) {
    complete(result?.decision === 'accept' ? '确认一次' : '已拒绝');
    continue;
  }
  switch (method) {
    case 'initialize':
      assert.equal(p.capabilities.experimentalApi, true);
      assert(!process.env.OPENAI_API_KEY && !process.env.CANVAS_TOKEN);
      reply({ userAgent: 'test app server' });
      break;
    case 'initialized': break;
    case 'account/read':
      assert.deepEqual(p, { refreshToken: false });
      reply({
        account: { type: 'chatgpt', email: 'alex@example.invalid', planType: 'plus',
          workspaceName: 'private workspace', token: 'never forward this' },
        userId: 'private user ID', requiresOpenaiAuth: true
      });
      break;
    case 'account/rateLimits/read':
      assert.equal(p, undefined);
      reply({
        rateLimitsByLimitId: {
          codex: { limitId: 'codex', primary: { usedPercent: 12.5, windowDurationMins: 300, resetsAt: 1900000000 },
            secondary: { usedPercent: 0, windowDurationMins: 10080, resetsAt: null }, credits: { balance: 'private' } },
          review: { primary: { usedPercent: 80 } }
        },
        rateLimits: { primary: { usedPercent: 90 } }, accountId: 'private account'
      });
      break;
    case 'thread/list':
      assert.equal(p.cwd, process.cwd());
      assert.equal(p.currentAccountOnly, true);
      assert(p.sourceKinds.includes('appServer'));
      if (process.env.TEST_BROKEN_LIST) {
        send({ id, error: { code: -32603, message: 'private RPC error at ' + p.cwd } });
        break;
      }
      reply({ data: process.env.TEST_OTHER_ACCOUNT ? [] : [
        { id: 'old', name: '合法任务', ephemeral: false, cwd: p.cwd, status: { type: 'idle' } },
        { id: 'busy', preview: '运行中', ephemeral: false, cwd: p.cwd, status: { type: 'active' } },
        { id: 'temporary', ephemeral: true, cwd: p.cwd },
        { id: 'foreign', name: '其他工程', ephemeral: false, cwd: join(p.cwd, 'another') }
      ] });
      break;
    case 'thread/turns/list':
      assert.equal(p.threadId, 'old');
      assert.equal(p.itemsView, 'full');
      reply({ data: [
        { id: 'past', items: [{ type: 'userMessage', content: [{ type: 'text', text: '问题' }] }, item('回答')] }
      ] });
      break;
    case 'thread/start':
    case 'thread/resume': {
      if (method === 'thread/resume') assert.equal(p.threadId, 'old');
      threadId = p.threadId || 'new';
      isolated = !!p.isolatedDynamicTools;
      assert.equal(p.approvalsReviewer, 'user');
      assert.equal(p.approvalPolicy, isolated ? 'never' : 'untrusted');
      if (isolated) {
        assert.equal(p.sandbox, 'read-only');
        assert.equal(p.ephemeral, true);
        assert.deepEqual(p.dynamicTools, []);
        assert.deepEqual(p.environments, []);
      }
      reply({
        approvalsReviewer: 'user', approvalPolicy: p.approvalPolicy, cwd: p.cwd,
        thread: { id: threadId, cwd: p.cwd, ephemeral: isolated },
        isolatedDynamicTools: isolated && !process.env.TEST_UNSAFE,
        sandbox: { type: p.sandbox === 'workspace-write' ? 'workspaceWrite' : 'readOnly', networkAccess: false }
      });
      break;
    }
    case 'turn/start': {
      const text = p.input[0].text;
      assert.equal(p.threadId, threadId);
      reply({ turn: { id: 'turn1' } });
      event('turn/started', { turn: { id: 'turn1' } });
      event('item/agentMessage/delta', { threadId: 'foreign', itemId: 'a', delta: '不能泄漏' });
      if (text.startsWith('hang')) {
        hangMode = text;
        event('item/agentMessage/delta', { itemId: 'a', delta: '等待' });
      } else if (text === 'approval') {
        send({ id: 100, method: 'item/commandExecution/requestApproval', params: {
          threadId, turnId: 'turn1', itemId: 'c', cwd: process.cwd(), command: 'echo fixture'
        } });
      } else if (text === 'picture') {
        assert.equal(p.input[1].type, 'image');
        assert(p.input[1].url.startsWith('data:image/png;base64,'));
        complete('图已导出 [[canvas:frame.png]] [[canvas:../out.png]] [[canvas:link.png]]');
      } else if (isolated) {
        assert(text.includes('历史问题'));
        complete('仅聊天');
      } else if (text === 'crash') process.exit(1);
      else complete('增量回答');
      break;
    }
    case 'turn/interrupt':
      appendFileSync(join(process.cwd(), 'stop.txt'), p.turnId);
      if (hangMode === 'hang-rejected') {
        send({ id, error: { code: -32603, message: 'fixture refusal' } });
        break;
      }
      reply({});
      if (hangMode !== 'hang-unconfirmed') {
        setTimeout(() => event('turn/completed', { turn: { id: 'turn1', status: 'interrupted', items: [] } }), 30);
      }
      break;
    default: throw Error('Unexpected method ' + method);
  }
}
