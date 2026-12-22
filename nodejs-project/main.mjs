// Entry script for the embedded Node.js runtime (NodeMobile.xcframework).
//
// M1c/M2a: hosts the official DeepSeek Harness engine on the sdk-minimal profile in
// this Node thread, bridges its newline-delimited JSON-RPC stdio to in-process
// streams, and serves a small loopback HTTP API for the Swift app:
//   GET  /health
//   POST /api/chat           { sessionId, text, timeZone? }
//   GET  /api/chat/events?sessionId=...&after=N
//   POST /api/chat/approval  { sessionId, requestId, decision: "allow" | "reject" }
// The API key arrives in the process environment (AGENT2API_API_KEY) before
// start, injected by Swift from the Keychain; it is never written to disk or logs.
import http from 'node:http';
import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import { registerHooks } from 'node:module';
import { PassThrough, Writable } from 'node:stream';
import { fileURLToPath, pathToFileURL } from 'node:url';

const scriptDirectory = path.dirname(fileURLToPath(import.meta.url));
const data = process.env.HARNESS_MOBILE_DATA;
if (!data) throw new Error('HARNESS_MOBILE_DATA is not set');

// The app bundle cannot load the native POSIX flock addon. Inside the app only
// this Node process accesses the session store, so resolve DSH's flock import
// to our in-process stand-in before the engine loads its persistence plugins.
const flockStandInURL = new URL('./shims/flock-ios.mjs', import.meta.url).href;
registerHooks({
  resolve(specifier, context, nextResolve) {
    if (specifier === '@deepseek-ai/node-addon-system/flock') {
      return { shortCircuit: true, url: flockStandInURL };
    }
    return nextResolve(specifier, context);
  },
});

const dirs = {
  root: data,
  home: path.join(data, 'home'),
  dshHome: path.join(data, 'home', '.dsh'),
  tmp: path.join(data, 'tmp'),
  workspace: path.join(data, 'workspace'),
};
Object.values(dirs).forEach((directory) => fs.mkdirSync(directory, { recursive: true }));

const statusFile = path.join(data, 'node-host.json');
const listenerRecoveryFile = path.join(data, 'listener-recovery.request');
try { fs.rmSync(listenerRecoveryFile, { force: true }); } catch { /* ignore */ }
const logStream = fs.createWriteStream(path.join(data, 'engine.log'), { flags: 'a' });
const consoleOut = process.stdout;
const bootTimeMs = Date.now();
const MAX_BODY_BYTES = 1024 * 1024;

function log(text) {
  const line = `[${new Date().toISOString()}] ${text}\n`;
  try { logStream.write(line); } catch { /* ignore */ }
  try { consoleOut?.write(`[harness-mobile] ${text}\n`); } catch { /* ignore */ }
}

process.on('uncaughtException', (error) => {
  log('uncaught exception: ' + (error?.stack || error));
});
process.on('unhandledRejection', (error) => {
  log('unhandled rejection: ' + (error?.stack || error));
});

const engine = {
  state: 'starting',
  profile: 'sdk-minimal',
  provider: process.env.HARNESS_MOBILE_PROVIDER ?? 'agent2api',
  model: process.env.HARNESS_MOBILE_MODEL ?? 'deepseek-v4.1-flash-1214-max',
  serverInfo: null,
  error: null,
  startedAt: new Date().toISOString(),
};

function failEngine(message) {
  engine.state = 'failed';
  engine.error = message;
  log('engine failed: ' + message);
}

function healthBody() {
  return JSON.stringify({
    ok: true,
    node: process.version,
    v8: process.versions.v8,
    platform: process.platform,
    arch: process.arch,
    pid: process.pid,
    uptime: Number(((Date.now() - bootTimeMs) / 1000).toFixed(3)),
    engine,
  });
}

// ---- HTTP API for the Swift app -------------------------------------------

function sendJson(res, status, payload) {
  if (res.writableEnded) return;
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
  res.end(JSON.stringify(payload));
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > MAX_BODY_BYTES) {
        reject(new Error('request body too large'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      try {
        const text = Buffer.concat(chunks).toString('utf8');
        resolve(text ? JSON.parse(text) : {});
      } catch {
        reject(new Error('invalid JSON body'));
      }
    });
    req.on('error', reject);
  });
}

