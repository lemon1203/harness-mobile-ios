#!/usr/bin/env node
// bark-bridge 自测（绝不真发 Bark）：随机端口 mock Bark + 临时配置/临时端口启动 bark-bridge.mjs，
// 核对转发字段、响应码、鉴权、在线跳过、去重、Bark 失败/超时、超大 body、环境变量覆盖与启动失败。
// 运行：node tools/bark-bridge/test-bridge.mjs
import http from 'node:http';
import net from 'node:net';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import assert from 'node:assert/strict';

const BRIDGE_PATH = path.join(path.dirname(fileURLToPath(import.meta.url)), 'bark-bridge.mjs');
const PUSH_PATH = '/p/2eca4a79c023be23b50de52ebd01dcfc/push/send';
// 假值，只存在于临时配置与内存里；测试断言它们从不出现在 /health、日志或错误输出中。
const FAKE_BARK_KEY = '{{API_KEY_9qm4hd7c}}';
const FAKE_SEND_KEY = '{{API_KEY_wk8tn2xe}}';
const TEST_INSTANCE = 'test-instance';
const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'bark-bridge-test-'));
let configSeq = 0;

const delay = (ms) => new Promise((resolve) => { setTimeout(resolve, ms); });

// ---------------------------------------------------------------------------
// mock Bark：记录每次 POST /push 的 JSON；按 barkPlan 队列返回（默认 {code:200}）。
// ---------------------------------------------------------------------------
const barkCalls = [];
const barkPlan = [];
const hangingResponses = new Set();
const barkServer = http.createServer((req, res) => {
  const chunks = [];
  req.on('data', (chunk) => chunks.push(chunk));
  req.on('end', () => {
    const raw = Buffer.concat(chunks).toString('utf8');
    let json = null;
    try { json = JSON.parse(raw); } catch { /* 保留 raw */ }
    barkCalls.push({ method: req.method, url: req.url, headers: req.headers, raw, json });
    const plan = barkPlan.length > 0 ? barkPlan.shift() : {};
    if (plan.hang) {
      // 不回包，等 bridge 自己超时；清理阶段统一销毁，避免挂住测试进程。
      hangingResponses.add(res);
      res.on('close', () => hangingResponses.delete(res));
      return;
    }
    const respond = () => {
      if (res.writableEnded || res.destroyed) return;
      const status = plan.status === undefined ? 200 : plan.status;
      const body = plan.body === undefined ? { code: 200, message: 'success' } : plan.body;
      const text = typeof body === 'string' ? body : JSON.stringify(body);
      res.writeHead(status, { 'content-type': 'application/json' });
      res.end(text);
    };
    if (plan.delayMs) setTimeout(respond, plan.delayMs);
    else respond();
  });
});

// ---------------------------------------------------------------------------
// 进程 / 请求工具
// ---------------------------------------------------------------------------
function baseEnv() {
  const env = { ...process.env };
  for (const name of ['BARK_KEY', 'BARK_SEND_KEY', 'BARK_PORT', 'BARK_BRIDGE_CONFIG']) delete env[name];
  return env;
}

/** 起一个 bridge 子进程；config / rawConfig 写到临时配置文件，config 为 undefined 且 rawConfig 为 null 时文件不存在。 */
function startBridge({ config, rawConfig = null, env = {}, configPath = null } = {}) {
  const seq = ++configSeq;
  const file = configPath || path.join(tmpDir, `config-${seq}.json`);
  if (rawConfig !== null) fs.writeFileSync(file, rawConfig, 'utf8');
  else if (config !== undefined) fs.writeFileSync(file, JSON.stringify(config), 'utf8');
  // 注意：Windows 沙箱下 spawn 的管道 stdio（默认 'pipe'）会 EPERM，这里改用临时文件 fd 收 stdout/stderr，
  // 既能拿到日志又不用命名管道。bridge 用 fs.writeSync(1/2) 同步写，父进程随读随见。
  const outFile = path.join(tmpDir, `stdout-${seq}.log`);
  const errFile = path.join(tmpDir, `stderr-${seq}.log`);
  const outFd = fs.openSync(outFile, 'a');
  const errFd = fs.openSync(errFile, 'a');
  let child;
  try {
    child = spawn(process.execPath, [BRIDGE_PATH], {
      env: { ...baseEnv(), BARK_BRIDGE_CONFIG: file, ...env },
      stdio: ['ignore', outFd, errFd],
      windowsHide: true,
    });
  } finally {
    fs.closeSync(outFd);
    fs.closeSync(errFd);
  }
  const read = (target) => {
    try { return fs.readFileSync(target, 'utf8'); } catch { return ''; }
  };
  const state = { child, file, exit: null, closed: null };
  Object.defineProperty(state, 'stdout', { get: () => read(outFile), enumerable: true });
  Object.defineProperty(state, 'stderr', { get: () => read(errFile), enumerable: true });
  state.closed = new Promise((resolve) => {
    child.on('close', (code, signal) => {
      state.exit = { code, signal };
      resolve(state.exit);
    });
    child.on('error', (error) => {
      state.exit = { code: -1, signal: null, error: String(error && error.message ? error.message : error) };
      resolve(state.exit);
    });
  });
  return state;
}

