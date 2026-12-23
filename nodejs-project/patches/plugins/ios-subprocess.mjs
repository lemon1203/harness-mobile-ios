// ctx.subprocess provider for iOS: no process is ever forked. Shell
// invocations prepared by ios-sandbox.mjs (or by the official bash executor)
// are interpreted in-process by just-bash over the real filesystem view built
// in ios-runtime/shell.mjs. Commands run to completion (M1 does not stream
// partial output); abort/timeout stops the interpreter at its next statement
// boundary and settles as {exitCode: null, signal: 'SIGTERM'}.
import fs from 'node:fs';
import path from 'node:path';
import { PassThrough } from 'node:stream';
import { loadOfficial } from './ios-runtime/official.mjs';
import { IOS_RG_PATH, runRipgrepSearch } from './ios-runtime/rg-tools.mjs';
import {
  COMMAND_NAMES,
  CONFINE,
  SHELL_BUILTINS,
  argvToScript,
  createInterpreter,
  createShellFs,
  normalizeEnv,
  planArgv,
  virtualPath,
} from './ios-runtime/shell.mjs';

const { SubprocessRuntime, SubprocessExecutableNotFoundError, scrubbedParentEnv } = await loadOfficial(
  '@deepseek-ai/dsh-subprocess',
);

/**
 * Offset-addressed, byte-bounded tail buffer for one collected stream.
 * Independent readers never consume each other; a reader that starts before
 * the retained window learns the read was lossy.
 */
export class OutputCollector {
  constructor(maxBytes) {
    const limit = Number.isFinite(maxBytes) ? Math.floor(maxBytes) : 0;
    this.maxBytes = Math.max(0, limit);
    this.chunks = [];
    this.bytes = 0;
    this.total = 0;
  }
  push(chunk) {
    const buffer = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
    if (buffer.length === 0) return;
    this.chunks.push(buffer);
    this.bytes += buffer.length;
    this.total += buffer.length;
    while (this.bytes > this.maxBytes && this.chunks.length > 0) {
      const excess = this.bytes - this.maxBytes;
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
  readFrom(fromByte) {
    const requested = Number.isFinite(fromByte) ? Math.max(0, Math.floor(fromByte)) : 0;
    const windowStart = this.total - this.bytes;
    const retained = Buffer.concat(this.chunks);
    const lossy = requested < windowStart;
    const slice = lossy ? retained : retained.subarray(Math.max(0, requested - windowStart));
    return { text: slice.toString('utf8'), nextOffset: this.total, lossy };
  }
}

function createOutputSink(mode, inherit) {
  if (mode === 'pipe') {
    const stream = new PassThrough();
    return { stream, write: (chunk) => stream.write(chunk), end: () => stream.end() };
  }
  if (mode === 'inherit') {
    return { write: (chunk) => inherit.write(chunk), end: () => {} };
  }
  if (mode !== null && typeof mode === 'object') {
    const collector = new OutputCollector(mode.maxBytes);
    return { collector, write: (chunk) => collector.push(chunk), end: () => {} };
  }
  return { write: () => {}, end: () => {} };
}

function createInput(mode) {
  if (mode !== null && typeof mode === 'object') {
    const data = mode.data;
    const text = typeof data === 'string'
      ? data
      : data instanceof Uint8Array ? Buffer.from(data).toString('utf8') : '';
    return { text: Promise.resolve(text) };
  }
  if (mode === 'pipe') {
    const stream = new PassThrough();
    const chunks = [];
    stream.on('data', (chunk) => chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk)));
    const text = new Promise((resolve) => {
      stream.once('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
      stream.once('error', () => resolve(''));
    });
    return { stream, text };
  }
  return { text: Promise.resolve('') };
}

function abortWaiter(signal) {
  let cleanup = () => {};
  const promise = new Promise((resolve) => {
    if (signal.aborted) return resolve(undefined);
    const onAbort = () => resolve(undefined);
    signal.addEventListener('abort', onAbort, { once: true });
    cleanup = () => signal.removeEventListener('abort', onAbort);
  });
  return { promise, cleanup };
}

function parseConfinedArgv(argv) {
  if (!Array.isArray(argv) || argv.length === 0) throw new TypeError('ios-subprocess: argv must be a non-empty array');
  if (argv[0] !== CONFINE) return { writable: undefined, inner: argv };
  const separator = argv.indexOf('--');
  if (separator < 1) throw new TypeError('ios-subprocess: confined argv is missing the "--" separator');
  const writable = [];
  for (let index = 1; index < separator; index += 2) {
    if (argv[index] !== '--write' || index + 1 >= separator) {
      throw new TypeError(`ios-subprocess: malformed confined argv near ${JSON.stringify(argv[index])}`);
    }
    writable.push(String(argv[index + 1]));
  }
  const inner = argv.slice(separator + 1);
  if (inner.length === 0) throw new TypeError('ios-subprocess: confined argv has no command');
  return { writable, inner };
}

function makeHandle({ input, out, err, abort, done }) {
  return {
    ...(input?.stream ? { stdin: input.stream } : {}),
    ...(out.stream ? { stdout: out.stream } : {}),
    ...(err.stream ? { stderr: err.stream } : {}),
    collected: {
      ...(out.collector ? { stdout: out.collector } : {}),
      ...(err.collector ? { stderr: err.collector } : {}),
    },
    done,
    terminate: () => abort.abort(),
    waitForExit: (signal) => new Promise((resolve) => {
      if (signal?.aborted) return resolve(false);
      let settled = false;
      const finish = (value) => {
        if (settled) return;
        settled = true;
        signal?.removeEventListener('abort', onAbort);
        resolve(value);
      };
      const onAbort = () => finish(false);
      signal?.addEventListener('abort', onAbort, { once: true });
      done.then(() => finish(true), () => finish(true));
    }),
  };
}

export class IosSubprocessRuntime extends SubprocessRuntime {
  running = new Set();