const sessions = new Map();

function sessionState(sessionId) {
  let state = sessions.get(sessionId);
  if (!state) {
    state = { events: [], status: 'idle', error: null, calls: new Map(), pendingApprovals: new Map() };
    sessions.set(sessionId, state);
  }
  return state;
}

async function handleHttp(req, res) {
  try {
    const url = new URL(req.url ?? '/', 'http://127.0.0.1');
    const pathname = url.pathname;

    if (req.method === 'GET' && pathname === '/health') {
      res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
      res.end(healthBody());
      return;
    }

    if (req.method === 'POST' && pathname === '/api/chat') {
      const body = await readJsonBody(req);
      const sessionId = typeof body.sessionId === 'string' ? body.sessionId.trim() : '';
      const text = typeof body.text === 'string' ? body.text : '';
      if (!sessionId || !text.trim()) {
        sendJson(res, 400, { ok: false, error: 'missing_session_or_text' });
        return;
      }
      if (engine.state !== 'ready') {
        sendJson(res, 503, { ok: false, error: 'engine_not_ready' });
        return;
      }
      if (!process.env.AGENT2API_API_KEY) {
        sendJson(res, 400, { ok: false, error: 'missing_api_key' });
        return;
      }
      const params = {
        sessionId,
        contentBlocks: [{ type: 'text', text }],
      };
      if (typeof body.timeZone === 'string' && body.timeZone) params.timeZone = body.timeZone;
      const state = sessionState(sessionId);
      state.status = 'running';
      state.error = null;
      try {
        const result = await callEngine('session/query', params);
        sendJson(res, 200, { ok: true, result });
      } catch (error) {
        state.status = 'idle';
        state.error = String(error?.message || error);
        sendJson(res, 500, { ok: false, error: state.error });
      }
      return;
    }

    if (req.method === 'GET' && pathname === '/api/chat/events') {
      const sessionId = url.searchParams.get('sessionId') ?? '';
      const afterRaw = Number(url.searchParams.get('after') ?? '0');
      const after = Number.isFinite(afterRaw) ? afterRaw : 0;
      const state = sessions.get(sessionId);
      if (!state) {
        sendJson(res, 200, { ok: true, events: [], status: 'idle', error: null, approvals: [] });
        return;
      }
      const events = state.events.filter((event) => event.seq > after);
      const approvals = [...state.pendingApprovals.values()].map(({ rpcId, ...approval }) => approval);
      sendJson(res, 200, { ok: true, events, status: state.status, error: state.error, approvals });
      return;
    }

    if (req.method === 'POST' && pathname === '/api/chat/approval') {
      const body = await readJsonBody(req);
      const sessionId = typeof body.sessionId === 'string' ? body.sessionId : '';
      const requestId = typeof body.requestId === 'string' ? body.requestId : '';
      const decision = body.decision;
      if (decision !== 'allow' && decision !== 'reject') {
        sendJson(res, 400, { ok: false, error: 'invalid_decision' });
        return;
      }
      const state = sessions.get(sessionId);
      const pending = state?.pendingApprovals.get(requestId);
      if (!state || !pending) {
        sendJson(res, 404, { ok: false, error: 'approval_not_found' });
        return;
      }
      state.pendingApprovals.delete(requestId);
      const outcome = decision === 'allow' ? 'allowed-once' : 'rejected';
      sendRpc({ jsonrpc: '2.0', id: pending.rpcId, result: { outcome } });
      log(`approval/result ${requestId} session=${sessionId} tool=${pending.toolName} outcome=${outcome}`);
      sendJson(res, 200, { ok: true, outcome });
      return;
    }

    sendJson(res, 404, { ok: false, error: 'not_found' });
  } catch (error) {
    log('http handler error: ' + (error?.stack || error));
    sendJson(res, 500, { ok: false, error: String(error?.message || error) });
  }
}

const localServer = http.createServer((req, res) => {
  handleHttp(req, res).catch((error) => {
    log('http dispatch error: ' + (error?.stack || error));
    sendJson(res, 500, { ok: false, error: 'internal_error' });
  });
});

// ---- DSH engine -----------------------------------------------------------

