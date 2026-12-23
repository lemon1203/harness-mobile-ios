// Minimal in-process `node` command for the iOS bash runtime (M2a).
//
// The app's NodeMobile runtime is not guaranteed to support worker_threads.
// Prefer a worker thread (isolated event loop, terminate() on timeout/cancel);
// if worker_threads cannot start, or HARNESS_IOS_NODE_FORCE_SAFE_THREAD=1 is
// set for testing, fall back to a controlled vm execution on the engine thread
// with bounded output, a sync timeout and cooperative cancellation. Never let
// a failing node invocation crash the bash interpreter or host.
//
// Not a security sandbox: worker scripts run with app privileges (like the
// host). child_process, worker_threads and network modules are refused by the
// M2a require wrapper; child_process/git are M2b.
import path from 'node:path';
import util from 'node:util';
import vm from 'node:vm';
import { createRequire, builtinModules, isBuiltin } from 'node:module';

const nodeRequire = createRequire(import.meta.url);
const OUTPUT_LIMIT_BYTES = 1024 * 1024;
const DEFAULT_FALLBACK_TIMEOUT_MS = 30_000;
const DEFAULT_SYNC_TIMEOUT_MS = 10_000;
const PROBE_TIMEOUT_MS = 2_000;

const BLOCKED_BUILTINS = new Set([
  'child_process', 'cluster', 'worker_threads', 'module', 'vm',
  'net', 'tls', 'http', 'http2', 'https', 'dgram', 'dns', 'inspector',
  'repl', 'trace_events', 'wasi',
]);
const FALLBACK_ALLOWED_BUILTINS = new Set([
  'path', 'os', 'util', 'crypto', 'buffer', 'url', 'querystring',
  'assert', 'events', 'string_decoder', 'zlib',
]);

class TailBuffer {
  constructor(limitBytes = OUTPUT_LIMIT_BYTES) {
    this.limit = Math.max(0, Number.isFinite(limitBytes) ? Math.floor(limitBytes) : OUTPUT_LIMIT_BYTES);
    this.chunks = [];
    this.bytes = 0;
    this.total = 0;
  }
  push(text) {
    const buffer = Buffer.from(String(text), 'utf8');
    if (buffer.length === 0) return;
    this.chunks.push(buffer);
    this.bytes += buffer.length;
    this.total += buffer.length;
    while (this.bytes > this.limit && this.chunks.length > 0) {
      const excess = this.bytes - this.limit;
      const first = this.chunks[0];
      if (first.length <= excess) {
        this.chunks.shift();
        this.bytes -= first.length;
      } else {
        this.chunks[0] = first.subarray(excess);
        this.bytes -= excess;
      }
    }
  }
  toString() { return Buffer.concat(this.chunks).toString('utf8'); }
  get lossy() { return this.total > this.bytes; }
}

function envFlag(value) {
  if (value === undefined || value === null) return false;
  return ['1', 'true', 'yes', 'on'].includes(String(value).toLowerCase());
}

function envNumber(value, fallback) {
  const parsed = Number(value);
  return Number.isFinite(parsed) && parsed > 0 ? Math.floor(parsed) : fallback;
}

function shellEnvObject(ctx) {
  const result = {};
  const source = ctx?.exportedEnv ?? ctx?.env;
  if (source instanceof Map) {
    for (const [key, value] of source) if (typeof value === 'string') result[key] = value;
  } else if (source && typeof source === 'object') {
    for (const [key, value] of Object.entries(source)) if (typeof value === 'string') result[key] = value;
  }
  return result;
}

function envValueFrom(ctx, name) {
  const env = ctx?.env;
  if (env instanceof Map && env.has(name)) return env.get(name);
  return process.env[name];
}

