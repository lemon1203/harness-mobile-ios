// In-process shell execution world for iOS: just-bash over the real device
// filesystem, with only the paths granted by the sandbox policy mounted
// read-write. There is no fork/exec on iOS, so everything the bash tool runs
// is interpreted here.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {
  Bash,
  InMemoryFs,
  MountableFs,
  OverlayFs,
  ReadWriteFs,
  defineCommand,
  getCommandNames,
} from 'just-bash';
import { runNodeCli } from './node-cli.mjs';
import { runGitCli } from './git-tools.mjs';
import { runSqliteCli } from './sqlite-tools.mjs';
import { runCurlCli } from './curl-tools.mjs';
import { runTeaRoomCli } from './tea-room-tools.mjs';

/** Marks an argv confined by ios-sandbox.mjs; must agree with CONFINE there. */
export const CONFINE = '/bin/dsh-ios-confine';

/** Largest file the interpreter's filesystems will read (just-bash default). */
export const READ_LIMIT_BYTES = 10 * 1024 * 1024;

const SHELL_NAMES = new Set(['bash', 'sh', 'dash', 'zsh']);

// M1 command surface: text/process-free builtins plus offline `sqlite3` backed
// by Node 24's native `node:sqlite` (see sqlite-tools.mjs). just-bash's own
// network commands are never registered (no fetch/network config is passed to
// Bash), and Python/native JS workers are not enabled.
// Our custom `curl` is denied by default and only performs GET/HEAD when an
// explicit network policy under HARNESS_MOBILE_DATA grants the host.
// Why just-bash's built-in sqlite3 is NOT used (build26 real-device finding):
// its sql.js WASM worker has a hardcoded WorkerDefenseInDepth({}) where
// `function_constructor` is non-excludable, so on iOS NodeMobile every SQL
// query fails with `globalThis.Function constructor is blocked in worker
// context` and file-backed DB creation crashed the App. Our custom `sqlite3`
// uses digidem full NodeMobile's native node:sqlite (SQLite 3.54.1, real-device
// confirmed) with its own canonical writable-root/SQL policy; it never starts
// the sql.js worker or weakens any defense-in-depth layer.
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
  'yq', 'xan', 'sqlite3',
];
const KNOWN_COMMANDS = new Set(getCommandNames());
const ENABLED_COMMANDS = ALLOWLIST.filter((name) => KNOWN_COMMANDS.has(name));

/** Command names the interpreter can run (plus test/[ shell builtins). */
export const COMMAND_NAMES = new Set([...ENABLED_COMMANDS, 'test', '[', 'uname', 'id', 'node']);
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
  const view = new MountableFs({ base, mounts });
  // Metadata for the M2b node worker: null = full access (danger-full-access),
  // array = the only host roots writable under the current sandbox policy.
  Object.defineProperty(view, 'iosWritableRoots', {
    value: roots === undefined ? null : roots.map((root) => root.real),
    enumerable: false,
    writable: true,
    configurable: true,
  });
  return view;
}

// ---------------------------------------------------------------------------
// M1.2 identity commands + M2a `node` (just-bash has no uname/id/node builtin)
// ---------------------------------------------------------------------------

function safeValue(read, fallback = '') {
  try {
    const value = read();
    return value === undefined || value === null ? fallback : String(value);
  } catch {
    return fallback;
  }
}

const UNAME_FIELDS = ['s', 'n', 'r', 'v', 'm', 'p', 'i', 'o'];
const UNAME_LONG_OPTIONS = {
  '--kernel-name': 's',
  '--nodename': 'n',
  '--kernel-release': 'r',
  '--kernel-version': 'v',
  '--machine': 'm',
  '--processor': 'p',
  '--hardware-platform': 'i',
  '--operating-system': 'o',
};