const modulesRoot = process.env.HARNESS_MOBILE_ENGINE_ROOT || path.join(scriptDirectory, 'node_modules');
const dshBin = path.join(modulesRoot, '@deepseek-ai', 'dsh', 'lib', 'bin.js');
const patchFile = path.join(scriptDirectory, 'patches', 'agent2api.yml');

const rpcInput = new PassThrough();
let rpcStdoutBuffer = '';
let nextRpcId = 1;
let nextApprovalId = 1;
const pendingRpcs = new Map();

function sendRpc(message) {
  rpcInput.write(JSON.stringify(message) + '\n');
}

function callEngine(method, params) {
  const id = nextRpcId;
  nextRpcId += 1;
  return new Promise((resolve, reject) => {
    pendingRpcs.set(id, { resolve, reject });
    sendRpc({ jsonrpc: '2.0', id, method, params });
  });
}

function extractAssistantText(data) {
  const blocks = data?.message?.content;
  if (typeof blocks === 'string') return blocks;
  if (!Array.isArray(blocks)) return '';
  return blocks
    .filter((block) => block && block.type === 'text' && typeof block.text === 'string')
    .map((block) => block.text)
    .join('');
}

function describeTurnError(reason) {
  const error = reason?.error;
  if (typeof error === 'string') return error;
  if (error && typeof error === 'object') {
    if (typeof error.message === 'string') return error.code ? `${error.code}: ${error.message}` : error.message;
    if (typeof error.code === 'string') return error.code;
    try { return JSON.stringify(error).slice(0, 500); } catch { /* ignore */ }
  }
  if (reason?.reason !== undefined) {
    return typeof reason.reason === 'string' ? reason.reason : JSON.stringify(reason.reason).slice(0, 500);
  }
  return '模型调用失败';
}

function describeToolTarget(name, rawArguments) {
  let args = null;
  try {
    args = JSON.parse(typeof rawArguments === 'string' ? rawArguments : '{}');
  } catch {
    args = null;
  }
  if (args && typeof args.file_path === 'string') return args.file_path;
  if (args && typeof args.path === 'string') return args.path;
  return '';
}

function handleSessionEvent(params) {
  const sessionId = params?.sessionId;
  const event = params?.event;
  if (typeof sessionId !== 'string' || !event || typeof event.type !== 'string') return;
  const state = sessionState(sessionId);
  const seq = typeof event.seq === 'number' ? event.seq : state.events.length;

  if (event.type === 'assistant/message') {
    const text = extractAssistantText(event.data);
    if (text) {
      state.events.push({ seq, type: 'assistant', text });
      log(`assistant/message session=${sessionId} seq=${seq} chars=${text.length}`);
    }
    return;
  }
  if (event.type === 'tool/call') {
    const data = event.data ?? {};
    const callId = typeof data.callId === 'string' ? data.callId : '';
    const name = typeof data.name === 'string' ? data.name : 'tool';
    const detail = describeToolTarget(name, data.arguments);
    if (callId) state.calls.set(callId, { name, detail });
    state.events.push({ seq, type: 'tool_call', callId, name, detail });
    log(`tool/call session=${sessionId} seq=${seq} name=${name} detail=${detail.slice(0, 200)}`);
    return;
  }
  if (event.type === 'tool/result') {
    const data = event.data ?? {};
    const message = data.message ?? {};
    const callId = typeof message.toolCallId === 'string' ? message.toolCallId : '';
    const known = state.calls.get(callId);
    const name = known?.name ?? 'tool';
    const detail = known?.detail ?? '';
    const isError = message.isError === true || data.error !== undefined;
    const errorCode = typeof data.error?.code === 'string' ? data.error.code : undefined;
    const entry = { seq, type: 'tool_result', callId, name, detail, isError };
    if (errorCode) entry.errorCode = errorCode;
    state.events.push(entry);
    log(`tool/result session=${sessionId} seq=${seq} name=${name} error=${isError}${errorCode ? ' code=' + errorCode : ''}`);
    return;
  }
  if (event.type === 'turn/end') {
    const kind = typeof event.data?.reason?.kind === 'string' ? event.data.reason.kind : 'unknown';
    const entry = { seq, type: 'turn_end', reason: kind };
    if (kind === 'error') {
      entry.detail = describeTurnError(event.data?.reason);
      state.error = entry.detail;
    }
    state.events.push(entry);
    for (const pending of state.pendingApprovals.values()) {
      sendRpc({ jsonrpc: '2.0', id: pending.rpcId, result: { outcome: 'cancelled' } });
    }
    state.pendingApprovals.clear();
    log(`turn/end session=${sessionId} seq=${seq} reason=${kind}${entry.detail ? ' detail=' + entry.detail.slice(0, 200) : ''}`);
  }
}