  constructor(ctx) {
    super(ctx);
    ctx.effect(() => () => this.disposeAll(), 'ios subprocess teardown');
  }

  async disposeAll() {
    const handles = [...this.running];
    for (const handle of handles) handle.terminate();
    await Promise.allSettled(handles.map((handle) => handle.done));
  }

  async resolveExecutable(command, env, signal) {
    signal?.throwIfAborted?.();
    const normalized = String(command).replace(/\\/g, '/');
    const base = normalized.slice(normalized.lastIndexOf('/') + 1);
    if (normalized.includes('/') && !normalized.startsWith('/')) {
      throw new SubprocessExecutableNotFoundError(`relative executable path is not supported: ${command}`);
    }
    if (COMMAND_NAMES.has(base) || SHELL_BUILTINS.has(base)) return `/bin/${base}`;
    throw new SubprocessExecutableNotFoundError(`${base}: command not found on iOS (in-process shell)`);
  }

  async terminalEnvironment(signal) {
    signal?.throwIfAborted?.();
    return { platform: 'posix', defaultShell: '/bin/bash' };
  }

  async spawnTerminal() {
    const error = new Error('ios-subprocess: terminals (PTY) are not available on iOS; M1 runs non-interactive shell commands only');
    error.code = 'SUBPROCESS_PTY_UNAVAILABLE';
    throw error;
  }

