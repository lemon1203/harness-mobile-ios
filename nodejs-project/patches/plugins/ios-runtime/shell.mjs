// In-process shell execution world for iOS: just-bash over the real device
// filesystem, with only the paths granted by the sandbox policy mounted
// read-write. There is no fork/exec on iOS, so everything the bash tool runs
// is interpreted here.
import fs from 'node:fs';
import path from 'node:path';
import {
  Bash,
  InMemoryFs,
  MountableFs,
  OverlayFs,
  ReadWriteFs,
  getCommandNames,
} from 'just-bash';

/** Marks an argv confined by ios-sandbox.mjs; must agree with CONFINE there. */
export const CONFINE = '/bin/dsh-ios-confine';

/** Largest file the interpreter's filesystems will read (just-bash default). */
export const READ_LIMIT_BYTES = 10 * 1024 * 1024;

const SHELL_NAMES = new Set(['bash', 'sh', 'dash', 'zsh']);

// M1 command surface: text/process-free builtins only. Network commands are
// never registered (no fetch/network config is passed to Bash), Python/native
// JS workers are not enabled, and sqlite3 is left out.
const ALLOWLIST = [
  'pwd', 'echo', 'printf', 'ls', 'cat', 'mkdir', 'mktemp', 'rmdir', 'touch',
  'rm', 'cp', 'mv', 'ln', 'chmod', 'readlink', 'head', 'tail', 'wc', 'stat',
  'grep', 'fgrep', 'egrep', 'rg', 'sed', 'awk', 'sort', 'uniq', 'comm', 'cut',
  'paste', 'tr', 'rev', 'nl', 'fold', 'expand', 'unexpand', 'strings', 'split',
  'column', 'join', 'tee', 'find', 'basename', 'dirname', 'tree', 'du', 'env',
  'printenv', 'alias', 'unalias', 'history', 'xargs', 'true', 'false', 'yes',
  'clear', 'bash', 'sh', 'jq', 'base64', 'diff', 'date', 'sleep', 'timeout',
  'time', 'seq', 'expr', 'md5sum', 'sha1sum', 'sha256sum', 'file', 'help',
  'which', 'tac', 'hostname', 'whoami', 'od', 'gzip', 'gunzip', 'zcat', 'tar',
  'yq', 'xan',
];
const KNOWN_COMMANDS = new Set(getCommandNames());
const ENABLED_COMMANDS = ALLOWLIST.filter((name) => KNOWN_COMMANDS.has(name));

/** Command names the interpreter can run (plus test/[ shell builtins). */
export const COMMAND_NAMES = new Set([...ENABLED_COMMANDS, 'test', '[']);
export const SHELL_BUILTINS = new Set([
  'cd', 'export', 'unset', 'set', 'readonly', 'local', 'eval', 'exec', 'exit',
  'return', 'shift', 'source', '.', ':', 'break', 'continue', 'if', 'then',
  'else', 'elif', 'fi', 'for', 'while', 'until', 'do', 'done', 'case', 'esac',
  'function', 'trap', 'wait', 'umask', 'type', 'command', 'builtin', 'let',
  'read', 'mapfile', 'readarray', 'shopt', 'declare', 'typeset', 'getopts',
]);

/**
 * Map a host filesystem path to the interpreter's virtual path. POSIX paths
 * are unchanged; Windows drive paths become `/C:/...` so the same layout can
 * be exercised in local desktop tests.
 */
export function virtualPath(hostPath) {
  return path.posix.resolve('/', String(hostPath).replace(/\\/g, '/'));
}

/** Keep only the outermost of nested roots. */
function outermostRoots(entries) {
  const sorted = [...entries].sort((left, right) => left.virtual.length - right.virtual.length);
  const kept = [];
  for (const entry of sorted) {
    if (kept.some((root) => entry.virtual === root.virtual || entry.virtual.startsWith(`${root.virtual}/`))) continue;
    kept.push(entry);
  }
  return kept;
}

function reservedForInterpreter(virtual) {
  return virtual === '/'
    || virtual === '/bin' || virtual.startsWith('/bin/')
    || virtual === '/usr' || virtual === '/usr/bin' || virtual.startsWith('/usr/bin/')
    || virtual === '/dev' || virtual.startsWith('/dev/');
}

/**
 * Validate and deduplicate writable roots. A root that does not exist, is not
 * a directory, or collides with the interpreter's fixed mounts is ignored
 * rather than mounted read-write.
 */
