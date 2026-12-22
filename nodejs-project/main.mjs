// Entry script for the embedded Node.js runtime (NodeMobile.xcframework).
//
// M1b: hosts the official DeepSeek Harness engine on the sdk-minimal profile
// in this Node thread, bridges its newline-delimited JSON-RPC stdio to
// in-process streams, and serves a small loopback HTTP status API for Swift.
// References: @deepseek-ai/dsh README, dsh-sdk-minimal/cordis.patch.yml,
// dsh-sdk-protocol (wire format), dsh-sdk-jsonrpc-server (stdio transport).
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { PassThrough, Writable } from 'node:stream';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const data = process.env.HARNESS_MOBILE_DATA;
if (!data) throw new Error('HARNESS_MOBILE_DATA is not set');

const dirs = {
  root: data,
  home: path.join(data, 'home'),
  dshHome: path.join(data, 'home', '.dsh'),
  tmp: path.join(data, 'tmp'),
  workspace: path.join(data, 'workspace'),
};
for (const dir of Object.values(dirs)) fs.mkdirSync(dir, { recursive: true });

const statusFile = path.join(data, 'node-host.json');
const logStream = fs.createWriteStream(path.join(data, 'engine.log'), { flags: 'a' });
const realStdout = process.stdout;
const startedAt = Date.now();

function log(text) {
  const line = `[${new Date().toISOString()}] ${text}\n`;
  try { logStream.write(line); } catch { /* ignore */ }
  try { realStdout?.write(`[harness-mobile] ${text}\n`); } catch { /* ignore */ }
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
  model: process.env.HARNESS_MOBILE_MODEL ?? 'deepseek-web',
  serverInfo: null,
  error: null,
  startedAt: new Date().toISOString(),
};

let baseUrl = '';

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
    uptime: Number(((Date.now() - startedAt) / 1000).toFixed(3)),
    engine,
  });
}

const server = http.createServer((req, res) => {
  try {
    const pathname = new URL(req.url ?? '/', 'http://127.0.0.1').pathname;
    if (req.method === 'GET' && pathname === '/health') {
      res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
      res.end(healthBody());
      return;
    }
    res.writeHead(404, { 'content-type': 'application/json; charset=utf-8' });
    res.end(JSON.stringify({ ok: false, error: 'not_found' }));
  } catch (error) {
    log('http handler error: ' + (error?.stack || error));
    try {
      res.writeHead(500, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ ok: false, error: 'internal_error' }));
    } catch { /* ignore */ }
  }
});

// ---- DSH engine -----------------------------------------------------------

const modulesRoot = process.env.HARNESS_MOBILE_ENGINE_ROOT || path.join(here, 'node_modules');
const dshBin = path.join(modulesRoot, '@deepseek-ai', 'dsh', 'lib', 'bin.js');
const patchFile = path.join(here, 'patches', 'agent2api.yml');

const rpcInput = new PassThrough();
let rpcStdoutBuffer = '';

function sendRpc(message) {
  rpcInput.write(JSON.stringify(message) + '\n');
}

function handleFrame(frame) {
  // Response to our initialize request (id 1).
  if (frame.id === 1 && frame.method === undefined) {
    if (frame.error) {
      failEngine('initialize 失败：' + (frame.error.message ?? JSON.stringify(frame.error)));
    } else {
      engine.serverInfo = frame.result?.serverInfo ?? null;
      engine.state = 'ready';
      log('engine ready: ' + JSON.stringify(engine.serverInfo));
    }
    return;
  }
  // Server-to-client request. M1b has no handler yet: answer with an error so
  // the runtime never waits forever; approvals will be bridged in M2.
  if (typeof frame.method === 'string' && frame.id !== undefined) {
    log(`engine request ${frame.method}: ${JSON.stringify(frame.params ?? {}).slice(0, 2000)}`);
    sendRpc({ jsonrpc: '2.0', id: frame.id, error: { code: -32601, message: `${frame.method} is not handled yet` } });
    return;
  }
  log('engine frame: ' + JSON.stringify(frame).slice(0, 2000));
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
    // runCli resolves when the profile exits; failures surface as rejections.
    Promise.resolve(runCli()).catch((error) => failEngine('runCli 失败：' + (error?.stack || error)));
  } catch (error) {
    failEngine('runCli 同步失败：' + (error?.stack || error));
    return;
  }

  sendRpc({
    jsonrpc: '2.0',
    id: 1,
    method: 'initialize',
    params: {
      cwd: dirs.workspace,
      provider: engine.provider,
      model: engine.model,
      approvalRequests: true,
    },
  });
  log('initialize sent');
}

server.on('error', (error) => {
  log('http server error: ' + (error?.stack || error));
});

server.listen(0, '127.0.0.1', () => {
  const address = server.address();
  const port = typeof address === 'object' && address ? address.port : 0;
  baseUrl = `http://127.0.0.1:${port}`;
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