function unameValues() {
  const machine = safeValue(() => (typeof os.machine === 'function' ? os.machine() : os.arch()), 'unknown');
  let operatingSystem;
  if (process.platform === 'ios') operatingSystem = 'iOS';
  else if (process.platform === 'darwin') operatingSystem = 'Darwin';
  else if (process.platform === 'linux') operatingSystem = 'GNU/Linux';
  else operatingSystem = process.platform || safeValue(() => os.type(), 'unknown');
  return {
    s: safeValue(() => os.type(), 'unknown'),
    n: safeValue(() => os.hostname(), 'unknown'),
    r: safeValue(() => os.release(), 'unknown'),
    v: safeValue(() => (typeof os.version === 'function' ? os.version() : ''), 'unknown') || 'unknown',
    m: machine || safeValue(() => os.arch(), 'unknown'),
    p: machine || safeValue(() => os.arch(), 'unknown'),
    // Node exposes no hardware-platform API; label explicitly instead of inventing one.
    i: 'unknown',
    o: operatingSystem || 'unknown',
  };
}

function unameHandler(args) {
  const selected = new Set();
  let all = false;
  for (const arg of args) {
    if (arg === '--help') {
      return {
        stdout: 'Usage: uname [OPTION]...\nPrint certain system information. With no OPTION, same as -s.\n  -a, --all                print all information\n  -s, --kernel-name        print the kernel name\n  -n, --nodename           print the network node hostname\n  -r, --kernel-release     print the kernel release\n  -v, --kernel-version     print the kernel version\n  -m, --machine            print the machine hardware name\n  -p, --processor          print the processor type\n  -i, --hardware-platform  print the hardware platform\n  -o, --operating-system   print the operating system\n',
        stderr: '',
        exitCode: 0,
      };
    }
    if (arg === '--all') { all = true; continue; }
    if (Object.prototype.hasOwnProperty.call(UNAME_LONG_OPTIONS, arg)) {
      selected.add(UNAME_LONG_OPTIONS[arg]);
      continue;
    }
    if (arg === '--') continue;
    if (arg.startsWith('--')) {
      return { stdout: '', stderr: `uname: unrecognized option '${arg}'\nTry 'uname --help' for more information.\n`, exitCode: 1 };
    }
    if (arg.startsWith('-') && arg.length > 1) {
      for (const flag of arg.slice(1)) {
        if (flag === 'a') all = true;
        else if (UNAME_FIELDS.includes(flag)) selected.add(flag);
        else {
          return { stdout: '', stderr: `uname: invalid option -- '${flag}'\nTry 'uname --help' for more information.\n`, exitCode: 1 };
        }
      }
      continue;
    }
    return { stdout: '', stderr: `uname: extra operand '${arg}'\nTry 'uname --help' for more information.\n`, exitCode: 1 };
  }
  const values = unameValues();
  if (all) for (const field of ['s', 'n', 'r', 'v', 'm', 'o']) selected.add(field);
  if (selected.size === 0) selected.add('s');
  const line = UNAME_FIELDS.filter((field) => selected.has(field)).map((field) => values[field]).join(' ');
  return { stdout: `${line}\n`, stderr: '', exitCode: 0 };
}

function identityValues() {
  const info = {};
  try {
    const userInfo = os.userInfo();
    if (userInfo && Number.isInteger(userInfo.uid) && userInfo.uid >= 0) info.uid = userInfo.uid;
    if (userInfo && Number.isInteger(userInfo.gid) && userInfo.gid >= 0) info.gid = userInfo.gid;
    if (userInfo && typeof userInfo.username === 'string' && userInfo.username.length > 0) info.username = userInfo.username;
  } catch { /* passwd lookup may be unavailable in the sandbox */ }
  if (typeof process.getuid === 'function') {
    const value = safeValue(() => process.getuid(), '');
    if (/^\d+$/.test(value)) info.uid = Number(value);
  }
  if (typeof process.geteuid === 'function') {
    const value = safeValue(() => process.geteuid(), '');
    if (/^\d+$/.test(value)) info.euid = Number(value);
  }
  if (typeof process.getgid === 'function') {
    const value = safeValue(() => process.getgid(), '');
    if (/^\d+$/.test(value)) info.gid = Number(value);
  }
  if (typeof process.getegid === 'function') {
    const value = safeValue(() => process.getegid(), '');
    if (/^\d+$/.test(value)) info.egid = Number(value);
  }
  if (typeof process.getgroups === 'function') {
    try {
      const groups = process.getgroups();
      if (Array.isArray(groups) && groups.every((value) => Number.isInteger(value))) info.groups = groups;
    } catch { /* groups may be unavailable */ }
  }
  if (info.username === undefined) {
    for (const key of ['USER', 'LOGNAME', 'USERNAME']) {
      const value = process.env[key];
      if (typeof value === 'string' && value.length > 0) { info.username = value; break; }
    }
  }
  return info;
}