export function mountableWritableRoots(roots) {
  if (roots === undefined) return undefined;
  const entries = [];
  const seen = new Set();
  for (const candidate of roots) {
    if (typeof candidate !== 'string' || candidate.length === 0) continue;
    let real = candidate;
    try { real = fs.realpathSync.native(candidate); } catch { /* stat below reports the failure */ }
    let isDirectory = false;
    try { isDirectory = fs.statSync(real).isDirectory(); } catch { isDirectory = false; }
    if (!isDirectory) continue;
    const virtual = virtualPath(real);
    if (reservedForInterpreter(virtual) || seen.has(virtual)) continue;
    seen.add(virtual);
    entries.push({ virtual, real });
  }
  return outermostRoots(entries);
}

function absoluteRealpathFs(Base) {
  return class AbsoluteRealpathFs extends Base {
    async realpath(target) {
      // just-bash's real-directory filesystems can return a host realpath
      // without the leading slash (or with Windows separators); normalize to
      // the interpreter's absolute virtual spelling.
      return path.posix.resolve('/', String(await super.realpath(target)).replace(/\\/g, '/'));
    }
  };
}
const RootReadWriteFs = absoluteRealpathFs(ReadWriteFs);
const RootOverlayFs = absoluteRealpathFs(OverlayFs);

/** /dev/null for commands that name the device instead of using a redirect. */
class NullDeviceFs extends InMemoryFs {
  constructor() {
    super({ '/null': '' });
  }
  async writeFile(target, content, options) {
    if (target !== '/null') await super.writeFile(target, content, options);
  }
  async appendFile(target, content, options) {
    if (target !== '/null') await super.appendFile(target, content, options);
  }
  async createExclusive(target, options) {
    if (target !== '/null') await super.createExclusive(target, options);
  }
}

function readonlyError(operation, target) {
  const error = new Error(`EROFS: read-only file system, ${operation} '${target}'`);
  error.code = 'EROFS';
  return error;
}

/**
 * Base view outside granted roots on Windows. just-bash's OverlayFs only
 * understands POSIX root paths, so this routes `/C:/...` reads to a
 * per-drive read-only OverlayFs and rejects every mutation with EROFS.
 * (iOS uses a single read-only OverlayFs rooted at `/` instead.)
 */
class WindowsReadOnlyFs {
  constructor(options) {
    this.options = options;
    this.drives = new Map();
  }
  driveFor(target) {
    const normalized = path.posix.resolve('/', target);
    const match = /^\/([A-Za-z]):(?:\/|$)/.exec(normalized);
    if (match === null) {
      const error = new Error(`ENOENT: no such file or directory, stat '${target}'`);
      error.code = 'ENOENT';
      throw error;
    }
    const letter = match[1].toUpperCase();
    if (!this.drives.has(letter)) {
      let drive = null;
      try {
        drive = new RootOverlayFs({
          root: `${letter}:/`,
          mountPoint: `/${letter}:`,
          readOnly: true,
          allowSymlinks: this.options.allowSymlinks,
          maxFileReadSize: this.options.maxFileReadSize,
        });
      } catch {
        drive = null;
      }
      this.drives.set(letter, drive);
    }
    const drive = this.drives.get(letter);
    if (drive === null) {
      const error = new Error(`ENOENT: no such file or directory, stat '${target}'`);
      error.code = 'ENOENT';
      throw error;
    }
    return drive;
  }
  readFile(target, options) { return this.driveFor(target).readFile(target, options); }
  readFileBytes(target) { return this.driveFor(target).readFileBytes(target); }
  readFileBuffer(target) { return this.driveFor(target).readFileBuffer(target); }
  readdir(target) { return this.driveFor(target).readdir(target); }
  readdirWithFileTypes(target) { return this.driveFor(target).readdirWithFileTypes(target); }
  stat(target) { return this.driveFor(target).stat(target); }
  lstat(target) { return this.driveFor(target).lstat(target); }
  readlink(target) { return this.driveFor(target).readlink(target); }
  realpath(target) { return this.driveFor(target).realpath(target); }
  async exists(target) {
    try { return await this.driveFor(target).exists(target); } catch { return false; }
  }
  resolvePath(base, relative) { return path.posix.resolve(base, relative); }
  getAllPaths() { return []; }
  async writeFile(target) { throw readonlyError('write', target); }
  async appendFile(target) { throw readonlyError('write', target); }
  async createExclusive(target) { throw readonlyError('write', target); }
  async mkdir(target) { throw readonlyError('mkdir', target); }
  async rm(target) { throw readonlyError('rm', target); }
  async cp(_source, target) { throw readonlyError('write', target); }
  async mv(_source, target) { throw readonlyError('write', target); }
  async chmod(target) { throw readonlyError('chmod', target); }
  async symlink(_target, link) { throw readonlyError('symlink', link); }
  async link(_existing, link) { throw readonlyError('link', link); }
  async utimes(target) { throw readonlyError('utimes', target); }
}