async function waitForListening(state, timeoutMs = 8000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const match = /listening url=(http:\/\/127\.0\.0\.1:\d+)/.exec(state.stdout);
    if (match) return match[1];
    if (state.exit) throw new Error(`bridge 提前退出 code=${state.exit.code}: ${state.stderr.trim()}`);
    await delay(20);
  }
  throw new Error(`bridge 未在 ${timeoutMs}ms 内监听: stdout=${state.stdout.trim()} stderr=${state.stderr.trim()}`);
}

async function waitForText(state, needle, timeoutMs = 3000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (state.stdout.includes(needle)) return;
    if (state.exit) break;
    await delay(20);
  }
  if (!state.stdout.includes(needle)) throw new Error(`等待日志「${needle}」超时；stdout=${state.stdout.trim()}`);
}

async function waitForExit(state, timeoutMs = 5000) {
  const result = await Promise.race([state.closed, delay(timeoutMs).then(() => 'timeout')]);
  if (result === 'timeout') {
    try { state.child.kill(); } catch { /* 已退出 */ }
    throw new Error(`bridge 未在 ${timeoutMs}ms 内退出`);
  }
  return result;
}

async function stopBridge(state) {
  if (!state || state.exit) return;
  try { state.child.kill(); } catch { /* 已退出 */ }
  const result = await Promise.race([state.closed, delay(3000).then(() => 'timeout')]);
  if (result === 'timeout') {
    try { state.child.kill('SIGKILL'); } catch { /* 已退出 */ }
    await Promise.race([state.closed, delay(1000)]);
  }
}

async function request(baseUrl, reqPath, { method = 'GET', headers = {}, body } = {}) {
  const init = { method, headers: { ...headers } };
  if (body !== undefined) init.body = typeof body === 'string' ? body : JSON.stringify(body);
  const response = await fetch(`${baseUrl}${reqPath}`, init);
  const text = await response.text();
  let json = null;
  try { json = JSON.parse(text); } catch { /* 非 JSON 响应 */ }
  return { status: response.status, text, json };
}

function pushHeaders(token = FAKE_SEND_KEY, instance = TEST_INSTANCE) {
  return { 'content-type': 'application/json', authorization: `Bearer ${token}`, 'x-dsh-instance': instance };
}

async function push(baseUrl, payload, { token = FAKE_SEND_KEY, instance = TEST_INSTANCE } = {}) {
  return request(baseUrl, PUSH_PATH, { method: 'POST', headers: pushHeaders(token, instance), body: payload });
}

/** 不带 content-length 的 chunked POST（覆盖读 body 时按累计字节超限的分支）。 */
function chunkedPost(baseUrl, reqPath, headers, chunks) {
  return new Promise((resolve, reject) => {
    const target = new URL(baseUrl);
    const req = http.request({
      hostname: target.hostname,
      port: target.port,
      path: reqPath,
      method: 'POST',
      headers: { ...headers, 'transfer-encoding': 'chunked' },
    }, (res) => {
      const parts = [];
      res.on('data', (chunk) => parts.push(chunk));
      res.on('end', () => resolve({ status: res.statusCode, text: Buffer.concat(parts).toString('utf8') }));
    });
    req.on('error', reject);
    for (const chunk of chunks) req.write(chunk);
    req.end();
  });
}

function portFree(port) {
  return new Promise((resolve) => {
    const probe = net.createServer();
    probe.once('error', () => resolve(false));
    probe.listen(port, '127.0.0.1', () => probe.close(() => resolve(true)));
  });
}

// ---------------------------------------------------------------------------
// 迷你测试框架（不用 node --test，避免 Windows 沙箱 spawn 限制）
// ---------------------------------------------------------------------------
let passed = 0;
let failed = 0;
let skipped = 0;
const failures = [];