function idHandler(args) {
  let selector = null; // 'u' | 'g' | 'G'
  let names = false;
  let real = false;
  const setSelector = (value, arg) => {
    if (selector !== null && selector !== value) {
      return { stdout: '', stderr: `id: cannot combine options ${arg} with previous selector\n`, exitCode: 1 };
    }
    selector = value;
    return null;
  };
  for (const arg of args) {
    if (arg === '--help') {
      return {
        stdout: 'Usage: id [OPTION]...\nPrint user and group information for the current process.\n  -u, --user     print only the effective user ID\n  -g, --group    print only the effective group ID\n  -G, --groups   print all group IDs\n  -n, --name     print a name instead of a number (with -u/-g/-G)\n  -r, --real     print the real ID instead of the effective ID (with -u/-g/-G)\n',
        stderr: '',
        exitCode: 0,
      };
    }
    let flags = null;
    if (arg === '--user') flags = 'u';
    else if (arg === '--group') flags = 'g';
    else if (arg === '--groups') flags = 'G';
    else if (arg === '--name') flags = 'n';
    else if (arg === '--real') flags = 'r';
    else if (arg.startsWith('--')) {
      return { stdout: '', stderr: `id: unrecognized option '${arg}'\nTry 'id --help' for more information.\n`, exitCode: 1 };
    } else if (arg.startsWith('-') && arg.length > 1) flags = arg.slice(1);
    else return { stdout: '', stderr: `id: extra operand '${arg}'\nTry 'id --help' for more information.\n`, exitCode: 1 };
    for (const flag of flags) {
      if (flag === 'u' || flag === 'g' || flag === 'G') {
        const conflict = setSelector(flag, arg);
        if (conflict !== null) return conflict;
      } else if (flag === 'n') names = true;
      else if (flag === 'r') real = true;
      else {
        return { stdout: '', stderr: `id: invalid option -- '${flag}'\nTry 'id --help' for more information.\n`, exitCode: 1 };
      }
    }
  }
  if ((names || real) && selector === null) {
    return { stdout: '', stderr: 'id: cannot print only names or real IDs in default format\n', exitCode: 1 };
  }
  const info = identityValues();
  const uid = real ? info.uid : (info.euid ?? info.uid);
  const gid = real ? info.gid : (info.egid ?? info.gid);
  let groups;
  if (info.groups !== undefined) {
    const all = [...info.groups];
    if (gid !== undefined && !all.includes(gid)) all.push(gid);
    groups = all;
  }
  if (selector === 'u') {
    if (names) {
      if (info.username === undefined) {
        return { stdout: '', stderr: 'id: cannot determine the user name on this runtime\n', exitCode: 1 };
      }
      return { stdout: `${info.username}\n`, stderr: '', exitCode: 0 };
    }
    if (uid === undefined) return { stdout: '', stderr: `id: cannot determine the ${real ? 'real' : 'effective'} user ID on this runtime\n`, exitCode: 1 };
    return { stdout: `${uid}\n`, stderr: '', exitCode: 0 };
  }
  if (selector === 'g') {
    if (names) {
      // Node exposes no getgrgid-style group-name lookup; never invent a group name.
      return { stdout: '', stderr: 'id: group name lookup is not available on this runtime (numeric gid only)\n', exitCode: 1 };
    }
    if (gid === undefined) return { stdout: '', stderr: `id: cannot determine the ${real ? 'real' : 'effective'} group ID on this runtime\n`, exitCode: 1 };
    return { stdout: `${gid}\n`, stderr: '', exitCode: 0 };
  }
  if (selector === 'G') {
    if (names) return { stdout: '', stderr: 'id: group name lookup is not available on this runtime (numeric group IDs only)\n', exitCode: 1 };
    if (groups === undefined) return { stdout: '', stderr: 'id: cannot determine the group list on this runtime\n', exitCode: 1 };
    return { stdout: `${groups.join(' ')}\n`, stderr: '', exitCode: 0 };
  }
  const parts = [];
  if (uid !== undefined) parts.push(`uid=${uid}${info.username !== undefined ? `(${info.username})` : ''}`);
  else if (info.username !== undefined) parts.push(`user=${info.username}`);
  if (gid !== undefined) parts.push(`gid=${gid}`);
  if (groups !== undefined) parts.push(`groups=${groups.join(',')}`);
  if (parts.length === 0) {
    return { stdout: '', stderr: 'id: no identity information is available on this runtime\n', exitCode: 1 };
  }
  return { stdout: `${parts.join(' ')}\n`, stderr: '', exitCode: 0 };
}