/**
 * Build the interpreter filesystem view for one spawn.
 * `writable` undefined means full access (danger-full-access bypassed the
 * confine prefix); an array (possibly empty) lists the only writable roots.
 */
export function createShellFs(writable) {
  const roots = mountableWritableRoots(writable);
  let base;
  if (roots === undefined) {
    base = new RootReadWriteFs({ root: '/', allowSymlinks: true, maxFileReadSize: READ_LIMIT_BYTES });
  } else if (process.platform === 'win32') {
    base = new WindowsReadOnlyFs({ allowSymlinks: true, maxFileReadSize: READ_LIMIT_BYTES });
  } else {
    base = new RootOverlayFs({
      root: '/',
      mountPoint: '/',
      readOnly: true,
      allowSymlinks: true,
      maxFileReadSize: READ_LIMIT_BYTES,
    });
  }
  const mounts = [
    { mountPoint: '/bin', filesystem: new InMemoryFs() },
    { mountPoint: '/usr/bin', filesystem: new InMemoryFs() },
    { mountPoint: '/dev', filesystem: new NullDeviceFs() },
  ];
  for (const root of roots ?? []) {
    mounts.push({
      mountPoint: root.virtual,
      filesystem: new RootReadWriteFs({
        root: root.real,
        allowSymlinks: true,
        maxFileReadSize: READ_LIMIT_BYTES,
      }),
    });
  }
  return new MountableFs({ base, mounts });
}

/** One interpreter over the given filesystem view. State resets per exec(). */
export function createInterpreter(fsView, cwd, env) {
  return new Bash({
    fs: fsView,
    cwd,
    env,
    commands: ENABLED_COMMANDS,
    executionLimitProfile: 'normal',
    defenseInDepth: false,
  });
}

/** Quote one argv element as a literal shell word. */
function quoteWord(word) {
  return `'${String(word).replace(/'/g, "'\\''")}'`;
}

/**
 * Turn an argv into what the interpreter should run.
 * Returns one of:
 *   { kind: 'script', script }  - bash -c SCRIPT
 *   { kind: 'file', file }      - bash FILE (read later from the shell fs)
 *   { kind: 'stdin' }           - bash reading the script from stdin
 *   { kind: 'argv', argv }      - one simple command with literal arguments
 */
export function planArgv(argv) {
  if (!Array.isArray(argv) || argv.length === 0) throw new TypeError('ios-runtime: argv must be a non-empty array');
  const [program, ...rest] = argv;
  const name = path.posix.basename(String(program).replace(/\\/g, '/'));
  if (SHELL_NAMES.has(name)) {
    let commandMode = false;
    let index = 0;
    for (; index < rest.length; index++) {
      const arg = String(rest[index]);
      if (arg === '--') { index++; break; }
      if (arg === '-') { return { kind: 'stdin' }; }
      if (!/^[-+]./.test(arg)) break;
      if (/^-[a-zA-Z]*c[a-zA-Z]*$/.test(arg)) commandMode = true;
      else if (arg === '-o' || arg === '+o' || arg === '-O' || arg === '+O') index++;
    }
    if (commandMode) return { kind: 'script', script: rest[index] !== undefined ? String(rest[index]) : '' };
    if (index < rest.length) return { kind: 'file', file: String(rest[index]) };
    return { kind: 'stdin' };
  }
  return { kind: 'argv', argv: [name, ...rest.map(String)] };
}

/** Build a literal command line for a direct (non-shell) argv. */
export function argvToScript(argv) {
  return argv.map(quoteWord).join(' ');
}

/** Keep only string env values; put the interpreter's stub dirs first on PATH. */
export function normalizeEnv(env) {
  const result = {};
  for (const [key, value] of Object.entries(env ?? {})) {
    if (typeof value === 'string') result[key] = value;
  }
  delete result.PWD;
  delete result.OLDPWD;
  const existing = (result.PATH ?? '').split(':').filter((entry) => entry && entry !== '/bin' && entry !== '/usr/bin');
  result.PATH = ['/bin', '/usr/bin', ...existing].join(':');
  return result;
}