async function test(name, fn) {
  barkCalls.length = 0;
  barkPlan.length = 0;
  try {
    await fn();
    passed += 1;
    console.log(`ok ${passed + failed} - ${name}`);
  } catch (error) {
    failed += 1;
    failures.push({ name, message: String(error && error.stack ? error.stack : error) });
    console.log(`not ok ${passed + failed} - ${name}`);
    console.log(`  ${String(error && error.message ? error.message : error).split('\n').join('\n  ')}`);
  }
}

let mainBridge = null;
const extraBridges = [];
let exitCode = 0;

try {
  await new Promise((resolve, reject) => {
    barkServer.once('error', reject);
    barkServer.listen(0, '127.0.0.1', resolve);
  });
  const barkBase = `http://127.0.0.1:${barkServer.address().port}`;

  mainBridge = startBridge({
    config: {
      barkKey: FAKE_BARK_KEY,
      sendKey: FAKE_SEND_KEY,
      port: 0,
      instanceId: TEST_INSTANCE,
      barkApiBase: barkBase,
      barkTimeoutMs: 500,
      dedupeTtlMs: 60000,
    },
  });
  const baseUrl = await waitForListening(mainBridge);

  await test('GET /health → 200 {ok:true, configured:true}，不泄露任何 key', async () => {
    const res = await request(baseUrl, '/health');
    assert.equal(res.status, 200);
    assert.equal(res.json.ok, true);
    assert.equal(res.json.configured, true);
    assert.equal(typeof res.json.uptime, 'number');
    assert.ok(Array.isArray(res.json.recent));
    assert.ok(!res.text.includes(FAKE_BARK_KEY), 'health 不应包含 barkKey');
    assert.ok(!res.text.includes(FAKE_SEND_KEY), 'health 不应包含 sendKey');
    assert.equal(barkCalls.length, 0);
  });

  await test('其它路径 404；GET /health 只读（POST /health → 405）；GET 推送路径 → 405', async () => {
    const notFound = await request(baseUrl, '/nope');
    assert.equal(notFound.status, 404);
    assert.equal(notFound.json.error, 'not_found');
    const healthPost = await request(baseUrl, '/health', { method: 'POST', headers: { 'content-type': 'application/json' }, body: '{}' });
    assert.equal(healthPost.status, 405);
    const pushGet = await request(baseUrl, PUSH_PATH, { method: 'GET' });
    assert.equal(pushGet.status, 405);
    assert.equal(barkCalls.length, 0);
  });

  await test('缺失 / 错误 / 非 Bearer 令牌 → 401 {ok:false}，且不转发 Bark、不回显令牌', async () => {
    const missing = await request(baseUrl, PUSH_PATH, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ kind: 'completed' }) });
    assert.equal(missing.status, 401);
    assert.equal(missing.json.ok, false);
    assert.ok(!missing.text.includes(FAKE_SEND_KEY));
    const wrong = await push(baseUrl, { kind: 'completed', sessionId: 'auth-wrong', eventId: 'auth-wrong-1' }, { token: '{{API_KEY_1m2n3o4p}}' });
    assert.equal(wrong.status, 401);
    const prefix = await push(baseUrl, { kind: 'completed', sessionId: 'auth-prefix', eventId: 'auth-prefix-1' }, { token: `${FAKE_SEND_KEY}x` });
    assert.equal(prefix.status, 401);
    const basic = await request(baseUrl, PUSH_PATH, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Basic ${FAKE_SEND_KEY}` }, body: JSON.stringify({ kind: 'completed' }) });
    assert.equal(basic.status, 401);
    assert.equal(barkCalls.length, 0);
  });

  await test('completed 转发：Bark 字段 device_key/title/body/group/url 正确，插件得 200 {ok:true}', async () => {
    const res = await push(baseUrl, {
      title: '修复登录问题',
      body: '已经改好了，等你确认。',
      sessionId: 'session-completed-0001',
      workspaceId: 'ws-1',
      kind: 'completed',
      eventId: 'session-completed-0001:turn:1:completed',
      endedAt: 1767225600000,
    });
    assert.equal(res.status, 200);
    assert.deepEqual(res.json, { ok: true });
    assert.equal(barkCalls.length, 1);
    const call = barkCalls[0];
    assert.equal(call.method, 'POST');
    assert.equal(call.url, '/push');
    assert.ok(String(call.headers['content-type']).startsWith('application/json'));
    assert.deepEqual(call.json, {
      device_key: FAKE_BARK_KEY,
      title: '修复登录问题',
      body: '已经改好了，等你确认。',
      group: 'Harness Mobile',
      url: 'harnessmobile://session?id=session-completed-0001',
    });
    assert.equal(call.json.sound, undefined, '不传 sound，用 Bark 默认铃声');
    assert.equal(call.json.level, undefined, '不传 level，用 Bark 默认 active 级别');
    assert.ok(!call.raw.includes(FAKE_SEND_KEY), 'Bark 请求不应带插件 sendKey');
    assert.ok(!call.raw.includes('eventId'), 'eventId 只用于去重，不转发给 Bark');
  });

  await test('failed 无 sessionId、空 title/body → 回退「Harness Mobile」/「任务失败」，不带 url', async () => {
    const res = await push(baseUrl, { title: '   ', body: '', kind: 'failed', eventId: 'fallback-failed-1' });
    assert.equal(res.status, 200);
    assert.equal(barkCalls.length, 1);
    assert.deepEqual(barkCalls[0].json, {
      device_key: FAKE_BARK_KEY,
      title: 'Harness Mobile',
      body: '任务失败',
      group: 'Harness Mobile',
    });
  });

  await test('pending 审批卡转发 + sessionId 深链编码；空 body 回退「需要你的处理」', async () => {
    const res = await push(baseUrl, {
      title: '发布前确认',
      body: '工具 bash 请求越权执行',
      sessionId: 'sess/pending 01&x=1',
      kind: 'pending',
      category: 'dsh.approval',
      eventId: 'sess/pending 01&x=1:card:rpc-9:ap-9',
      interaction: {
        kind: 'approval', rpcId: 'rpc-9', approvalId: 'ap-9', sessionId: 'sess/pending 01&x=1',
        summary: '工具 bash 请求越权执行', answerable: false,
      },
    });
    assert.equal(res.status, 200);
    assert.equal(barkCalls.length, 1);
    const forwarded = barkCalls[0].json;
    assert.equal(forwarded.title, '发布前确认');
    assert.equal(forwarded.body, '工具 bash 请求越权执行');
    assert.equal(forwarded.group, 'Harness Mobile');
    assert.equal(forwarded.device_key, FAKE_BARK_KEY);
    assert.equal(forwarded.url, 'harnessmobile://session?id=sess%2Fpending%2001%26x%3D1');

    const res2 = await push(baseUrl, { kind: 'pending', eventId: 'pending-empty-body-1' });
    assert.equal(res2.status, 200);
    assert.equal(barkCalls.length, 2);
    assert.equal(barkCalls[1].json.title, 'Harness Mobile');
    assert.equal(barkCalls[1].json.body, '需要你的处理');
    assert.equal(barkCalls[1].json.url, undefined);
  });

  await test('未知 kind 空 body → 回退「有新通知」；有 body 时原样转发', async () => {
    const res = await push(baseUrl, { kind: 'custom', title: '自定义', eventId: 'unknown-kind-1' });
    assert.equal(res.status, 200);
    assert.equal(barkCalls.length, 1);
    assert.equal(barkCalls[0].json.body, '有新通知');
    assert.equal(barkCalls[0].json.title, '自定义');
  });

  await test('sessionId 含孤立代理项 → 仍转发 Bark，只是不带 url（不 500）', async () => {
    const res = await push(baseUrl, {
      kind: 'completed', title: '坏 id', body: 'z', sessionId: 'bad-\uD800', eventId: 'bad-surrogate-1',
    });
    assert.equal(res.status, 200);
    assert.deepEqual(res.json, { ok: true });
    assert.equal(barkCalls.length, 1);
    assert.ok(!('url' in barkCalls[0].json), '非法 sessionId 不应带深链 url');
  });

  await test('excludeDeviceIds 非空默认仍转发 Bark（避免挂起/锁屏/非当前会话漏通知）；空数组同样转发', async () => {
    const forwarded = await push(baseUrl, {
      kind: 'completed', title: '在线', body: 'x', sessionId: 'online-1',
      eventId: 'online-1:turn:1:completed', excludeDeviceIds: ['device-1'],
    });
    assert.equal(forwarded.status, 200);
    assert.deepEqual(forwarded.json, { ok: true });
    assert.equal(barkCalls.length, 1, '默认应请求 Bark（excludeDeviceIds 非空不等于前台能弹本地通知）');

    const forwardedEmpty = await push(baseUrl, {
      kind: 'completed', title: '空名单', body: 'y', sessionId: 'online-2',
      eventId: 'online-2:turn:1:completed', excludeDeviceIds: [],
    });
    assert.equal(forwardedEmpty.status, 200);
    assert.deepEqual(forwardedEmpty.json, { ok: true });
    assert.equal(barkCalls.length, 2);
    assert.equal(barkCalls[1].json.body, 'y');
  });

  await test('可选 skipWhenOnline=true：excludeDeviceIds 非空才跳过（200 skipped:"online"），空数组照发', async () => {
    const skipBridge = startBridge({
      config: {
        barkKey: FAKE_BARK_KEY, sendKey: FAKE_SEND_KEY, port: 0, instanceId: TEST_INSTANCE,
        barkApiBase: barkBase, dedupeTtlMs: 0, skipWhenOnline: true,
      },
    });
    extraBridges.push(skipBridge);
    const skipBase = await waitForListening(skipBridge);
    try {
      const res = await push(skipBase, {
        kind: 'completed', title: '在线', body: 'x', sessionId: 'skip-1',
        eventId: 'skip-1:turn:1:completed', excludeDeviceIds: ['device-1'],
      });
      assert.equal(res.status, 200);
      assert.deepEqual(res.json, { ok: true, skipped: 'online' });
      assert.equal(barkCalls.length, 0, '显式开启 skipWhenOnline 时，在线名单非空应跳过');
      assert.ok(skipBridge.stdout.includes('result=skipped-online'));

      const res2 = await push(skipBase, {
        kind: 'completed', title: '空名单', body: 'y', sessionId: 'skip-2',
        eventId: 'skip-2:turn:1:completed', excludeDeviceIds: [],
      });
      assert.equal(res2.status, 200);
      assert.deepEqual(res2.json, { ok: true });
      assert.equal(barkCalls.length, 1);
    } finally {
      await stopBridge(skipBridge);
    }
  });

  await test('同一 eventId 顺序重试 → 第二次 200 {ok:true, deduped:true}，只发一次 Bark', async () => {
    const payload = { kind: 'completed', title: '去重', body: '同一条', sessionId: 'dedupe-1', eventId: 'dedupe-1:turn:1:completed' };
    const first = await push(baseUrl, payload);
    assert.equal(first.status, 200);
    assert.deepEqual(first.json, { ok: true });
    const second = await push(baseUrl, payload);
    assert.equal(second.status, 200);
    assert.deepEqual(second.json, { ok: true, deduped: true });
    assert.equal(barkCalls.length, 1);
  });

  await test('同会话连续两轮（eventId 不同）内容完全相同也各自转发，不误合并', async () => {
    const base = { kind: 'completed', title: '连续轮次', body: '同样摘要', sessionId: 'turns-1' };
    const first = await push(baseUrl, { ...base, eventId: 'turns-1:turn:1:completed' });
    const second = await push(baseUrl, { ...base, eventId: 'turns-1:turn:2:completed' });
    assert.equal(first.status, 200);
    assert.equal(second.status, 200);
    assert.equal(first.json.deduped, undefined);
    assert.equal(second.json.deduped, undefined);
    assert.equal(barkCalls.length, 2);
  });

  await test('无 eventId 时按内容 + endedAt 去重：完全相同去重，endedAt 不同不合并', async () => {
    const base = { kind: 'completed', title: '无事件号', body: '摘要', sessionId: 'derived-1', endedAt: 1000 };
    const first = await push(baseUrl, base);
    const second = await push(baseUrl, base);
    assert.equal(first.status, 200);
    assert.equal(second.status, 200);
    assert.equal(second.json.deduped, true);
    assert.equal(barkCalls.length, 1);

    const third = await push(baseUrl, { ...base, endedAt: 2000 });
    assert.equal(third.status, 200);
    assert.equal(third.json.deduped, undefined);
    assert.equal(barkCalls.length, 2);
  });

  await test('Bark 500 → 插件得 502 {ok:false}；失败不记去重，重试会再次转发并成功', async () => {
    barkPlan.push({ status: 500, body: { code: 500, message: 'boom' } });
    const payload = { kind: 'failed', title: '失败重试', body: '原因', sessionId: 'retry-1', eventId: 'retry-1:turn:1:failed' };
    const first = await push(baseUrl, payload);
    assert.equal(first.status, 502);
    assert.equal(first.json.ok, false);
    assert.equal(first.json.error, 'bark_failed');
    assert.equal(first.json.reason, 'bark-http-500');
    assert.equal(barkCalls.length, 1);

    const second = await push(baseUrl, payload);
    assert.equal(second.status, 200);
    assert.deepEqual(second.json, { ok: true });
    assert.equal(barkCalls.length, 2);
  });

  await test('Bark 200 但 code≠200 / 非 JSON → 502（bark-code-*）', async () => {
    barkPlan.push({ status: 200, body: { code: 400, message: 'failed' } });
    const first = await push(baseUrl, { kind: 'completed', title: 'code400', body: 'x', sessionId: 'code-1', eventId: 'code-1:turn:1:completed' });
    assert.equal(first.status, 502);
    assert.equal(first.json.reason, 'bark-code-400');

    barkPlan.push({ status: 200, body: 'not json' });
    const second = await push(baseUrl, { kind: 'completed', title: 'badjson', body: 'x', sessionId: 'code-2', eventId: 'code-2:turn:1:completed' });
    assert.equal(second.status, 502);
    assert.equal(second.json.reason, 'bark-code-invalid-json');
    assert.equal(barkCalls.length, 2);
  });

  await test('Bark 超时（barkTimeoutMs=500）→ 502 reason=timeout', async () => {
    barkPlan.push({ hang: true });
    const started = Date.now();
    const res = await push(baseUrl, { kind: 'completed', title: '超时', body: 'x', sessionId: 'timeout-1', eventId: 'timeout-1:turn:1:completed' });
    const elapsed = Date.now() - started;
    assert.equal(res.status, 502);
    assert.equal(res.json.reason, 'timeout');
    assert.ok(elapsed >= 350 && elapsed < 4000, `耗时应接近超时值（实际 ${elapsed}ms）`);
    assert.equal(barkCalls.length, 1);
  });

  await test('同 eventId 并发两发 → 共享一发 Bark，两个请求都 200（恰好一个 deduped）', async () => {
    barkPlan.push({ delayMs: 250 });
    const payload = { kind: 'completed', title: '并发', body: '同事件', sessionId: 'concurrent-1', eventId: 'concurrent-1:turn:1:completed' };
    const [a, b] = await Promise.all([push(baseUrl, payload), push(baseUrl, payload)]);
    assert.equal(a.status, 200);
    assert.equal(b.status, 200);
    const dedupedCount = [a, b].filter((r) => r.json.deduped === true).length;
    assert.equal(dedupedCount, 1, '应恰好一个请求得到 deduped:true');
    assert.equal(barkCalls.length, 1);
  });

  await test('x-dsh-instance 与配置不符仅记诊断（instance=mismatch）、不拒绝', async () => {
    const res = await push(baseUrl, { kind: 'completed', title: '实例', body: 'x', sessionId: 'instance-1', eventId: 'instance-1:turn:1:completed' }, { instance: 'other-instance' });
    assert.equal(res.status, 200);
    assert.equal(barkCalls.length, 1);
    await waitForText(mainBridge, 'instance=mismatch');
  });

  await test('body 超过 64KB → 413 {ok:false}，不转发 Bark（content-length 与 chunked 两种）', async () => {
    const big = JSON.stringify({ kind: 'completed', title: 'big', body: 'x'.repeat(70 * 1024), sessionId: 'big-1', eventId: 'big-1:turn:1:completed' });
    const res = await request(baseUrl, PUSH_PATH, { method: 'POST', headers: pushHeaders(), body: big });
    assert.equal(res.status, 413);
    assert.equal(res.json.error, 'payload_too_large');
    assert.equal(barkCalls.length, 0);

    const chunked = await chunkedPost(baseUrl, PUSH_PATH, pushHeaders(), [
      '{"kind":"completed","body":"' + 'y'.repeat(40 * 1024),
      'y'.repeat(40 * 1024) + '"}',
    ]);
    assert.equal(chunked.status, 413);
    assert.equal(JSON.parse(chunked.text).error, 'payload_too_large');
    assert.equal(barkCalls.length, 0);
  });

  await test('非法 JSON → 400 invalid_json；JSON 数组/字符串 → 400 invalid_payload；均不转发', async () => {
    const bad = await request(baseUrl, PUSH_PATH, { method: 'POST', headers: pushHeaders(), body: '{not json' });
    assert.equal(bad.status, 400);
    assert.equal(bad.json.error, 'invalid_json');
    const arr = await request(baseUrl, PUSH_PATH, { method: 'POST', headers: pushHeaders(), body: '[1,2,3]' });
    assert.equal(arr.status, 400);
    assert.equal(arr.json.error, 'invalid_payload');
    const str = await request(baseUrl, PUSH_PATH, { method: 'POST', headers: pushHeaders(), body: '"hello"' });
    assert.equal(str.status, 400);
    assert.equal(str.json.error, 'invalid_payload');
    assert.equal(barkCalls.length, 0);
  });

  await test('/health 诊断：recent 只含时间/kind/session 前缀/结果，无标题/正文/key；counters 累计', async () => {
    const res = await request(baseUrl, '/health');
    assert.equal(res.status, 200);
    assert.ok(res.json.recent.length > 0);
    for (const entry of res.json.recent) {
      assert.equal(typeof entry.at, 'string');
      assert.ok(/^\d{4}-\d{2}-\d{2}T/.test(entry.at));
      assert.equal(typeof entry.kind, 'string');
      assert.ok(typeof entry.session === 'string' && entry.session.length <= 8, `session 只应是前缀: ${entry.session}`);
      assert.equal(typeof entry.result, 'string');
      assert.ok(!('body' in entry) && !('title' in entry) && !('barkKey' in entry) && !('sendKey' in entry));
    }
    assert.ok(res.json.counters.sent >= 10, `sent=${res.json.counters.sent}`);
    assert.ok(res.json.counters.deduped >= 3, `deduped=${res.json.counters.deduped}`);
    assert.equal(res.json.counters.skippedOnline, 0, '默认配置不应跳过任何通知');
    assert.ok(res.json.counters.failed >= 4, `failed=${res.json.counters.failed}`);
    assert.ok(res.json.counters.unauthorized >= 4, `unauthorized=${res.json.counters.unauthorized}`);
    assert.ok(!res.text.includes(FAKE_BARK_KEY) && !res.text.includes(FAKE_SEND_KEY));
  });

  await test('环境变量 BARK_KEY / BARK_SEND_KEY / BARK_PORT 覆盖配置文件；dedupeTtlMs=0 关闭去重', async () => {
    const envBarkKey = '{{API_KEY_envbark123}}';
    const envSendKey = '{{API_KEY_envsend456}}';
    const envBridge = startBridge({
      config: { barkKey: '{{API_KEY_5z6y7x8w}}', sendKey: '{{API_KEY_9v8u7t6s}}', port: 1, barkApiBase: barkBase, dedupeTtlMs: 0 },
      env: { BARK_KEY: envBarkKey, BARK_SEND_KEY: envSendKey, BARK_PORT: '0' },
    });
    extraBridges.push(envBridge);
    const envBase = await waitForListening(envBridge);
    assert.ok(!envBase.endsWith(':1'), 'BARK_PORT=0 应覆盖配置里的 port');
    const health = await request(envBase, '/health');
    assert.equal(health.status, 200);
    assert.ok(!health.text.includes(envBarkKey) && !health.text.includes(envSendKey));

    const denied = await push(envBase, { kind: 'completed', title: 'file-send', body: 'x', sessionId: 'env-0', eventId: 'env-0:turn:1:completed' }, { token: '{{API_KEY_9v8u7t6s}}' });
    assert.equal(denied.status, 401, '文件里的旧 sendKey 应被环境变量覆盖后失效');
    assert.equal(barkCalls.length, 0);

    const payload = { kind: 'completed', title: 'env', body: 'x', sessionId: 'env-1', eventId: 'env-1:turn:1:completed' };
    const first = await push(envBase, payload, { token: envSendKey });
    const second = await push(envBase, payload, { token: envSendKey });
    assert.equal(first.status, 200);
    assert.equal(second.status, 200);
    assert.equal(second.json.deduped, undefined, 'dedupeTtlMs=0 时不应去重');
    assert.equal(barkCalls.length, 2);
    assert.equal(barkCalls[0].json.device_key, envBarkKey, 'Bark device_key 应来自环境变量 BARK_KEY');
    assert.ok(!envBridge.stdout.includes(envBarkKey) && !envBridge.stdout.includes(envSendKey));
    await stopBridge(envBridge);
  });

  await test('启动失败：缺配置 / 缺 barkKey / 缺 sendKey / 非法 JSON / 非法 port / 非法 barkApiBase → 非 0 退出且不回显秘密', async () => {
    const emptyHome = path.join(tmpDir, 'empty-home');
    fs.mkdirSync(emptyHome, { recursive: true });
    const cases = [
      {
        label: '显式 BARK_BRIDGE_CONFIG 指向的文件不存在',
        start: {},
        expect: '读取配置文件失败',
        secrets: [],
      },
      {
        label: '默认路径 ~/.dsh/bark-bridge.json 不存在',
        start: { env: { BARK_BRIDGE_CONFIG: '', USERPROFILE: emptyHome } },
        expect: '找不到配置文件',
        secrets: [],
      },
      {
        label: '缺 barkKey',
        start: { config: { sendKey: '{{API_KEY_onlysendkey}}' } },
        expect: '缺少 barkKey',
        secrets: ['{{API_KEY_onlysendkey}}'],
      },
      {
        label: '缺 sendKey',
        start: { config: { barkKey: '{{API_KEY_onlybarkkey}}' } },
        expect: '缺少 sendKey',
        secrets: ['{{API_KEY_onlybarkkey}}'],
      },
      {
        label: '配置文件不是合法 JSON',
        start: { rawConfig: '{"barkKey":"{{API_KEY_leakyjson}}",' },
        expect: '不是合法 JSON',
        secrets: ['{{API_KEY_leakyjson}}'],
      },
      {
        label: '非法 port',
        start: { config: { barkKey: '{{API_KEY_p1}}', sendKey: '{{API_KEY_p2}}', port: 70000 } },
        expect: 'port 必须是',
        secrets: ['{{API_KEY_p1}}', '{{API_KEY_p2}}'],
      },
      {
        label: '非法 barkApiBase',
        start: { config: { barkKey: '{{API_KEY_b1}}', sendKey: '{{API_KEY_b2}}', barkApiBase: 'ftp://example.invalid' } },
        expect: 'barkApiBase',
        secrets: ['{{API_KEY_b1}}', '{{API_KEY_b2}}'],
      },
    ];
    for (const item of cases) {
      const state = startBridge(item.start);
      const exit = await waitForExit(state);
      assert.ok(exit && exit.code !== 0, `${item.label}: 应以非 0 退出（实际 code=${exit && exit.code}）`);
      assert.ok(state.stderr.includes(item.expect), `${item.label}: stderr 应含「${item.expect}」，实际: ${state.stderr.trim()}`);
      for (const secret of item.secrets) {
        assert.ok(!state.stdout.includes(secret) && !state.stderr.includes(secret), `${item.label}: 错误输出不应回显秘密`);
      }
    }
  });

  if (await portFree(18765)) {
    await test('缺省 port 使用 18765', async () => {
      const state = startBridge({ config: { barkKey: FAKE_BARK_KEY, sendKey: FAKE_SEND_KEY, barkApiBase: barkBase } });
      extraBridges.push(state);
      try {
        const url = await waitForListening(state);
        assert.equal(url, 'http://127.0.0.1:18765');
        const health = await request(url, '/health');
        assert.equal(health.status, 200);
        assert.equal(health.json.ok, true);
      } finally {
        await stopBridge(state);
      }
    });
  } else {
    skipped += 1;
    console.log('skip - 缺省 port 18765（端口已被占用，跳过）');
  }

  await test('bridge 日志为单行 stdout：含 listening/push 事件，全程不出现 barkKey/sendKey', async () => {
    await waitForText(mainBridge, 'result=sent');
    assert.ok(mainBridge.stdout.includes('listening url=http://127.0.0.1:'));
    assert.ok(!mainBridge.stdout.includes('result=skipped-online'), '默认配置不应出现跳过日志');
    assert.ok(mainBridge.stdout.includes('result=deduped'));
    assert.ok(mainBridge.stdout.includes('result=failed'));
    assert.ok(mainBridge.stdout.includes('result=unauthorized'));
    assert.ok(!mainBridge.stdout.includes(FAKE_BARK_KEY), 'stdout 不应包含 barkKey');
    assert.ok(!mainBridge.stdout.includes(FAKE_SEND_KEY), 'stdout 不应包含 sendKey');
    assert.ok(!mainBridge.stderr.includes(FAKE_BARK_KEY) && !mainBridge.stderr.includes(FAKE_SEND_KEY), 'stderr 不应包含 key');
    const lines = mainBridge.stdout.split('\n').filter(Boolean);
    assert.ok(lines.length >= 10, `日志行数=${lines.length}`);
    for (const line of lines) {
      assert.ok(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z /.test(line), `日志行应以 ISO 时间开头: ${line}`);
      assert.ok(!line.includes('authorization') && !line.includes('Bearer'), '日志不应包含请求头/令牌');
    }
  });
} catch (error) {
  failed += 1;
  failures.push({ name: '测试基础设施', message: String(error && error.stack ? error.stack : error) });
  console.error(`not ok - 测试基础设施: ${error && error.stack ? error.stack : error}`);
} finally {
  if (mainBridge) await stopBridge(mainBridge);
  for (const bridge of extraBridges) await stopBridge(bridge);
  for (const res of hangingResponses) {
    try { res.destroy(); } catch { /* 已断开 */ }
  }
  await new Promise((resolve) => {
    barkServer.close(() => resolve());
    if (typeof barkServer.closeAllConnections === 'function') barkServer.closeAllConnections();
  });
  try { fs.rmSync(tmpDir, { recursive: true, force: true }); } catch { /* 清理失败不影响结果 */ }
}

console.log(`\n${passed} passed, ${failed} failed${skipped > 0 ? `, ${skipped} skipped` : ''}`);
if (failed > 0) {
  exitCode = 1;
  for (const item of failures) {
    console.log(`\n--- ${item.name} ---\n${item.message}`);
  }
}
process.exit(exitCode);