  spawn(spec) {
    if (spec.signal?.aborted) throw spec.signal.reason ?? new Error('aborted');
    // Official glob/grep resolve @vscode/ripgrep to this virtual executable
    // (main.mjs hook -> shims/ripgrep-ios.mjs). They spawn it unconfined by
    // design; it runs our read-only, in-process search instead of a binary.
    if (Array.isArray(spec.argv) && spec.argv[0] === IOS_RG_PATH) return this.spawnRipgrepSearch(spec);
    const { writable, inner } = parseConfinedArgv(spec.argv);
    const plan = planArgv(inner);

    const env = normalizeEnv({ ...scrubbedParentEnv(), ...spec.env });
    // Match the canonical spelling the sandbox policy's writableRoots() uses
    // (e.g. /private/var vs /var on iOS, long vs 8.3 names on Windows), so
    // the session cwd lands inside its read-write mount.
    let hostCwd = spec.cwd ?? process.cwd();
    try { hostCwd = fs.realpathSync.native(hostCwd); } catch { /* keep configured path */ }
    const virtualCwd = virtualPath(hostCwd);
    const fsView = createShellFs(writable);

    const stdio = spec.stdio ?? { stdin: 'ignore', stdout: 'ignore', stderr: 'ignore' };
    const input = createInput(stdio.stdin);
    const out = createOutputSink(stdio.stdout, process.stdout);
    const err = createOutputSink(stdio.stderr, process.stderr);

    const abort = new AbortController();
    const onAbort = () => abort.abort();
    spec.signal?.addEventListener('abort', onAbort, { once: true });

    const abortedOutcome = { exitCode: null, signal: 'SIGTERM' };

    const done = (async () => {
      try {
        const waiter = abortWaiter(abort.signal);
        const stdinText = await Promise.race([input.text, waiter.promise]);
        waiter.cleanup();
        if (abort.signal.aborted || stdinText === undefined) return abortedOutcome;

        let script;
        if (plan.kind === 'script') script = plan.script;
        else if (plan.kind === 'argv') script = argvToScript(plan.argv);
        else if (plan.kind === 'stdin') script = stdinText;
        else {
          const scriptFile = path.posix.resolve(virtualCwd, plan.file);
          try {
            script = await fsView.readFile(scriptFile);
          } catch (error) {
            err.write(Buffer.from(`bash: ${plan.file}: ${error?.code === 'ENOENT' ? 'No such file or directory' : (error?.message ?? String(error))}\n`));
            return { exitCode: 127, signal: null };
          }
        }
        if (abort.signal.aborted) return abortedOutcome;

        const interpreter = createInterpreter(fsView, virtualCwd, env);
        const result = await interpreter.exec(script, {
          cwd: virtualCwd,
          env,
          replaceEnv: true,
          rawScript: true,
          ...(plan.kind === 'stdin' ? {} : { stdin: stdinText }),
          signal: abort.signal,
        });
        out.write(Buffer.from(result.stdout ?? ''));
        err.write(Buffer.from(result.stderr ?? ''));
        if (abort.signal.aborted) return abortedOutcome;
        return { exitCode: typeof result.exitCode === 'number' ? result.exitCode : 1, signal: null };
      } catch (error) {
        if (abort.signal.aborted) return abortedOutcome;
        err.write(Buffer.from(`${error?.message ?? String(error)}\n`));
        return { exitCode: error?.code === 'EROFS' || error?.code === 'EACCES' ? 1 : 127, signal: null };
      } finally {
        out.end();
        err.end();
        spec.signal?.removeEventListener('abort', onAbort);
      }
    })();

    const handle = makeHandle({ input, out, err, abort, done });
    this.running.add(handle);
    done.then(() => this.running.delete(handle), () => this.running.delete(handle));
    return handle;
  }

  /** In-process read-only rg for the official glob/grep search tools (M1.1). */
  spawnRipgrepSearch(spec) {
    const stdio = spec.stdio ?? { stdout: 'ignore', stderr: 'ignore' };
    const out = createOutputSink(stdio.stdout, process.stdout);
    const err = createOutputSink(stdio.stderr, process.stderr);
    const abort = new AbortController();
    const onAbort = () => abort.abort();
    spec.signal?.addEventListener('abort', onAbort, { once: true });
    const abortedOutcome = { exitCode: null, signal: 'SIGTERM' };
    let hostCwd = spec.cwd ?? process.cwd();
    try { hostCwd = fs.realpathSync.native(hostCwd); } catch { /* keep configured path */ }

    const done = (async () => {
      try {
        const result = await runRipgrepSearch(spec.argv.slice(1), {
          stdout: (text) => out.write(Buffer.from(text, 'utf8')),
          stderr: (text) => err.write(Buffer.from(text, 'utf8')),
        }, { cwd: hostCwd, signal: abort.signal });
        if (abort.signal.aborted) return abortedOutcome;
        return { exitCode: result.exitCode, signal: null };
      } catch (error) {
        if (abort.signal.aborted) return abortedOutcome;
        const message = String(error?.message ?? error);
        err.write(Buffer.from(message.startsWith('rg: ') ? `${message}\n` : `rg: ${message}\n`, 'utf8'));
        return { exitCode: 2, signal: null };
      } finally {
        out.end();
        err.end();
        spec.signal?.removeEventListener('abort', onAbort);
      }
    })();

    const handle = makeHandle({ input: undefined, out, err, abort, done });
    this.running.add(handle);
    done.then(() => this.running.delete(handle), () => this.running.delete(handle));
    return handle;
  }
}

export default IosSubprocessRuntime;