function handleApprovalRequest(frame) {
  const params = frame.params ?? {};
  const sessionId = typeof params.sessionId === 'string' ? params.sessionId : '';
  const toolName = typeof params.toolName === 'string' ? params.toolName : 'tool';
  const callId = typeof params.callId === 'string' ? params.callId : '';
  const reason = typeof params.reason === 'string' ? params.reason : '';
  if (!sessionId) {
    sendRpc({ jsonrpc: '2.0', id: frame.id, result: { outcome: 'cancelled' } });
    return;
  }
  const state = sessionState(sessionId);
  const requestId = `approval-${nextApprovalId}`;
  nextApprovalId += 1;
  const known = callId ? state.calls.get(callId) : undefined;
  const approval = {
    requestId,
    toolName,
    callId: callId || undefined,
    detail: known?.detail || undefined,
    reason: reason || undefined,
    createdAt: Date.now(),
  };
  state.pendingApprovals.set(requestId, { ...approval, rpcId: frame.id });
  log(`approval/request ${requestId} session=${sessionId} tool=${toolName}${approval.detail ? ' detail=' + approval.detail.slice(0, 200) : ''} reason=${reason.slice(0, 300)}`);
}

function handleFrame(frame) {
  // Response to one of our requests.
  if (frame.method === undefined && frame.id !== undefined) {
    const pending = pendingRpcs.get(frame.id);
    if (!pending) return;
    pendingRpcs.delete(frame.id);
    if (frame.error) {
      pending.reject(new Error(frame.error.message ?? JSON.stringify(frame.error)));
    } else {
      pending.resolve(frame.result);
    }
    return;
  }

  if (frame.method === 'session.event') {
    handleSessionEvent(frame.params);
    return;
  }
  if (frame.method === 'session.status') {
    const sessionId = frame.params?.sessionId;
    if (typeof sessionId === 'string') {
      const state = sessionState(sessionId);
      if (frame.params.status === 'running' || frame.params.status === 'idle') {
        state.status = frame.params.status;
      }
    }
    return;
  }

  // Server-to-client request.
  if (typeof frame.method === 'string' && frame.id !== undefined) {
    if (frame.method === 'approval/request') {
      handleApprovalRequest(frame);
      return;
    }
    log(`engine request ${frame.method} is not handled yet`);
    sendRpc({ jsonrpc: '2.0', id: frame.id, error: { code: -32601, message: `${frame.method} is not handled yet` } });
  }
}

const rpcOutput = new Writable({
  write(chunk, _enc, cb) {
    rpcStdoutBuffer += chunk.toString('utf8');
    let index;
    while ((index = rpcStdoutBuffer.indexOf('\n')) >= 0) {
      const line = rpcStdoutBuffer.slice(0, index);
      rpcStdoutBuffer = rpcStdoutBuffer.slice(index + 1);
      if (!line.trim()) continue;
      let frame;
      try {
        frame = JSON.parse(line);
      } catch {
        log('[engine stdout] ' + line.slice(0, 2000));
        continue;
      }
      try {
        handleFrame(frame);
      } catch (error) {
        log('frame handler error: ' + (error?.stack || error));
      }
    }
    cb();
  },
});

