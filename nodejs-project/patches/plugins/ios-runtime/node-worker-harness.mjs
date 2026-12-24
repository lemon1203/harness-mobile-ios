// Worker-thread harness for the iOS node command (M2a/M2b). It is shipped as
// source via Function.prototype.toString() and evaluated in a worker_threads
// Worker, so it must stay self-contained (no references to module scope).
//
// M2b additions:
//  - controlled process.cwd()/chdir + fs/fs.promises wrappers that resolve
//    relative paths against the shell cwd and reject writes outside the
//    policy's writable roots with EROFS;
//  - restricted child_process (execSync/spawnSync + async exec/spawn) whose
//    commands are executed by the host through the same confined just-bash
//    runtime (worker -> MessagePort RPC -> host interpreter);
//  - local CommonJS require('./x.js') support; dynamic import() stays blocked.
export function workerHarnessMain() {
  const { parentPort, workerData, receiveMessageOnPort } = require('node:worker_threads');
  const vm = require('node:vm');
  const util = require('node:util');
  const Module = require('node:module');
  const path = require('node:path');
  const rawFs = require('node:fs');
  const { EventEmitter } = require('node:events');
  const { fileURLToPath } = require('node:url');
  const { code, filename, dirname, argv, env, cwd, writableRoots, syncPort, asyncPort } = workerData;
  let currentCwd = cwd;
  const moduleObject = { exports: {} };
  let finished = false;
  let rpcSeq = 0;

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
    if (finished) return;
    if (error instanceof ExitSignal) { finish(error.exitCode); return; }
    let text;
    try { text = error && typeof error.stack === 'string' ? error.stack : String(error); } catch { text = 'Error'; }
    write('stderr', `${text}\n`);
    finish(1);
  }
  function errorStackText(error) {
    try { return error && typeof error.stack === 'string' ? error.stack : String(error); } catch { return 'Error'; }
  }

  // -------------------------------------------------------------------------
  // Controlled cwd + fs wrappers (relative paths + writable-root fence)
  // -------------------------------------------------------------------------

  const allowedRoots = writableRoots === null
    ? null
    : (Array.isArray(writableRoots) ? writableRoots.map((root) => path.resolve(String(root))) : []);
  const isWindows = process.platform === 'win32';

  function comparablePath(value) {
    const resolved = path.resolve(value);
    return isWindows ? resolved.toLowerCase() : resolved;
  }
  function isInside(parent, child) {
    const parentValue = comparablePath(parent);
    const childValue = comparablePath(child);
    if (childValue === parentValue) return true;
    const prefix = parentValue.endsWith(path.sep) ? parentValue : parentValue + path.sep;
    return childValue.startsWith(prefix);
  }
  function nearestExistingCanonical(target) {
    let current = path.resolve(target);
    const suffix = [];
    for (;;) {
      try {
        const real = typeof rawFs.realpathSync.native === 'function' ? rawFs.realpathSync.native(current) : rawFs.realpathSync(current);
        return suffix.length === 0 ? real : path.join(real, ...suffix.reverse());
      } catch {
        const parent = path.dirname(current);
        if (parent === current) return path.resolve(target);
        suffix.push(path.basename(current));
        current = parent;
      }
    }
  }
  function assertWritablePath(target, operation) {
    if (typeof target !== 'string') return; // fd or undefined (e.g. options.fd)
    if (allowedRoots === null) return; // danger-full-access
    const canonical = nearestExistingCanonical(target);
    if (allowedRoots.some((root) => isInside(root, canonical))) return;
    const error = new Error(`EROFS: read-only file system, ${operation} '${path.resolve(target)}'`);
    error.code = 'EROFS';
    throw error;
  }
  // Removing or renaming a directory entry affects only its parent directory.
  // Canonicalizing the entry itself would follow a symlink that points outside
  // the writable roots and wrongly forbid deleting/moving that link (the link
  // target itself is untouched). Paths *through* a symlinked directory still
  // canonicalize the parent and are denied when it escapes.
  function assertWritableEntryPath(target, operation) {
    if (typeof target !== 'string') return;
    if (allowedRoots === null) return; // danger-full-access
    const resolved = path.resolve(target);
    const canonical = path.join(nearestExistingCanonical(path.dirname(resolved)), path.basename(resolved));
    if (allowedRoots.some((root) => isInside(root, canonical))) return;
    const error = new Error(`EROFS: read-only file system, ${operation} '${resolved}'`);
    error.code = 'EROFS';
    throw error;
  }
  function resolveUserPath(value) {
    if (typeof value === 'number') return value;
    if (Buffer.isBuffer(value)) value = value.toString();
    if (value && typeof value === 'object' && value.protocol === 'file:') {
      try { value = fileURLToPath(value); } catch { /* let the fs call report it */ }
    }
    if (typeof value !== 'string') return value;
    return path.resolve(currentCwd, value);
  }
  const fsConstants = rawFs.constants || {};
  const WRITE_FLAG_BITS = (fsConstants.O_WRONLY || 0) | (fsConstants.O_RDWR || 0) | (fsConstants.O_CREAT || 0) | (fsConstants.O_TRUNC || 0) | (fsConstants.O_APPEND || 0);
  function flagsNeedWrite(flags) {
    if (typeof flags === 'string') return /[wa+x]/.test(flags);
    if (typeof flags === 'number') return (flags & WRITE_FLAG_BITS) !== 0;
    return false;
  }

  const fsShim = Object.create(rawFs);
  const rawPromises = rawFs.promises || require('node:fs/promises');
  const promisesShim = Object.create(rawPromises);

  function wrapFsSyncRead(target, name) {
    const raw = rawFs[name];
    if (typeof raw !== 'function') return;
    target[name] = function wrappedFsRead(first, ...rest) {
      return raw.call(rawFs, resolveUserPath(first), ...rest);
    };
  }
  function wrapFsSyncWrite(target, name) {
    const raw = rawFs[name];
    if (typeof raw !== 'function') return;
    target[name] = function wrappedFsWrite(first, ...rest) {
      const resolved = resolveUserPath(first);
      assertWritablePath(resolved, name);
      return raw.call(rawFs, resolved, ...rest);
    };
  }
  for (const name of ['readFileSync', 'existsSync', 'statSync', 'lstatSync', 'readdirSync', 'readlinkSync', 'opendirSync', 'statfsSync', 'createReadStream']) {
    wrapFsSyncRead(fsShim, name);
  }
  if (typeof rawFs.realpathSync === 'function') {
    fsShim.realpathSync = function wrappedRealpathSync(first, ...rest) {
      return rawFs.realpathSync(resolveUserPath(first), ...rest);
    };
    if (typeof rawFs.realpathSync.native === 'function') {
      fsShim.realpathSync.native = function wrappedRealpathSyncNative(first, ...rest) {
        return rawFs.realpathSync.native(resolveUserPath(first), ...rest);
      };
    }
  }
  for (const name of ['writeFileSync', 'appendFileSync', 'mkdirSync', 'truncateSync', 'chmodSync', 'lchmodSync', 'chownSync', 'lchownSync', 'utimesSync', 'lutimesSync', 'mkdtempSync']) {
    wrapFsSyncWrite(fsShim, name);
  }
  for (const name of ['rmSync', 'rmdirSync', 'unlinkSync']) {
    const raw = rawFs[name];
    if (typeof raw !== 'function') continue;
    fsShim[name] = function wrappedFsEntryWrite(first, ...rest) {
      const resolved = resolveUserPath(first);
      assertWritableEntryPath(resolved, name);
      return raw.call(rawFs, resolved, ...rest);
    };
  }
  if (typeof rawFs.accessSync === 'function') {
    fsShim.accessSync = function wrappedAccessSync(first, mode, ...rest) {
      const resolved = resolveUserPath(first);
      if (typeof mode === 'number' && (mode & (fsConstants.W_OK || 0)) !== 0) assertWritablePath(resolved, 'access');
      return mode === undefined ? rawFs.accessSync(resolved, ...rest) : rawFs.accessSync(resolved, mode, ...rest);
    };
  }
  if (typeof rawFs.createWriteStream === 'function') {
    fsShim.createWriteStream = function wrappedCreateWriteStream(first, ...rest) {
      const resolved = resolveUserPath(first);
      assertWritablePath(resolved, 'createWriteStream');
      return rawFs.createWriteStream(resolved, ...rest);
    };
  }
  fsShim.openSync = function wrappedOpenSync(first, flags, ...rest) {
    const resolved = resolveUserPath(first);
    if (flagsNeedWrite(flags)) assertWritablePath(resolved, 'open');
    return rawFs.openSync(resolved, flags, ...rest);
  };
  fsShim.open = function wrappedOpen(first, flags, ...rest) {
    const resolved = resolveUserPath(first);
    if (flagsNeedWrite(flags)) assertWritablePath(resolved, 'open');
    return rawFs.open(resolved, flags, ...rest);
  };
  fsShim.copyFileSync = function wrappedCopyFileSync(source, destination, ...rest) {
    const from = resolveUserPath(source);
    const to = resolveUserPath(destination);
    assertWritablePath(to, 'copyFile');
    return rawFs.copyFileSync(from, to, ...rest);
  };
  fsShim.cpSync = function wrappedCpSync(source, destination, ...rest) {
    const from = resolveUserPath(source);
    const to = resolveUserPath(destination);
    assertWritablePath(to, 'cp');
    return rawFs.cpSync(from, to, ...rest);
  };
  fsShim.renameSync = function wrappedRenameSync(source, destination, ...rest) {
    const from = resolveUserPath(source);
    const to = resolveUserPath(destination);
    assertWritableEntryPath(from, 'rename');
    assertWritableEntryPath(to, 'rename');
    return rawFs.renameSync(from, to, ...rest);
  };
  fsShim.symlinkSync = function wrappedSymlinkSync(targetPath, linkPath, ...rest) {
    const link = resolveUserPath(linkPath);
    assertWritablePath(link, 'symlink');
    return rawFs.symlinkSync(targetPath, link, ...rest);
  };
  fsShim.linkSync = function wrappedLinkSync(existingPath, newPath, ...rest) {
    const existing = resolveUserPath(existingPath);
    const created = resolveUserPath(newPath);
    // A hard link is a second name for the *same inode*: linking a file that
    // lives outside the writable roots would let a later write through the
    // in-workspace name modify it (unlike symlinks, there is no path to
    // re-check). Both names must therefore be inside the writable roots.
    assertWritablePath(existing, 'link');
    assertWritablePath(created, 'link');
    return rawFs.linkSync(existing, created, ...rest);
  };

  function wrapFsCallbackRead(name) {
    const raw = rawFs[name];
    if (typeof raw !== 'function') return;
    fsShim[name] = function wrappedCallbackRead(first, ...rest) {
      return raw.call(rawFs, resolveUserPath(first), ...rest);
    };
  }
  function wrapFsCallbackWrite(name) {
    const raw = rawFs[name];
    if (typeof raw !== 'function') return;
    fsShim[name] = function wrappedCallbackWrite(first, ...rest) {
      const resolved = resolveUserPath(first);
      assertWritablePath(resolved, name);
      return raw.call(rawFs, resolved, ...rest);
    };
  }
  for (const name of ['readFile', 'readdir', 'stat', 'lstat', 'opendir', 'readlink']) wrapFsCallbackRead(name);
  for (const name of ['writeFile', 'appendFile', 'mkdir', 'truncate', 'chmod', 'lchmod', 'chown', 'lchown', 'utimes', 'lutimes', 'mkdtemp']) wrapFsCallbackWrite(name);
  for (const name of ['rm', 'rmdir', 'unlink']) {
    const raw = rawFs[name];
    if (typeof raw !== 'function') continue;
    fsShim[name] = function wrappedCallbackEntryWrite(first, ...rest) {
      const resolved = resolveUserPath(first);
      assertWritableEntryPath(resolved, name);
      return raw.call(rawFs, resolved, ...rest);
    };
  }
  if (typeof rawFs.realpath === 'function') {
    fsShim.realpath = function wrappedRealpath(first, ...rest) {
      return rawFs.realpath(resolveUserPath(first), ...rest);
    };
    if (typeof rawFs.realpath.native === 'function') {
      fsShim.realpath.native = function wrappedRealpathCallbackNative(first, ...rest) {
        return rawFs.realpath.native(resolveUserPath(first), ...rest);
      };
    }
  }
  if (typeof rawFs.access === 'function') {
    fsShim.access = function wrappedAccess(first, mode, ...rest) {
      const resolved = resolveUserPath(first);
      if (typeof mode === 'number') {
        if ((mode & (fsConstants.W_OK || 0)) !== 0) assertWritablePath(resolved, 'access');
        return rawFs.access(resolved, mode, ...rest);
      }
      return rawFs.access(resolved, mode, ...rest);
    };
  }
  if (typeof rawFs.exists === 'function') {
    fsShim.exists = function wrappedExists(first, callback) {
      return rawFs.exists(resolveUserPath(first), callback);
    };
  }
  for (const name of ['copyFile', 'cp']) {
    const raw = rawFs[name];
    if (typeof raw !== 'function') continue;
    fsShim[name] = function wrappedCopy(source, destination, ...rest) {
      const from = resolveUserPath(source);
      const to = resolveUserPath(destination);
      assertWritablePath(to, name);
      return raw.call(rawFs, from, to, ...rest);
    };
  }
  fsShim.rename = function wrappedRename(source, destination, ...rest) {
    const from = resolveUserPath(source);
    const to = resolveUserPath(destination);
    assertWritableEntryPath(from, 'rename');
    assertWritableEntryPath(to, 'rename');
    return rawFs.rename(from, to, ...rest);
  };
  fsShim.symlink = function wrappedSymlink(targetPath, linkPath, ...rest) {
    const link = resolveUserPath(linkPath);
    assertWritablePath(link, 'symlink');
    return rawFs.symlink(targetPath, link, ...rest);
  };
  fsShim.link = function wrappedLink(existingPath, newPath, ...rest) {
    const existing = resolveUserPath(existingPath);
    const created = resolveUserPath(newPath);
    assertWritablePath(existing, 'link');
    assertWritablePath(created, 'link');
    return rawFs.link(existing, created, ...rest);
  };

  function wrapPromiseRead(name) {
    const raw = rawPromises[name];
    if (typeof raw !== 'function') return;
    promisesShim[name] = function wrappedPromiseRead(first, ...rest) {
      return raw.call(rawPromises, resolveUserPath(first), ...rest);
    };
  }
  function wrapPromiseWrite(name) {
    const raw = rawPromises[name];
    if (typeof raw !== 'function') return;
    promisesShim[name] = function wrappedPromiseWrite(first, ...rest) {
      const resolved = resolveUserPath(first);
      assertWritablePath(resolved, name);
      return raw.call(rawPromises, resolved, ...rest);
    };
  }
  for (const name of ['readFile', 'readdir', 'stat', 'lstat', 'opendir', 'readlink', 'realpath']) wrapPromiseRead(name);
  for (const name of ['writeFile', 'appendFile', 'mkdir', 'truncate', 'chmod', 'lchmod', 'chown', 'lchown', 'utimes', 'lutimes', 'mkdtemp']) wrapPromiseWrite(name);
  for (const name of ['rm', 'rmdir', 'unlink']) {
    const raw = rawPromises[name];
    if (typeof raw !== 'function') continue;
    promisesShim[name] = function wrappedPromiseEntryWrite(first, ...rest) {
      const resolved = resolveUserPath(first);
      assertWritableEntryPath(resolved, name);
      return raw.call(rawPromises, resolved, ...rest);
    };
  }
  if (typeof rawPromises.open === 'function') {
    promisesShim.open = function wrappedPromiseOpen(first, flags, ...rest) {
      const resolved = resolveUserPath(first);
      if (flagsNeedWrite(flags)) assertWritablePath(resolved, 'open');
      return rawPromises.open(resolved, flags, ...rest);
    };
  }
  if (typeof rawPromises.access === 'function') {
    promisesShim.access = function wrappedPromiseAccess(first, mode) {
      const resolved = resolveUserPath(first);
      if (typeof mode === 'number' && (mode & (fsConstants.W_OK || 0)) !== 0) assertWritablePath(resolved, 'access');
      return rawPromises.access(resolved, mode);
    };
  }
  for (const name of ['copyFile', 'cp']) {
    const raw = rawPromises[name];
    if (typeof raw !== 'function') continue;
    promisesShim[name] = function wrappedPromiseCopy(source, destination, ...rest) {
      const from = resolveUserPath(source);
      const to = resolveUserPath(destination);
      assertWritablePath(to, name);
      return raw.call(rawPromises, from, to, ...rest);
    };
  }
  if (typeof rawPromises.rename === 'function') {
    promisesShim.rename = function wrappedPromiseRename(source, destination) {
      const from = resolveUserPath(source);
      const to = resolveUserPath(destination);
      assertWritableEntryPath(from, 'rename');
      assertWritableEntryPath(to, 'rename');
      return rawPromises.rename(from, to);
    };
  }
  if (typeof rawPromises.symlink === 'function') {
    promisesShim.symlink = function wrappedPromiseSymlink(targetPath, linkPath, ...rest) {
      const link = resolveUserPath(linkPath);
      assertWritablePath(link, 'symlink');
      return rawPromises.symlink(targetPath, link, ...rest);
    };
  }
  if (typeof rawPromises.link === 'function') {
    promisesShim.link = function wrappedPromiseLink(existingPath, newPath) {
      const existing = resolveUserPath(existingPath);
      const created = resolveUserPath(newPath);
      assertWritablePath(existing, 'link');
      assertWritablePath(created, 'link');
      return rawPromises.link(existing, created);
    };
  }
  Object.defineProperty(fsShim, 'promises', { value: promisesShim, enumerable: true, configurable: true, writable: true });

  // -------------------------------------------------------------------------
  // Restricted child_process: worker -> parent RPC -> confined just-bash
  // -------------------------------------------------------------------------

  let childProcessModule = null;
  function syncRpc(request) {
    if (!syncPort || typeof SharedArrayBuffer !== 'function' || typeof Atomics !== 'object'
      || typeof Atomics.wait !== 'function' || typeof receiveMessageOnPort !== 'function') {
      const error = new Error('child_process sync API is unavailable: worker sync RPC (SharedArrayBuffer/Atomics/receiveMessageOnPort) is not supported on this runtime');
      error.code = 'ENOTSUP';
      throw error;
    }
    const control = new Int32Array(new SharedArrayBuffer(16));
    Atomics.store(control, 0, 0);
    const id = `s${++rpcSeq}`;
    syncPort.postMessage({ type: 'execSync', id, request, control: control.buffer });
    Atomics.wait(control, 0, 0);
    let packet;
    let spins = 0;
    while ((packet = receiveMessageOnPort(syncPort)) === undefined) {
      if (++spins > 2000) {
        const error = new Error('child_process sync RPC timed out waiting for host result');
        error.code = 'ETIMEDOUT';
        throw error;
      }
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 5);
    }
    const message = packet && packet.message;
    if (!message || message.id !== id) {
      const error = new Error('child_process sync RPC received a mismatched response');
      error.code = 'ERR_IPC';
      throw error;
    }
    return message.result;
  }

  const pendingAsync = new Map();
  if (asyncPort) {
    asyncPort.on('message', (message) => {
      if (!message || message.type !== 'execAsyncResult') return;
      const handlers = pendingAsync.get(message.id);
      if (!handlers) return;
      pendingAsync.delete(message.id);
      if (pendingAsync.size === 0) { try { asyncPort.unref(); } catch { /* ignore */ } }
      try { handlers.done(message.result); } catch (error) { report(error); }
    });
    // The RPC port must not keep the event loop alive when no async child is pending.
    try { asyncPort.unref(); } catch { /* ignore */ }
  }
  function asyncRpc(request, done) {
    if (!asyncPort) {
      const error = new Error('child_process async API is unavailable: worker RPC port missing');
      error.code = 'ENOTSUP';
      throw error;
    }
    const id = `a${++rpcSeq}`;
    pendingAsync.set(id, { done });
    try { asyncPort.ref(); } catch { /* ignore */ }
    asyncPort.postMessage({ type: 'execAsync', id, request });
    return id;
  }

  function envToObject(source) {
    const result = {};
    if (!source || typeof source !== 'object') return result;
    for (const key of Object.keys(source)) {
      const value = source[key];
      if (value !== undefined) result[key] = String(value);
    }
    return result;
  }
  function shellQuoteWord(word) {
    return `'${String(word).replace(/'/g, "'\\''")}'`;
  }
  function commandNameForShell(command) {
    const raw = String(command);
    const match = /^\/(?:usr\/)?bin\/([^/]+)$/.exec(raw);
    return match ? match[1] : raw;
  }
  function normalizeChildOptions(options, defaultEncoding) {
    const source = options && typeof options === 'object' ? options : {};
    const resolved = {
      cwd: source.cwd !== undefined && source.cwd !== null ? path.resolve(currentCwd, String(source.cwd)) : currentCwd,
      env: source.env !== undefined && source.env !== null ? envToObject(source.env) : envToObject(process.env),
      input: '',
      timeout: typeof source.timeout === 'number' && Number.isFinite(source.timeout) && source.timeout > 0 ? source.timeout : undefined,
      encoding: source.encoding === undefined ? defaultEncoding : source.encoding,
      shell: source.shell,
    };
    if (source.input !== undefined && source.input !== null) {
      if (typeof source.input === 'string') resolved.input = source.input;
      else if (Buffer.isBuffer(source.input) || source.input instanceof Uint8Array) resolved.input = Buffer.from(source.input).toString('utf8');
      else resolved.input = String(source.input);
    }
    return resolved;
  }
  function buildChildScript(mode, command, args, options) {
    if (mode === 'exec' || options.shell) {
      if (mode === 'exec') return String(command);
      return [String(command), ...args.map(shellQuoteWord)].join(' ');
    }
    return [shellQuoteWord(commandNameForShell(command)), ...args.map(shellQuoteWord)].join(' ');
  }
  function childRequest(script, options) {
    return {
      script,
      cwd: options.cwd,
      env: options.env,
      input: options.input,
      timeout: options.timeout === undefined ? null : options.timeout,
    };
  }
  function decodeOutput(buffer, encoding) {
    if (encoding === undefined || encoding === null || encoding === 'buffer') return buffer;
    return buffer.toString(encoding);
  }
  function resultBuffers(result) {
    return {
      stdout: Buffer.from(typeof result?.stdout === 'string' ? result.stdout : '', 'utf8'),
      stderr: Buffer.from(typeof result?.stderr === 'string' ? result.stderr : '', 'utf8'),
    };
  }
  function makeChildError(result, commandLabel, stdoutValue, stderrValue, signalName) {
    const stderrText = Buffer.isBuffer(stderrValue) ? stderrValue.toString('utf8') : String(stderrValue ?? '');
    const detail = result?.spawnError?.message || result?.transportError?.message || result?.errorMessage || '';
    const prefix = result?.timedOut ? 'Command timed out' : (result?.aborted ? 'Command was aborted' : 'Command failed');
    const error = new Error(`${result?.ok === false ? 'Command failed' : prefix}: ${commandLabel}${stderrText ? `\n${stderrText}` : (detail ? `\n${detail}` : '')}`);
    error.status = result?.ok === false ? null : (typeof result.exitCode === 'number' ? result.exitCode : null);
    error.signal = signalName;
    error.stdout = stdoutValue;
    error.stderr = stderrValue;
    error.output = [null, stdoutValue, stderrValue];
    error.pid = 0;
    error.killed = false;
    if (result?.timedOut) error.code = 'ETIMEDOUT';
    else if (result?.aborted) error.code = 'ABORT_ERR';
    else if (result?.spawnError) error.code = result.spawnError.code || 'ENOENT';
    else if (result?.transportError) error.code = result.transportError.code || 'ERR_CHILD_PROCESS';
    else if (result?.errorCode) error.code = result.errorCode;
    return error;
  }

  function execSyncImpl(command, options) {
    if (command === undefined || command === null) throw new TypeError('The "command" argument must be specified');
    const normalized = normalizeChildOptions(options, 'buffer');
    const script = buildChildScript('exec', command, [], normalized);
    let result;
    try { result = syncRpc(childRequest(script, normalized)); }
    catch (error) { result = { ok: false, transportError: { code: error?.code || 'ERR_CHILD_PROCESS', message: String(error?.message ?? error) }, stdout: '', stderr: '' }; }
    const buffers = resultBuffers(result);
    const stdoutValue = decodeOutput(buffers.stdout, normalized.encoding);
    const stderrValue = decodeOutput(buffers.stderr, normalized.encoding);
    const signalName = result?.ok === false ? null : (result?.timedOut || result?.aborted ? 'SIGTERM' : (result?.signal ?? null));
    const failed = result?.ok === false || result?.timedOut || result?.aborted || signalName !== null || result?.exitCode !== 0;
    if (failed) throw makeChildError(result, String(command), stdoutValue, stderrValue, signalName);
    return stdoutValue;
  }

  function spawnSyncImpl(command, args, options) {
    if (command === undefined || command === null) throw new TypeError('The "command" argument must be specified');
    if (args !== undefined && args !== null && !Array.isArray(args)) { options = args; args = []; }
    if (args === undefined || args === null) args = [];
    if (!Array.isArray(args)) args = [args];
    const normalized = normalizeChildOptions(options, 'buffer');
    const script = buildChildScript('spawn', command, args, normalized);
    let result;
    try { result = syncRpc(childRequest(script, normalized)); }
    catch (error) { result = { ok: false, transportError: { code: error?.code || 'ERR_CHILD_PROCESS', message: String(error?.message ?? error) }, stdout: '', stderr: '' }; }
    const buffers = resultBuffers(result);
    const stdoutValue = decodeOutput(buffers.stdout, normalized.encoding);
    const stderrValue = decodeOutput(buffers.stderr, normalized.encoding);
    const failed = result?.ok === false;
    const signalName = failed ? null : (result?.timedOut || result?.aborted ? 'SIGTERM' : (result?.signal ?? null));
    const status = failed ? null : (result?.timedOut || result?.aborted || signalName !== null ? null : (typeof result.exitCode === 'number' ? result.exitCode : null));
    const response = {
      pid: 0,
      output: [null, stdoutValue, stderrValue],
      stdout: stdoutValue,
      stderr: stderrValue,
      status,
      signal: signalName,
      error: undefined,
    };
    if (failed || result?.timedOut || result?.aborted || signalName !== null) {
      response.error = makeChildError(result, `${command} ${args.join(' ')}`.trim(), stdoutValue, stderrValue, signalName);
    }
    return response;
  }

  class MiniReadable extends EventEmitter {
    constructor() { super(); this.encoding = null; }
    setEncoding(encoding) { this.encoding = encoding; return this; }
    pipe(destination) {
      this.on('data', (chunk) => { try { destination.write(chunk); } catch { /* ignore */ } });
      this.on('end', () => { try { if (destination && typeof destination.end === 'function') destination.end(); } catch { /* ignore */ } });
      return destination;
    }
    destroy() {}
  }
  class MiniWritable extends EventEmitter {
    write() { return true; }
    end() { return this; }
  }
  class ChildProcessShim extends EventEmitter {
    constructor() {
      super();
      this.stdout = new MiniReadable();
      this.stderr = new MiniReadable();
      this.stdin = new MiniWritable();
      this.pid = 0;
      this.killed = false;
      this.exitCode = null;
      this.signalCode = null;
      this._rpcId = null;
    }
    kill(signal) {
      if (this.killed) return false;
      this.killed = true;
      if (this._rpcId && asyncPort) {
        try { asyncPort.postMessage({ type: 'cancel', id: this._rpcId, signal: signal || 'SIGTERM' }); } catch { /* ignore */ }
      }
      return true;
    }
  }
  function emitStream(stream, buffer) {
    if (buffer.length > 0) stream.emit('data', stream.encoding ? buffer.toString(stream.encoding) : buffer);
    stream.emit('end');
  }
  function deliverChildAsync(child, result, callback, callbackEncoding, isExec) {
    const buffers = resultBuffers(result);
    const failed = result?.ok === false;
    const timedOut = result?.timedOut === true;
    const aborted = result?.aborted === true;
    const signalName = failed ? null : (timedOut || aborted ? 'SIGTERM' : (result?.signal ?? null));
    const status = failed ? null : (timedOut || aborted || signalName !== null ? null : (typeof result.exitCode === 'number' ? result.exitCode : null));
    const nonzero = status !== null && status !== 0;
    child.exitCode = status;
    child.signalCode = signalName;
    let error = null;
    if (failed || timedOut || aborted || signalName !== null || (isExec && nonzero)) {
      error = makeChildError(result, child._label || child.spawnfile || 'child_process', decodeOutput(buffers.stdout, callbackEncoding), decodeOutput(buffers.stderr, callbackEncoding), signalName);
      if (isExec && nonzero && !failed && !timedOut && !aborted) {
        error.status = status;
        error.signal = null;
      }
    }
    emitStream(child.stdout, buffers.stdout);
    emitStream(child.stderr, buffers.stderr);
    if (error && child.listenerCount('error') > 0 && (failed || timedOut || (signalName !== null && !aborted))) child.emit('error', error);
    if (!failed) child.emit('exit', status, signalName);
    child.emit('close', status, signalName);
    if (typeof callback === 'function') callback(error, decodeOutput(buffers.stdout, callbackEncoding), decodeOutput(buffers.stderr, callbackEncoding));
  }
  function spawnAsync(mode, command, args, options, callback) {
    if (typeof options === 'function') { callback = options; options = {}; }
    if (mode === 'exec') {
      args = [];
    } else if (args !== undefined && args !== null && !Array.isArray(args)) {
      options = args; args = [];
    }
    if (args === undefined || args === null) args = [];
    if (!Array.isArray(args)) args = [args];
    const defaultEncoding = mode === 'exec' ? 'utf8' : 'buffer';
    const normalized = normalizeChildOptions(options, defaultEncoding);
    const script = buildChildScript(mode, command, args, normalized);
    const child = new ChildProcessShim();
    child._label = mode === 'exec' ? String(command) : `${command} ${args.join(' ')}`.trim();
    child.spawnfile = String(command);
    child.spawnargs = [String(command), ...args.map(String)];
    child._rpcId = asyncRpc(childRequest(script, normalized), (result) => deliverChildAsync(child, result, callback, normalized.encoding, mode === 'exec'));
    return child;
  }
  function getChildProcessModule() {
    if (childProcessModule !== null) return childProcessModule;
    const notSupported = (name) => function unsupportedChildProcessApi() {
      const error = new Error(`child_process.${name} is not supported in iOS node M2b (supported: execSync, spawnSync, exec, spawn)`);
      error.code = 'ENOTSUP';
      throw error;
    };
    childProcessModule = {
      execSync: execSyncImpl,
      spawnSync: spawnSyncImpl,
      exec: (command, options, callback) => spawnAsync('exec', command, [], options, callback),
      spawn: (command, args, options) => spawnAsync('spawn', command, args, options, null),
      execFile: notSupported('execFile'),
      execFileSync: notSupported('execFileSync'),
      fork: notSupported('fork'),
    };
    return childProcessModule;
  }

  // -------------------------------------------------------------------------
  // process / console surface
  // -------------------------------------------------------------------------

  try { process.argv = argv.slice(); } catch { /* ignore */ }
  try {
    for (const key of Object.keys(process.env)) delete process.env[key];
    Object.assign(process.env, env);
  } catch { /* ignore */ }
  try { process.cwd = () => currentCwd; } catch { /* ignore */ }
  try {
    process.chdir = (directory) => {
      const target = path.resolve(currentCwd, String(directory));
      const stats = rawFs.statSync(target);
      if (!stats.isDirectory()) {
        const error = new Error(`ENOTDIR: not a directory, chdir '${directory}'`);
        error.code = 'ENOTDIR';
        throw error;
      }
      currentCwd = target;
    };
  } catch { /* ignore */ }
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
  for (const method of ['warn', 'error', 'groupEnd', 'time', 'timeEnd', 'count']) {
    consoleObject[method] = method === 'warn' || method === 'error'
      ? (...values) => write('stderr', `${format(...values)}\n`)
      : () => {};
  }
  consoleObject.assert = (value, ...values) => {
    if (!value) write('stderr', `Assertion failed${values.length > 0 ? `: ${format(...values)}` : ''}\n`);
  };
  try { globalThis.console = consoleObject; } catch { /* ignore */ }

  // -------------------------------------------------------------------------
  // require: wrapped builtins, restricted child_process, local CommonJS files
  // -------------------------------------------------------------------------

  const builtinNames = new Set(Module.builtinModules || []);
  function isBuiltinRequest(request) {
    if (typeof Module.isBuiltin === 'function') return Module.isBuiltin(request);
    if (request.startsWith('node:')) return builtinNames.has(request.slice(5));
    return builtinNames.has(request);
  }
  const BLOCKED = new Set([
    'cluster', 'worker_threads', 'module', 'vm',
    'net', 'tls', 'http', 'http2', 'https', 'dgram', 'dns', 'inspector',
    'repl', 'trace_events', 'wasi',
  ]);
  const localModuleCache = new Map();
  function moduleBaseDirectory(parentFilename) {
    if (typeof parentFilename === 'string' && path.isAbsolute(parentFilename)) return path.dirname(parentFilename);
    return currentCwd;
  }
  function resolveLocalModule(request, parentFilename) {
    const base = moduleBaseDirectory(parentFilename);
    const candidate = path.resolve(base, request);
    const attempts = [candidate, `${candidate}.js`, `${candidate}.cjs`, `${candidate}.json`, path.join(candidate, 'index.js'), path.join(candidate, 'index.cjs'), path.join(candidate, 'index.json')];
    for (const attempt of attempts) {
      try { if (rawFs.statSync(attempt).isFile()) return attempt; } catch { /* next */ }
    }
    const error = new Error(`Cannot find module '${request}' (npm packages and ESM imports are not supported in iOS node M2b)`);
    error.code = 'MODULE_NOT_FOUND';
    throw error;
  }
  function loadLocalModule(filename) {
    const canonical = typeof rawFs.realpathSync.native === 'function' ? rawFs.realpathSync.native(filename) : rawFs.realpathSync(filename);
    if (localModuleCache.has(canonical)) return localModuleCache.get(canonical).exports;
    const child = { exports: {}, filename: canonical, id: canonical, loaded: false, paths: [], children: [] };
    localModuleCache.set(canonical, child);
    const extension = path.extname(canonical).toLowerCase();
    if (extension === '.json') {
      child.exports = JSON.parse(rawFs.readFileSync(canonical, 'utf8'));
      child.loaded = true;
      return child.exports;
    }
    if (extension !== '.js' && extension !== '.cjs' && extension !== '') {
      localModuleCache.delete(canonical);
      const error = new Error(`Unsupported local module extension '${extension}' for ${canonical} (CommonJS .js/.cjs/.json only; ESM import is disabled)`);
      error.code = 'ERR_UNKNOWN_FILE_EXTENSION';
      throw error;
    }
    let source = rawFs.readFileSync(canonical, 'utf8');
    if (source.startsWith('#!')) source = source.replace(/^#![^\n]*\n?/, '\n');
    let userFunction;
    try {
      userFunction = vm.compileFunction(source, ['exports', 'require', 'module', '__filename', '__dirname'], { filename: canonical });
      const localRequire = makeLocalRequire(canonical);
      child.require = localRequire;
      userFunction.call(child.exports, child.exports, localRequire, child, canonical, path.dirname(canonical));
      child.loaded = true;
    } catch (error) {
      localModuleCache.delete(canonical);
      throw error;
    }
    return child.exports;
  }
  function safeRequireFrom(request, parentFilename) {
    const text = String(request);
    if (isBuiltinRequest(text)) {
      const base = text.startsWith('node:') ? text.slice(5) : text;
      if (base === 'child_process') return getChildProcessModule();
      if (base === 'fs') return fsShim;
      if (base === 'fs/promises') return promisesShim;
      if (BLOCKED.has(base)) {
        const error = new Error(`Cannot load module '${text}': blocked in iOS node M2b (network/worker/esm-loader modules are not enabled)`);
        error.code = 'ERR_MODULE_BLOCKED';
        throw error;
      }
      return require(text);
    }
    if (text.startsWith('.') || path.isAbsolute(text)) {
      return loadLocalModule(resolveLocalModule(text, parentFilename));
    }
    const error = new Error(`Cannot find module '${text}' (iOS node M2b supports Node built-ins and local relative CommonJS files only)`);
    error.code = 'MODULE_NOT_FOUND';
    throw error;
  }
  function makeLocalRequire(parentFilename) {
    const req = function localRequire(request) { return safeRequireFrom(request, parentFilename); };
    req.resolve = (request) => {
      const text = String(request);
      if (isBuiltinRequest(text)) return text;
      return resolveLocalModule(text, parentFilename);
    };
    req.cache = Object.create(null);
    req.main = moduleObject;
    return req;
  }
  const safeRequire = makeLocalRequire(filename);
  safeRequire.cache = Object.create(null);
  safeRequire.main = moduleObject;
  try {
    process.getBuiltinModule = (id) => safeRequireFrom(String(id), filename);
  } catch { /* ignore */ }

  process.on('uncaughtException', report);
  process.on('unhandledRejection', report);

  let userFunction;
  try {
    // No importModuleDynamically callback: dynamic import() is rejected by V8/Node
    // (ERR_VM_DYNAMIC_IMPORT_CALLBACK_MISSING), so it cannot bypass require().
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