function guarded(handler) {
  return async (args, ctx) => {
    try {
      return await handler(args, ctx);
    } catch (error) {
      return { stdout: '', stderr: `${error?.message ?? String(error)}\n`, exitCode: 1 };
    }
  };
}

const CUSTOM_COMMANDS = [
  defineCommand('uname', guarded((args) => unameHandler(args))),
  defineCommand('id', guarded((args) => idHandler(args))),
  // M2c PoC: read-only git subset on the engine thread (isomorphic-git, lazy
  // import, never writes/never uses the network). Not added to COMMAND_NAMES:
  // provider-level executable lookup (official workspace-changes etc.) stays
  // unchanged until the write-side contract is evaluated.
  defineCommand('git', guarded((args, ctx) => runGitCli(args, ctx))),
  // Offline sqlite3 on the engine thread via native node:sqlite (DatabaseSync).
  // Path/SQL confinement reads ctx.fs.iosWritableRoots (policy writable roots).
  defineCommand('sqlite3', guarded((args, ctx) => runSqliteCli(args, ctx))),
  // Explicitly authorized minimal HTTPS GET/HEAD; never enabled by default.
  defineCommand('curl', guarded((args, ctx) => runCurlCli(args, ctx))),
  // Explicitly configured + policy-authorized tea-room FileBrowser bridge.
  defineCommand('tea-room', guarded((args, ctx) => runTeaRoomCli(args, ctx))),
  defineCommand('node', guarded((args, ctx) => runNodeCli(args, ctx, {
    // child_process commands run in a fresh interpreter over the SAME confined
    // filesystem view and with the same custom commands as the bash tool.
    runShell: (script, options) => {
      const childEnv = normalizeEnv(options.env);
      const interpreter = createInterpreter(ctx.fs, options.cwd, childEnv);
      return interpreter.exec(script, {
        cwd: options.cwd,
        env: childEnv,
        replaceEnv: true,
        rawScript: true,
        stdin: options.stdin ?? '',
        signal: options.signal,
      });
    },
  }))),
];

/** One interpreter over the given filesystem view. State resets per exec(). */
export function createInterpreter(fsView, cwd, env) {
  return new Bash({
    fs: fsView,
    cwd,
    env,
    commands: ENABLED_COMMANDS,
    customCommands: CUSTOM_COMMANDS,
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

/**
 * Keep only string env values; put the interpreter's stub dirs first on PATH.
 * Canonicalize the path-valued variables shell tools use (HOME/TMPDIR/...):
 * on iOS `TMPDIR` is `/var/...` while writable mounts use the realpath
 * `/private/var/...`, and just-bash matches mount points lexically. Without
 * this, `rm "$TMPDIR/file"` hits the read-only overlay even though the same
 * path is writable through Node's host fs (and through canonical paths).
 */
export function normalizeEnv(env) {
  const result = {};
  for (const [key, value] of Object.entries(env ?? {})) {
    if (typeof value === 'string') result[key] = value;
  }
  delete result.PWD;
  delete result.OLDPWD;
  for (const key of ['HOME', 'TMPDIR', 'TMP', 'TEMP']) {
    const value = result[key];
    if (typeof value !== 'string' || !path.isAbsolute(value)) continue;
    try { result[key] = fs.realpathSync.native(value); } catch { /* keep original if not resolvable */ }
  }
  const existing = (result.PATH ?? '').split(':').filter((entry) => entry && entry !== '/bin' && entry !== '/usr/bin');
  result.PATH = ['/bin', '/usr/bin', ...existing].join(':');
  return result;
}