async function startEngine() {
  log(`starting DSH engine: profile=${engine.profile} provider=${engine.provider} model=${engine.model} bin=${dshBin}`);
  if (!fs.existsSync(dshBin)) {
    failEngine(`找不到 DSH 引擎入口：${dshBin}`);
    return;
  }
  if (!fs.existsSync(patchFile)) {
    failEngine(`找不到模型路由补丁：${patchFile}`);
    return;
  }

  // sdk-minimal's JSON-RPC server uses process.stdin/process.stdout. These are
  // ordinary configurable properties on the Node main thread, so the engine
  // talks to our in-process streams instead of real stdio.
  Object.defineProperty(process, 'stdin', { value: rpcInput, configurable: true });
  Object.defineProperty(process, 'stdout', { value: rpcOutput, configurable: true });

  process.env.DSH_HOME = dirs.dshHome;
  process.env.HOME = dirs.home;
  process.env.TMPDIR = dirs.tmp;
  if (!process.env.DSH_CONTEXT_WINDOW) process.env.DSH_CONTEXT_WINDOW = '128000';
  process.chdir(dirs.workspace);

  process.argv = [process.execPath, dshBin, '--profile', engine.profile, '--patch', patchFile];

  let runCli;
  try {
    ({ runCli } = await import(pathToFileURL(dshBin).href));
  } catch (error) {
    failEngine('加载 DSH 启动器失败：' + (error?.stack || error));
    return;
  }

  try {
    Promise.resolve(runCli()).catch((error) => failEngine('runCli 失败：' + (error?.stack || error)));
  } catch (error) {
    failEngine('runCli 同步失败：' + (error?.stack || error));
    return;
  }

  try {
    const result = await callEngine('initialize', {
      cwd: dirs.workspace,
      provider: engine.provider,
      model: engine.model,
      approvalRequests: true,
    });
    engine.serverInfo = result?.serverInfo ?? null;
    engine.state = 'ready';
    log('engine ready: ' + JSON.stringify(engine.serverInfo));
  } catch (error) {
    failEngine('initialize 失败：' + (error?.stack || error));
  }
}

localServer.on('error', (error) => {
  log('http server error: ' + (error?.stack || error));
});

let boundPort = 0;
const loopbackHost = '127.0.0.1';

// iOS can reclaim a process's listening socket while the app is suspended,
// leaving Node's server object alive but unreachable. The Swift client asks for
// this probe through a file when its loopback requests fail; a refused probe
// means we close our server object and listen again on the same port.
function probeAndRestoreLoopback() {
  if (!boundPort) return;
  const probe = net.connect({ host: loopbackHost, port: boundPort });
  probe.setTimeout(2000, () => probe.destroy());
  probe.once('connect', () => {
    probe.destroy();
    log('loopback listener probe ok');
  });
  probe.once('error', (error) => {
    if (error?.code !== 'ECONNREFUSED') {
      log('loopback listener probe error: ' + (error?.code || error));
      return;
    }
    log(`loopback listener refused connections on port ${boundPort}; restoring`);
    try {
      if (typeof localServer.closeAllConnections === 'function') localServer.closeAllConnections();
    } catch { /* ignore */ }
    try {
      if (localServer.listening) localServer.close();
    } catch { /* ignore */ }
    setTimeout(() => {
      try {
        localServer.listen(boundPort, loopbackHost, () => {
          log(`loopback listener restored on port ${boundPort}`);
        });
      } catch (error) {
        log('loopback listener restore failed: ' + (error?.stack || error));
      }
    }, 50);
  });
}

setInterval(() => {
  if (!fs.existsSync(listenerRecoveryFile)) return;
  try { fs.rmSync(listenerRecoveryFile, { force: true }); } catch { /* ignore */ }
  log('listener recovery requested by app');
  probeAndRestoreLoopback();
}, 500);

localServer.listen(0, '127.0.0.1', () => {
  const address = localServer.address();
  const port = typeof address === 'object' && address ? address.port : 0;
  boundPort = port;
  const baseUrl = `http://127.0.0.1:${port}`;
  const status = {
    state: 'running',
    url: baseUrl,
    node: process.version,
    v8: process.versions.v8,
    platform: process.platform,
    arch: process.arch,
    pid: process.pid,
  };
  fs.writeFileSync(`${statusFile}.tmp`, JSON.stringify(status));
  fs.renameSync(`${statusFile}.tmp`, statusFile);
  log(`node ${process.version} v8=${process.versions.v8} ${process.platform}/${process.arch} listening on ${baseUrl}`);
  startEngine().catch((error) => failEngine('startEngine 失败：' + (error?.stack || error)));
});