function hostPathFromVirtual(virtualPath) {
  const value = String(virtualPath);
  if (process.platform !== 'win32') return value;
  const drive = /^\/([A-Za-z]):(?:\/|$)/.exec(value);
  if (drive !== null) {
    const tail = value.slice(3).replace(/\//g, '\\');
    return tail.length > 0 ? `${drive[1]}:${tail}` : `${drive[1]}:\\`;
  }
  return value.replace(/\//g, '\\');
}

function virtualPathFromHostArgument(argument) {
  const raw = String(argument);
  if (process.platform === 'win32' && /^[A-Za-z]:[\\/]/.test(raw)) {
    return `/${raw[0]}:${raw.slice(2).replace(/\\/g, '/')}`;
  }
  return raw.replace(/\\/g, '/');
}

function builtinName(id) {
  const text = String(id);
  return text.startsWith('node:') ? text.slice(5) : text;
}

function isAllowedBuiltin(id, fallback) {
  let builtin = false;
  if (typeof isBuiltin === 'function') builtin = isBuiltin(id);
  else builtin = builtinModules.includes(builtinName(id));
  if (!builtin) {
    return { allowed: false, reason: `Cannot find module '${id}' (iOS node M2a supports Node built-in modules only)` };
  }
  const base = builtinName(id);
  if (BLOCKED_BUILTINS.has(base)) {
    return { allowed: false, reason: `Cannot load module '${id}': blocked in iOS node M2a (child_process/network/worker modules are not enabled)` };
  }
  if (fallback && !FALLBACK_ALLOWED_BUILTINS.has(base)) {
    return { allowed: false, reason: `Cannot load module '${id}' in same-thread fallback (limited built-ins only)` };
  }
  return { allowed: true };
}

function makeRequire(fallback) {
  const requireFunction = function restrictedNodeRequire(id) {
    const check = isAllowedBuiltin(String(id), fallback);
    if (!check.allowed) {
      const error = new Error(check.reason);
      error.code = 'MODULE_NOT_FOUND';
      throw error;
    }
    return nodeRequire(String(id));
  };
  requireFunction.resolve = (id) => nodeRequire.resolve(String(id));
  requireFunction.cache = nodeRequire.cache;
  return requireFunction;
}

// ---------------------------------------------------------------------------
// capability probe + one-line log
// ---------------------------------------------------------------------------

let probePromise = null;
let capabilityLogged = false;

function errorBrief(error) {
  const code = error?.code ? String(error.code) : '';
  const message = String(error?.message ?? error ?? 'unknown').replace(/\s+/g, '_').slice(0, 90);
  return code ? `${code}:${message}` : message;
}

async function probeWorkerThreads() {
  if (probePromise !== null) return probePromise;
  probePromise = (async () => {
    try {
      const module = await import('node:worker_threads');
      const Worker = module.Worker ?? module.default?.Worker;
      if (typeof Worker !== 'function') return { available: false, reason: 'Worker_not_constructor' };
      return await new Promise((resolve) => {
        let worker = null;
        let timer = null;
        let settled = false;
        const finish = (value) => {
          if (settled) return;
          settled = true;
          if (timer !== null) clearTimeout(timer);
          try { worker?.terminate?.(); } catch { /* ignore */ }
          resolve(value);
        };
        timer = setTimeout(() => finish({ available: false, reason: 'probe_timeout' }), PROBE_TIMEOUT_MS);
        try {
          worker = new Worker(
            'const { parentPort } = require("node:worker_threads"); parentPort.postMessage("ready");',
            { eval: true },
          );
        } catch (error) {
          finish({ available: false, reason: errorBrief(error) });
          return;
        }
        worker.once('message', (message) => {
          if (message === 'ready') finish({ available: true, reason: null });
        });
        worker.once('error', (error) => finish({ available: false, reason: errorBrief(error) }));
        worker.once('exit', (code) => {
          if (!settled) finish({ available: code === 0, reason: `probe_exit_${code}` });
        });
      });
    } catch (error) {
      return { available: false, reason: errorBrief(error) };
    }
  })();
  return probePromise;
}

async function capabilityFor(ctx) {
  const probe = await probeWorkerThreads();
  const forced = envFlag(envValueFrom(ctx, 'HARNESS_IOS_NODE_FORCE_SAFE_THREAD'));
  return { probe, forced, useWorker: probe.available && !forced };
}

function capabilityText(capability) {
  return `worker_threads=${capability.probe.available ? 'available' : 'unavailable'} `
    + `forcedFallback=${capability.forced} `
    + `execution=${capability.useWorker ? 'worker' : 'thread-fallback'} `
    + `node=${process.version}`
    + (capability.probe.reason ? ` reason=${capability.probe.reason}` : '');
}

function logCapabilityOnce(capability) {
  if (capabilityLogged) return;
  capabilityLogged = true;
  try {
    process.stderr.write(`[ios-node] ${capabilityText(capability)}\n`);
  } catch { /* logging must never affect the command */ }
}

// ---------------------------------------------------------------------------
// argv parsing
// ---------------------------------------------------------------------------

function parseNodeArgs(args) {
  const options = { kind: 'script', evalCode: null, print: false, script: null, rest: [] };
  let index = 0;
  let endOfOptions = false;
  for (; index < args.length; index++) {
    const arg = String(args[index]);
    if (!endOfOptions && arg === '--') { endOfOptions = true; continue; }
    if (!endOfOptions && (arg === '-v' || arg === '-V' || arg === '--version')) return { kind: 'version' };
    if (!endOfOptions && arg === '--ios-probe') return { kind: 'probe' };
    if (!endOfOptions && (arg === '-e' || arg === '--eval')) {
      if (index + 1 >= args.length) return { kind: 'error', message: `option '${arg}' requires an argument`, exitCode: 2 };
      options.evalCode = String(args[++index]);
      options.kind = options.print ? 'print' : 'eval';
      continue;
    }
    if (!endOfOptions && arg.startsWith('--eval=')) {
      options.evalCode = arg.slice('--eval='.length);
      options.kind = options.print ? 'print' : 'eval';
      continue;
    }
    if (!endOfOptions && (arg === '-p' || arg === '--print')) { options.print = true; continue; }
    if (!endOfOptions && /^-p./.test(arg)) {
      options.print = true;
      options.evalCode = arg.slice(2);
      options.kind = 'print';
      continue;
    }
    if (!endOfOptions && arg.startsWith('-') && arg !== '-') {
      return { kind: 'error', message: `bad option: ${arg}`, exitCode: 2 };
    }
    options.script = arg;
    options.rest = args.slice(index + 1).map(String);
    break;
  }
  if (options.evalCode !== null) {
    // `node -e CODE a b`: process.argv is [node, a, b].
    options.rest = args.slice(index).map(String);
    options.script = null;
    options.kind = options.print ? 'print' : 'eval';
    return options;
  }
  if (options.print && options.script !== null) {
    options.evalCode = options.script;
    options.script = null;
    options.kind = 'print';
    return options;
  }
  if (options.script === null && options.print) {
    return { kind: 'error', message: 'option -p/--print requires an expression', exitCode: 2 };
  }
  return options;
}

// ---------------------------------------------------------------------------
// Worker harness (stringified and evaluated inside the worker thread)
// ---------------------------------------------------------------------------

function workerHarnessMain() {
  const { parentPort, workerData } = require('node:worker_threads');
  const vm = require('node:vm');
  const util = require('node:util');
  const Module = require('node:module');
  const { code, filename, dirname, argv, env, cwd } = workerData;
  const moduleObject = { exports: {} };
  let finished = false;

  class ExitSignal extends Error {
    constructor(value) { super('process.exit'); this.name = 'ExitSignal'; this.exitCode = value; }
  }

  function post(message) { try { parentPort.postMessage(message); } catch { /* parent gone */ } }
  function finish(value) {
    if (finished) return;
    finished = true;
    const codeValue = Number.isFinite(value) ? Math.trunc(value) : 0;
    post({ type: 'done', exitCode: codeValue & 0xff });
    // Keep this worker alive until the parent consumes `done` and terminates it.
    setInterval(() => {}, 100000);
  }
  function write(stream, text) {
    if (text === undefined || text === null) return;
    const value = String(text);
    if (value.length > 0) post({ type: 'output', stream, text: value });
  }
  function report(error) {
    if (error instanceof ExitSignal) { finish(error.exitCode); return; }
    let text;
    try { text = error && typeof error.stack === 'string' ? error.stack : String(error); } catch { text = 'Error'; }
    write('stderr', `${text}\n`);
    finish(1);
  }

  try { process.argv = argv.slice(); } catch { /* ignore */ }
  try {
    for (const key of Object.keys(process.env)) delete process.env[key];
    Object.assign(process.env, env);
  } catch { /* ignore */ }
  try { process.cwd = () => cwd; } catch { /* ignore */ }
  process.exitCode = 0;
  process.exit = (value) => {
    const current = Number.isFinite(process.exitCode) ? process.exitCode : 0;
    throw new ExitSignal(value === undefined ? current : (Number(value) || 0));
  };

  const streamWrite = (stream) => (chunk, encoding, callback) => {
    let text;
    if (typeof chunk === 'string') text = chunk;
    else if (chunk instanceof Uint8Array) text = Buffer.from(chunk).toString(typeof encoding === 'string' ? encoding : 'utf8');
    else text = String(chunk);
    write(stream, text);
    if (typeof encoding === 'function') encoding();
    else if (typeof callback === 'function') callback();
    return true;
  };
  process.stdout.write = streamWrite('stdout');
  process.stderr.write = streamWrite('stderr');

  const format = (...values) => {
    try { return util.format(...values); } catch { return values.map(String).join(' '); }
  };
  const consoleObject = {};
  for (const method of ['log', 'info', 'debug', 'dir', 'dirxml', 'table', 'trace', 'group']) {
    consoleObject[method] = (...values) => write('stdout', `${format(...values)}\n`);
  }
  for (const method of ['warn', 'error', 'assert']) {
    consoleObject[method] = (...values) => write('stderr', `${format(...values)}\n`);
  }
  consoleObject.groupEnd = () => {};
  consoleObject.time = () => {};
  consoleObject.timeEnd = () => {};
  consoleObject.count = () => {};
  try { globalThis.console = consoleObject; } catch { /* ignore */ }

  const builtinNames = new Set(Module.builtinModules || []);
  function isBuiltinRequest(request) {
    if (typeof Module.isBuiltin === 'function') return Module.isBuiltin(request);
    if (request.startsWith('node:')) return builtinNames.has(request.slice(5));
    return builtinNames.has(request);
  }
  const BLOCKED = new Set([
    'child_process', 'cluster', 'worker_threads', 'module', 'vm',
    'net', 'tls', 'http', 'http2', 'https', 'dgram', 'dns', 'inspector',
    'repl', 'trace_events', 'wasi',
  ]);
  function safeRequire(request) {
    const text = String(request);
    const base = text.startsWith('node:') ? text.slice(5) : text;
    if (!isBuiltinRequest(text)) {
      const error = new Error(`Cannot find module '${text}' (iOS node M2a supports Node built-in modules only)`);
      error.code = 'MODULE_NOT_FOUND';
      throw error;
    }
    if (BLOCKED.has(base)) {
      const error = new Error(`Cannot load module '${text}': blocked in iOS node M2a (child_process/network/worker modules are not enabled)`);
      error.code = 'ERR_MODULE_BLOCKED';
      throw error;
    }
    return require(text);
  }
  safeRequire.resolve = (request) => require.resolve(String(request));
  safeRequire.cache = require.cache;

  post({ type: 'started' });
  process.on('uncaughtException', report);
  process.on('unhandledRejection', report);

  let userFunction;
  try {
    userFunction = vm.compileFunction(code, ['exports', 'require', 'module', '__filename', '__dirname'], { filename });
  } catch (error) {
    report(error);
    return;
  }

  // Node exits when the event loop drains; beforeExit fires after timers/microtasks.
  process.once('beforeExit', () => {
    if (finished) return;
    finish(Number.isFinite(process.exitCode) ? process.exitCode : 0);
  });

  try {
    const returned = userFunction.call(moduleObject.exports, moduleObject.exports, safeRequire, moduleObject, filename, dirname);
    if (returned && typeof returned.then === 'function') returned.then(undefined, report);
  } catch (error) {
    report(error);
  }
}

// ---------------------------------------------------------------------------
// Worker execution
// ---------------------------------------------------------------------------

async function executeInWorker(job) {
  let Worker = null;
  try {
    const module = await import('node:worker_threads');
    Worker = module.Worker ?? module.default?.Worker;
  } catch (error) {
    return { startFailed: error };
  }
  if (typeof Worker !== 'function') return { startFailed: new Error('Worker is not a constructor') };

  const source = `(${workerHarnessMain.toString()})();`;
  return await new Promise((resolve) => {
    let worker = null;
    let started = false;
    let settled = false;
    const signal = job.signal;
    const finalize = (outcome) => {
      if (settled) return;
      settled = true;
      signal?.removeEventListener('abort', onAbort);
      resolve(outcome);
    };
    const onAbort = () => {
      try { worker?.terminate(); } catch { /* ignore */ }
      finalize({ exitCode: 143, aborted: true });
    };
    if (signal?.aborted) { finalize({ exitCode: 143, aborted: true }); return; }
    signal?.addEventListener('abort', onAbort, { once: true });
    try {
      worker = new Worker(source, {
        eval: true,
        workerData: {
          code: job.code,
          filename: job.filename,
          dirname: job.dirname,
          argv: job.argv,
          env: job.env,
          cwd: job.cwd,
        },
      });
    } catch (error) {
      finalize({ startFailed: error });
      return;
    }
    worker.on('message', (message) => {
      if (!message || typeof message !== 'object') return;
      if (message.type === 'started') started = true;
      else if (message.type === 'output') {
        job.onOutput(message.stream === 'stderr' ? 'stderr' : 'stdout', String(message.text ?? ''));
      } else if (message.type === 'done') {
        try { worker.terminate(); } catch { /* ignore */ }
        finalize({ exitCode: Number.isFinite(message.exitCode) ? message.exitCode : 0 });
      }
    });
    worker.on('error', (error) => {
      if (!started) { finalize({ startFailed: error }); return; }
      job.onOutput('stderr', `${error?.stack ?? String(error)}\n`);
      finalize({ exitCode: 1 });
    });
    worker.on('exit', (code) => {
      if (settled) return;
      if (!started) finalize({ startFailed: new Error(`worker exited before start (code ${code})`) });
      else finalize({ exitCode: code ?? 0 });
    });
  });
}

// ---------------------------------------------------------------------------
// Same-thread fallback (only when Worker is unavailable or forced for tests).
// Supports synchronous CommonJS-style code and basic timers; no isolation,
// no preemptive abort during synchronous code beyond the vm timeout.
// ---------------------------------------------------------------------------

async function executeInFallback(job) {
  const { code, filename, dirname, argv, env, cwd, signal, onOutput } = job;
  const totalTimeoutMs = envNumber(env.HARNESS_IOS_NODE_FALLBACK_TIMEOUT_MS, DEFAULT_FALLBACK_TIMEOUT_MS);
  const syncTimeoutMs = Math.min(totalTimeoutMs, envNumber(env.HARNESS_IOS_NODE_SYNC_TIMEOUT_MS, DEFAULT_SYNC_TIMEOUT_MS));
  const timeouts = new Set();
  const intervals = new Set();
  const immediates = new Set();
  let finished = false;
  let exitCodeValue = 0;
  let finalExitCode = 0;
  let timedOut = false;
  let abortFlag = false;
  let idleResolve = null;
  let totalTimer = null;
  let abortListener = null;
  let abortResolve = null;

  const abortPromise = new Promise((resolve) => { abortResolve = resolve; });
  const hasPending = () => timeouts.size > 0 || intervals.size > 0 || immediates.size > 0;
  const clearTimers = () => {
    for (const handle of timeouts) clearTimeout(handle);
    for (const handle of intervals) clearInterval(handle);
    for (const handle of immediates) clearImmediate(handle);
    timeouts.clear();
    intervals.clear();
    immediates.clear();
  };
  const checkIdle = () => {
    if (idleResolve !== null && !hasPending()) {
      const resolve = idleResolve;
      idleResolve = null;
      resolve();
    }
  };
  const finish = (value) => {
    if (finished) return;
    finished = true;
    finalExitCode = Number.isFinite(value) ? Math.trunc(value) : 0;
    if (totalTimer !== null) clearTimeout(totalTimer);
    clearTimers();
    checkIdle();
  };
  const report = (error) => {
    if (finished) return;
    if (error && error.__hmExit === true) { finish(error.exitCode); return; }
    let text;
    try { text = error && typeof error.stack === 'string' ? error.stack : String(error); } catch { text = 'Error'; }
    onOutput('stderr', `${text}\n`);
    finish(1);
  };

  const writeChunk = (stream, chunk, encoding, callback) => {
    let text;
    if (typeof chunk === 'string') text = chunk;
    else if (chunk instanceof Uint8Array) text = Buffer.from(chunk).toString(typeof encoding === 'string' ? encoding : 'utf8');
    else text = String(chunk);
    onOutput(stream, text);
    if (typeof encoding === 'function') encoding();
    else if (typeof callback === 'function') callback();
    return true;
  };

  const scheduleTimeout = (callback, delay, ...args) => {
    if (typeof callback !== 'function') throw new TypeError('setTimeout callback must be a function');
    const handle = setTimeout(() => {
      timeouts.delete(handle);
      try { callback(...args); } catch (error) { report(error); }
      checkIdle();
    }, Math.max(0, Number(delay) || 0));
    timeouts.add(handle);
    return handle;
  };
  const scheduleInterval = (callback, delay, ...args) => {
    if (typeof callback !== 'function') throw new TypeError('setInterval callback must be a function');
    const handle = setInterval(() => {
      try { callback(...args); } catch (error) { report(error); }
    }, Math.max(1, Number(delay) || 0));
    intervals.add(handle);
    return handle;
  };
  const cancelTimer = (handle) => {
    if (handle === undefined || handle === null) return;
    timeouts.delete(handle);
    intervals.delete(handle);
    clearTimeout(handle);
    clearInterval(handle);
    checkIdle();
  };
  const scheduleImmediate = (callback, ...args) => {
    if (typeof callback !== 'function') throw new TypeError('setImmediate callback must be a function');
    const handle = setImmediate(() => {
      immediates.delete(handle);
      try { callback(...args); } catch (error) { report(error); }
      checkIdle();
    });
    immediates.add(handle);
    return handle;
  };
  const cancelImmediate = (handle) => {
    if (handle === undefined || handle === null) return;
    immediates.delete(handle);
    clearImmediate(handle);
    checkIdle();
  };

  const processStub = {
    argv: argv.slice(),
    env: { ...env },
    version: process.version,
    versions: { ...process.versions },
    platform: process.platform,
    arch: process.arch,
    pid: process.pid,
    cwd: () => cwd,
    get exitCode() { return exitCodeValue; },
    set exitCode(value) { exitCodeValue = value; },
    exit: (value) => {
      throw Object.assign(new Error('process.exit'), {
        __hmExit: true,
        exitCode: value === undefined ? (Number.isFinite(exitCodeValue) ? exitCodeValue : 0) : (Number(value) || 0),
      });
    },
    stdout: { write: (chunk, encoding, callback) => writeChunk('stdout', chunk, encoding, callback) },
    stderr: { write: (chunk, encoding, callback) => writeChunk('stderr', chunk, encoding, callback) },
    nextTick: (callback, ...args) => {
      queueMicrotask(() => {
        try { callback(...args); } catch (error) { report(error); }
        checkIdle();
      });
    },
    hrtime: process.hrtime,
    uptime: () => process.uptime(),
    memoryUsage: () => process.memoryUsage(),
    emitWarning: (warning) => report(warning instanceof Error ? warning : new Error(String(warning))),
  };

  const format = (...values) => {
    try { return util.format(...values); } catch { return values.map(String).join(' '); }
  };
  const consoleObject = {};
  for (const method of ['log', 'info', 'debug', 'dir', 'dirxml', 'table', 'trace', 'group']) {
    consoleObject[method] = (...values) => onOutput('stdout', `${format(...values)}\n`);
  }
  for (const method of ['warn', 'error', 'assert']) {
    consoleObject[method] = (...values) => onOutput('stderr', `${format(...values)}\n`);
  }
  consoleObject.groupEnd = () => {};
  consoleObject.time = () => {};
  consoleObject.timeEnd = () => {};
  consoleObject.count = () => {};

  const moduleObject = { exports: {} };
  const sandbox = {
    console: consoleObject,
    process: processStub,
    Buffer,
    URL,
    URLSearchParams,
    TextEncoder,
    TextDecoder,
    atob,
    btoa,
    setTimeout: scheduleTimeout,
    clearTimeout: cancelTimer,
    setInterval: scheduleInterval,
    clearInterval: cancelTimer,
    setImmediate: scheduleImmediate,
    clearImmediate: cancelImmediate,
    queueMicrotask: (callback) => {
      queueMicrotask(() => {
        try { callback(); } catch (error) { report(error); }
        checkIdle();
      });
    },
    structuredClone: globalThis.structuredClone,
    __hm: {
      exports: moduleObject.exports,
      module: moduleObject,
      require: makeRequire(true),
      filename,
      dirname,
    },
  };
  const context = vm.createContext(sandbox);

  const onUnhandled = (reason) => report(reason);
  process.on('unhandledRejection', onUnhandled);
  if (signal !== undefined) {
    if (signal.aborted) {
      process.off('unhandledRejection', onUnhandled);
      return { exitCode: 143, aborted: true };
    }
    abortListener = () => {
      abortFlag = true;
      finish(143);
      abortResolve();
    };
    signal.addEventListener('abort', abortListener, { once: true });
  }

  totalTimer = setTimeout(() => {
    if (finished) return;
    timedOut = true;
    onOutput('stderr', `node: execution timed out after ${totalTimeoutMs}ms (same-thread fallback)\n`);
    finish(124);
  }, totalTimeoutMs);
  totalTimer.unref?.();

  const source = `(function (exports, require, module, __filename, __dirname) {\n${code}\n}).call(__hm.module.exports, __hm.exports, __hm.require, __hm.module, __hm.filename, __hm.dirname);`;
  try {
    const script = new vm.Script(source, { filename });
    const completion = script.runInContext(context, { timeout: syncTimeoutMs });
    if (completion && typeof completion.then === 'function') completion.then(undefined, report);
  } catch (error) {
    if (signal?.aborted) {
      abortFlag = true;
      finish(143);
    } else if (error?.code === 'ERR_SCRIPT_EXECUTION_TIMEOUT' || /Script execution timed out/i.test(String(error?.message))) {
      timedOut = true;
      onOutput('stderr', `node: execution timed out after ${syncTimeoutMs}ms (same-thread fallback)\n`);
      finish(124);
    } else {
      report(error);
    }
  }

  // Let already-queued microtasks run, then wait for tracked timers (abort/timeout aware).
  try {
    await Promise.resolve();
    await new Promise((resolve) => setImmediate(resolve));
    await Promise.resolve();
    while (!finished && hasPending() && !abortFlag) {
      await Promise.race([
        new Promise((resolve) => { idleResolve = resolve; }),
        abortPromise,
      ]);
      await Promise.resolve();
    }
    await new Promise((resolve) => setImmediate(resolve));
  } finally {
    if (totalTimer !== null) clearTimeout(totalTimer);
    clearTimers();
    if (abortListener !== null) signal?.removeEventListener('abort', abortListener);
    process.off('unhandledRejection', onUnhandled);
  }

  if (abortFlag || signal?.aborted) return { exitCode: 143, aborted: true };
  if (finished) return { exitCode: finalExitCode, timedOut };
  const codeValue = Number.isFinite(exitCodeValue) ? Math.trunc(exitCodeValue) : 0;
  return { exitCode: codeValue & 0xff, timedOut: false };
}

// ---------------------------------------------------------------------------
// Command entry
// ---------------------------------------------------------------------------

export async function runNodeCli(args, ctx) {
  try {
    const parsed = parseNodeArgs(Array.isArray(args) ? args : []);
    if (parsed.kind === 'error') {
      return { stdout: '', stderr: `node: ${parsed.message}\n`, exitCode: parsed.exitCode ?? 2 };
    }
    const capability = await capabilityFor(ctx);
    logCapabilityOnce(capability);
    if (parsed.kind === 'version') return { stdout: `${process.version}\n`, stderr: '', exitCode: 0 };
    if (parsed.kind === 'probe') return { stdout: `${capabilityText(capability)}\n`, stderr: '', exitCode: 0 };

    const hostCwd = hostPathFromVirtual(ctx?.cwd ?? '/');
    let code;
    let filename;
    let dirname;
    let argv;
    const rest = parsed.rest ?? [];
    if (parsed.kind === 'eval' || parsed.kind === 'print') {
      code = parsed.kind === 'print' ? `console.log((\n${parsed.evalCode}\n));` : parsed.evalCode;
      filename = '[eval]';
      dirname = hostCwd;
      argv = [process.execPath, ...rest];
    } else if (parsed.script !== null && parsed.script !== '-') {
      const virtualScript = virtualPathFromHostArgument(parsed.script);
      const resolvedVirtual = path.posix.resolve(ctx?.cwd ?? '/', virtualScript);
      try {
        code = await ctx.fs.readFile(resolvedVirtual);
      } catch {
        return { stdout: '', stderr: `node: cannot find module '${parsed.script}'\n`, exitCode: 1 };
      }
      filename = hostPathFromVirtual(resolvedVirtual);
      dirname = path.dirname(filename);
      argv = [process.execPath, filename, ...rest];
    } else {
      let stdinText = '';
      try { stdinText = Buffer.from(String(ctx?.stdin ?? ''), 'latin1').toString('utf8'); } catch { stdinText = ''; }
      code = stdinText;
      filename = '[stdin]';
      dirname = hostCwd;
      argv = [process.execPath, ...rest];
    }

    const env = shellEnvObject(ctx);
    const stdoutBuffer = new TailBuffer(OUTPUT_LIMIT_BYTES);
    const stderrBuffer = new TailBuffer(OUTPUT_LIMIT_BYTES);
    const job = {
      code,
      filename,
      dirname,
      argv,
      env,
      cwd: hostCwd,
      signal: ctx?.signal,
      onOutput: (stream, text) => (stream === 'stderr' ? stderrBuffer : stdoutBuffer).push(text),
    };

    let outcome = null;
    if (capability.useWorker) {
      outcome = await executeInWorker(job);
      if (outcome && outcome.startFailed) {
        try {
          process.stderr.write(`[ios-node] worker start failed (${errorBrief(outcome.startFailed)}); using thread-fallback\n`);
        } catch { /* ignore */ }
        outcome = null;
      }
    }
    if (outcome === null) outcome = await executeInFallback(job);

    let stdout = stdoutBuffer.toString();
    let stderr = stderrBuffer.toString();
    if (stdoutBuffer.lossy) stderr += `[node stdout truncated to last ${OUTPUT_LIMIT_BYTES} bytes]\n`;
    if (stderrBuffer.lossy) stderr += `[node stderr truncated to last ${OUTPUT_LIMIT_BYTES} bytes]\n`;
    if (outcome.aborted) return { stdout, stderr, exitCode: 143 };
    return { stdout, stderr, exitCode: Number.isFinite(outcome.exitCode) ? outcome.exitCode : 0 };
  } catch (error) {
    let message;
    try { message = error?.stack ?? String(error); } catch { message = 'Error'; }
    return { stdout: '', stderr: `node: internal error: ${message}\n`, exitCode: 1 };
  }
}

export { parseNodeArgs };
