// Offline in-process `git` subset for the iOS runtime (M2c / task-42).
//
// iOS has no native git, no fork/exec, and the Node worker is restricted, so
// `git` runs on the engine thread as a just-bash custom command, like rg.
// The object database / index / refs parsing is done by isomorphic-git
// (pure JS, pinned in nodejs-project/package.json); this module only adds a
// small, offline CLI on top of it.
//
// Guarantees of this module:
//  - read commands never write (statusMatrix is called with refresh:false);
//  - write commands (init/add/commit/branch/checkout/switch/config) only touch
//    the repository root and `.git` inside the policy writable roots
//    (workspace/tmp), with canonical parent + final-target checks so symlinked
//    paths cannot escape; config writes are limited to local user.name/user.email;
//  - never opens a network connection (clone/fetch/pull/push are refused,
//    only local offline APIs are called);
//  - every subcommand/flag outside the documented subset fails loudly with a
//    non-zero exit code instead of being silently ignored or faked.
//
// Not a full git: no history rewriting, no staging/committing, no remotes, no
// rename detection, no merge-conflict states, no hooks/attributes/clean
// filters (.gitattributes/textconv/LFS/smudge are not applied).
// Config caveat: isomorphic-git only reads `$GIT_DIR/config`, so global/system
// settings such as `core.autocrlf` are invisible here. On Windows hosts with
// global `core.autocrlf=true` and local CRLF checkouts, files whose blob is LF
// can appear modified in `git status`/`git diff` even though native git reports
// them clean. iOS has no global gitconfig, so this only affects desktop tests.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

export const GIT_POC_VERSION = '1.45.16';
export const GIT_SUPPORTED_COMMANDS = Object.freeze([
  'status', 'log', 'diff', 'show', 'branch', 'rev-parse',
  'init', 'add', 'commit', 'checkout', 'switch', 'config',
]);

const SHORT_OID = 7;
const DIFF_CONTEXT = 3;
const MAX_LCS_CELLS = 4_000_000;

let gitModulePromise = null;
async function loadGit() {
  if (gitModulePromise === null) {
    gitModulePromise = import('isomorphic-git').catch((error) => {
      gitModulePromise = null;
      throw error;
    });
  }
  return gitModulePromise;
}

class GitFail extends Error {
  constructor(message, exitCode = 128) {
    super(message);
    this.exitCode = exitCode;
  }
}
function fatal(message) { throw new GitFail(`fatal: ${message}\n`, 128); }
function usage(message) { throw new GitFail(`${message}\n`, 129); }

const HELP = [
  'usage: git (offline iOS subset; local writes confined to workspace/tmp writable roots)',
  '',
  '  git --version | --help',
  '  git init [-b <branch>] [<dir>]',
  '  git add [-A|--all|-u|--update] <pathspec>...',
  '  git commit [-a|--all] -m <message>',
  '  git config [--local] user.name|user.email [<value>]',
  '  git branch [--list] [--show-current] | git branch <name> | git branch -d|-D <name>',
  '  git checkout -b <name> [<HEAD>] | git checkout <existing-branch>',
  '  git switch -c <name> [<HEAD>] | git switch <existing-branch>',
  '  git status [--short|-s] [--porcelain[=v1]] [--branch|-b] [--untracked-files=no]',
  '  git log [--oneline] [--decorate[=short|full|auto|no]|--no-decorate] [-n N|--max-count=N|-N] [<ref>] [-- <path>]',
  '  git diff [--cached|--staged] [--stat|--numstat|--name-only|--name-status] [<commit> [<commit>]] [-- <path>...]',
  '  git show [--stat|--numstat|--name-only|--name-status] [-s|--no-patch] [<ref>]',
  '  git rev-parse [--is-inside-work-tree|--show-toplevel|--absolute-git-dir|--abbrev-ref|--short[=N]|--verify [--quiet]] [<ref>...]',
  '',
  'Global: -C <dir> (repeatable), --no-pager, --no-optional-locks.',
  'Refused: merge/rebase/reset/restore/rm/mv/tag/stash/clean/apply/worktree/submodule/gc/prune/reflog/am/format-patch.',
  'Offline: clone/fetch/pull/push/ls-remote/remote are not implemented (network is never used).',
  'Revisions: HEAD, branch/tag names, full or abbreviated object ids, with ~N / ^N suffixes.',
  '',
].join('\n');

function tr(text) { return String(text ?? ''); }
function pad2(value) { return String(value).padStart(2, '0'); }
function toPosix(value) { return String(value).split(path.sep).join('/'); }

// ---------------------------------------------------------------------------
// Write boundary: canonical parent + final target inside policy writable roots
// ---------------------------------------------------------------------------

function comparableGitPath(value) {
  const resolved = path.resolve(value);
  return process.platform === 'win32' ? resolved.toLowerCase() : resolved;
}
function isGitInside(parent, child) {
  const p = comparableGitPath(parent);
  const c = comparableGitPath(child);
  if (c === p) return true;
  const prefix = p.endsWith(path.sep) ? p : `${p}${path.sep}`;
  return c.startsWith(prefix);
}
function nearestExistingCanonical(target) {
  let current = path.resolve(target);
  const suffix = [];
  for (;;) {
    try {
      const real = typeof fs.realpathSync.native === 'function'
        ? fs.realpathSync.native(current)
        : fs.realpathSync(current);
      return suffix.length === 0 ? real : path.join(real, ...suffix.reverse());
    } catch {
      const parent = path.dirname(current);
      if (parent === current) return path.resolve(target);
      suffix.push(path.basename(current));
      current = parent;
    }
  }
}
function resolveWritableRoots(options, ctx) {
  const raw = options.writableRoots !== undefined ? options.writableRoots : ctx?.fs?.iosWritableRoots;
  if (raw === null) return null; // danger-full-access explicitly granted
  return Array.isArray(raw) ? raw.map((root) => path.resolve(String(root))) : [];
}
function assertWritableEntry(target, roots, label) {
  if (roots === null) return;
  const canonical = nearestExistingCanonical(target);
  if (roots.some((root) => isGitInside(root, canonical))) return;
  fatal(`${label} outside writable roots: ${target}`);
}
function assertWritableFinal(target, roots, label) {
  assertWritableEntry(target, roots, label);
  if (roots === null) return;
  let canonical;
  try {
    canonical = typeof fs.realpathSync.native === 'function'
      ? fs.realpathSync.native(target)
      : fs.realpathSync(target);
  } catch { return; } // new file: parent already canonicalized
  if (roots.some((root) => isGitInside(root, canonical))) return;
  fatal(`${label} resolves outside writable roots: ${target}`);
}
function assertRepoWritable(repo, roots) {
  assertWritableFinal(repo.dir, roots, 'repository');
  assertWritableFinal(repo.gitdir, roots, 'git directory');
}
function validateRefName(name) {
  const text = String(name);
  if (!text || text.startsWith('-') || text.startsWith('/') || text.endsWith('/')
    || text.includes('..') || text.includes('//') || /[\s~^:?*[\\]/.test(text)
    || text === 'HEAD' || text === '@' || text.startsWith('refs/')) {
    fatal(`invalid branch name '${text}'`);
  }
}
async function gitIdentity(git, repo) {
  let name;
  let email;
  try { name = await git.getConfig({ ...api(repo), path: 'user.name' }); } catch { name = undefined; }
  try { email = await git.getConfig({ ...api(repo), path: 'user.email' }); } catch { email = undefined; }
  if (typeof name !== 'string' || !name.trim() || typeof email !== 'string' || !email.trim()) {
    throw new GitFail(
      'fatal: 缺少提交身份：请在仓库本地 .git/config 设置 user.name 与 user.email\n'
      + '  git config user.name "Your Name"\n'
      + '  git config user.email "you@example.com"\n'
      + '（离线子集不读取宿主全局/系统 git config，也不使用宿主凭据）\n', 128);
  }
  return { name: name.trim(), email: email.trim() };
}

/** Map a host path (possibly `/C:/...` on Windows tests) to a native host path. */
function hostFromVirtual(value, baseHost) {
  const raw = String(value);
  if (process.platform !== 'win32') return path.resolve(baseHost, raw);
  const driveAbsolute = /^\/([A-Za-z]):(?:\/|$)/.exec(raw);
  if (driveAbsolute !== null) {
    const rest = raw.slice(3).replace(/\//g, '\\');
    return rest.length > 0 ? `${driveAbsolute[1]}:${rest}` : `${driveAbsolute[1]}:\\`;
  }
  if (/^[A-Za-z]:[\\/]/.test(raw)) return path.resolve(raw);
  return path.resolve(baseHost, raw.replace(/\//g, '\\'));
}

/** C-style quoting compatible with core.quotePath for unusual characters. */
function quoteGitPath(value) {
  if (!/[\x00-\x1f"\\\x7f-\xff]/.test(value)) return value;
  let out = '"';
  for (const byte of Buffer.from(value, 'utf8')) {
    if (byte === 0x22) out += '\\"';
    else if (byte === 0x5c) out += '\\\\';
    else if (byte === 0x07) out += '\\a';
    else if (byte === 0x08) out += '\\b';
    else if (byte === 0x09) out += '\\t';
    else if (byte === 0x0a) out += '\\n';
    else if (byte === 0x0b) out += '\\v';
    else if (byte === 0x0c) out += '\\f';
    else if (byte === 0x0d) out += '\\r';
    else if (byte < 0x20 || byte >= 0x7f) out += `\\${byte.toString(8).padStart(3, '0')}`;
    else out += String.fromCharCode(byte);
  }
  return `${out}"`;
}

function gitDate(timestamp, timezoneOffset) {
  // isomorphic-git stores the git timezone as minutes west of UTC (+0530 -> -330).
  const eastMinutes = -Number(timezoneOffset || 0);
  const local = new Date((Number(timestamp) + eastMinutes * 60) * 1000);
  const days = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  const sign = eastMinutes >= 0 ? '+' : '-';
  const abs = Math.abs(eastMinutes);
  return `${days[local.getUTCDay()]} ${months[local.getUTCMonth()]} ${local.getUTCDate()} ${pad2(local.getUTCHours())}:${pad2(local.getUTCMinutes())}:${pad2(local.getUTCSeconds())} ${local.getUTCFullYear()} ${sign}${pad2(Math.floor(abs / 60))}${pad2(abs % 60)}`;
}

function formatAuthor(author) {
  return `${author.name} <${author.email}>`;
}

// ---------------------------------------------------------------------------
// Repository discovery
// ---------------------------------------------------------------------------

function readHeadFile(gitdir) {
  try {
    const text = fs.readFileSync(path.join(gitdir, 'HEAD'), 'utf8').trim();
    const symbolic = /^ref:\s*(.+)$/.exec(text);
    if (symbolic !== null) return { symbolic: symbolic[1] };
    if (/^[0-9a-f]{40,64}$/i.test(text)) return { oid: text.toLowerCase() };
  } catch { /* reported by caller */ }
  return {};
}

async function resolveGitdir(root) {
  let gitdir = path.join(root, '.git');
  try {
    const stats = fs.statSync(gitdir);
    if (stats.isFile()) {
      const match = /^gitdir:\s*(.+?)\s*$/m.exec(fs.readFileSync(gitdir, 'utf8'));
      if (match !== null) gitdir = path.resolve(root, match[1]);
    }
  } catch { /* keep default */ }
  try { gitdir = fs.realpathSync.native(gitdir); } catch { /* keep default */ }
  return gitdir;
}

async function openRepo(git, cwdHost) {
  let root;
  try {
    root = await git.findRoot({ fs, filepath: cwdHost });
  } catch {
    fatal('not a git repository (or any of the parent directories): .git');
  }
  // isomorphic-git returns "." when no repository is found (it does not throw),
  // so require an absolute root that really contains a .git entry.
  if (typeof root !== 'string' || !path.isAbsolute(root)) fatal('not a git repository (or any of the parent directories): .git');
  try { root = fs.realpathSync.native(root); } catch { root = path.resolve(root); }
  if (!fs.existsSync(path.join(root, '.git'))) fatal('not a git repository (or any of the parent directories): .git');
  const gitdir = await resolveGitdir(root);
  let cwd = cwdHost;
  try { cwd = fs.realpathSync.native(cwdHost); } catch { /* keep */ }
  const relative = toPosix(path.relative(root, cwd));
  const prefix = relative === '' || relative === '.' ? '' : (relative.startsWith('..') ? '' : relative.replace(/\/+$/, ''));
  const repo = { dir: root, gitdir, cwd, prefix };
  return repo;
}

function api(repo) {
  return { fs, dir: repo.dir, gitdir: repo.gitdir };
}

function repoAbs(repo, repoRel) {
  return path.join(repo.dir, ...repoRel.split('/'));
}

/** Path shown by git: relative to the invocation cwd, slash-separated. */
function displayPath(repo, repoRel) {
  const rel = toPosix(path.relative(repo.cwd, repoAbs(repo, repoRel)));
  return rel === '' ? path.posix.basename(repoRel) : rel;
}

/** Resolve a user pathspec (relative to cwd or absolute) to a repo-root-relative path. */
function pathspecToRepo(repo, spec) {
  const raw = String(spec);
  if (raw === '' || raw === '.') return repo.prefix;
  let candidate;
  if (path.isAbsolute(raw) && !/^\/[A-Za-z]:/.test(raw)) {
    const rel = toPosix(path.relative(repo.dir, path.resolve(raw)));
    if (rel.startsWith('..')) fatal(`'${raw}' is outside repository`);
    candidate = rel;
  } else {
    const joined = repo.prefix === '' ? raw : `${repo.prefix}/${raw}`;
    candidate = path.posix.normalize(joined);
    if (candidate.startsWith('../') || candidate === '..') fatal(`'${raw}' is outside repository`);
  }
  return candidate.replace(/\/+$/, '').replace(/^\.\//, '');
}

function underPathspec(repoRel, specs) {
  if (specs === null || specs.length === 0) return true;
  return specs.some((spec) => spec === '' || repoRel === spec || repoRel.startsWith(`${spec}/`));
}

async function readHead(git, repo) {
  let branch = null;
  try {
    const value = await git.currentBranch({ ...api(repo), full: false });
    if (typeof value === 'string' && value.length > 0) branch = value;
  } catch { /* detached or unborn */ }
  let oid = null;
  try { oid = await git.resolveRef({ ...api(repo), ref: 'HEAD' }); } catch { oid = null; }
  if (branch === null) {
    const head = readHeadFile(repo.gitdir);
    if (typeof head.symbolic === 'string' && head.symbolic.startsWith('refs/heads/') && oid === null) branch = head.symbolic.slice('refs/heads/'.length);
  }
  return { branch, oid };
}

async function resolveRefMaybe(git, repo, ref) {
  try {
    const oid = await git.resolveRef({ ...api(repo), ref });
    return typeof oid === 'string' ? oid : null;
  } catch {
    return null;
  }
}

async function peelToCommitOid(git, repo, oid, label) {
  let current = oid;
  for (let depth = 0; depth < 16; depth += 1) {
    let object;
    try { object = await git.readObject({ ...api(repo), oid: current }); } catch { fatal(`bad object ${current} (while resolving '${label}')`); }
    if (object.type === 'commit') return { oid: current, commit: object.object };
    if (object.type === 'tag') { current = object.object.object; continue; }
    fatal(`object ${current} is a ${object.type}, not a commit (while resolving '${label}')`);
  }
  fatal(`tag chain too deep for '${label}'`);
}

/**
 * Resolve a revision: HEAD, branch, tag, full/abbrev oid, with optional
 * chains of ~N (Nth first-parent ancestor) and ^N (Nth parent) suffixes.
 */
async function resolveRevision(git, repo, expression) {
  const text = String(expression);
  const match = /^(.*?)((?:[~^]\d*)*)$/.exec(text);
  const base = match[1];
  const suffix = match[2];
  if (base === '') fatal(`ambiguous argument '${text}': unknown revision or path not in the working tree.`);
  const rawOid = await resolveRefMaybe(git, repo, base);
  if (rawOid === null) fatal(`ambiguous argument '${text}': unknown revision or path not in the working tree.`);
  let current = await peelToCommitOid(git, repo, rawOid, text);
  const tokens = suffix.match(/[~^]\d*/g) || [];
  for (const token of tokens) {
    const kind = token[0];
    const countText = token.slice(1);
    const count = countText === '' ? 1 : Number.parseInt(countText, 10);
    if (!Number.isFinite(count) || count < 1) fatal(`invalid revision suffix '${token}' in '${text}'`);
    if (kind === '~') {
      for (let step = 0; step < count; step += 1) {
        const parent = current.commit.parent && current.commit.parent[0];
        if (!parent) fatal(`ambiguous argument '${text}': unknown revision (no parent)`);
        current = await peelToCommitOid(git, repo, parent, text);
      }
    } else if (count === 1 && current.commit.parent && current.commit.parent.length > 0) {
      current = await peelToCommitOid(git, repo, current.commit.parent[0], text);
    } else if (count >= 2 && current.commit.parent && current.commit.parent.length >= count) {
      current = await peelToCommitOid(git, repo, current.commit.parent[count - 1], text);
    } else {
      fatal(`ambiguous argument '${text}': unknown revision (no parent ${count})`);
    }
  }
  return { oid: current.oid, commit: current.commit };
}

// ---------------------------------------------------------------------------
// git status (read-only)
// ---------------------------------------------------------------------------

const STATUS_TABLE = {
  '000': '',
  '003': 'AD',
  '020': '??',
  '022': 'A ',
  '023': 'AM',
  '100': 'D ',
  '101': ' D',
  '103': 'MD',
  '110': 'D \u0000??',
  '111': '',
  '113': 'MM',
  '120': 'D \u0000??',
  '121': ' M',
  '122': 'M ',
  '123': 'MM',
};

async function readStatusEntries(git, repo) {
  const rows = await git.statusMatrix({ ...api(repo), refresh: false });
  const inScope = rows.filter((row) => repo.prefix === '' || row[0] === repo.prefix || row[0].startsWith(`${repo.prefix}/`));
  // Directories that contain at least one tracked (HEAD or index) entry are
  // never collapsed; a wholly untracked directory is shown as `dir/` (git's
  // default --untracked-files=normal behavior).
  const trackedDirs = new Set();
  for (const [repoRel, head, , stage] of inScope) {
    if (head === 0 && stage === 0) continue;
    let slash = repoRel.lastIndexOf('/');
    while (slash > 0) {
      trackedDirs.add(repoRel.slice(0, slash));
      slash = repoRel.lastIndexOf('/', slash - 1);
    }
  }
  const collapsed = new Set();
  const entries = [];
  for (const row of inScope) {
    const repoRel = row[0];
    const codes = STATUS_TABLE[`${row[1]}${row[2]}${row[3]}`];
    if (!codes) continue;
    if (codes === '??') {
      const parts = repoRel.split('/');
      let dir = null;
      for (let k = 1; k < parts.length; k += 1) {
        const candidate = parts.slice(0, k).join('/');
        if (!trackedDirs.has(candidate)) { dir = candidate; break; }
      }
      if (dir !== null) {
        if (collapsed.has(dir)) continue;
        collapsed.add(dir);
        entries.push({ x: '?', y: '?', repoRel: `${dir}/`, path: `${displayPath(repo, dir)}/` });
        continue;
      }
    }
    for (const code of codes.split('\u0000')) {
      if (code === '') continue;
      entries.push({ x: code[0], y: code[1], repoRel, path: displayPath(repo, repoRel) });
    }
  }
  // isomorphic-git's status matrix only compares blob contents: a mode-only
  // change (e.g. `chmod +x file` + `git add`) is reported as clean. Git does
  // report it, so merge the index/worktree mode bits back in here.
  try {
    const rawRows = new Map(inScope.map((row) => [row[0], row]));
    const stageMap = await stageEntries(git, repo);
    const headOid = await resolveRefMaybe(git, repo, 'HEAD');
    const headMap = headOid === null ? new Map() : await treeEntries(git, repo, headOid);
    for (const [repoRel, stageEntry] of stageMap) {
      if (repo.prefix !== '' && !(repoRel === repo.prefix || repoRel.startsWith(`${repo.prefix}/`))) continue;
      const row = rawRows.get(repoRel);
      if (!row || row[3] === 0) continue;
      const headEntry = headMap.get(repoRel) ?? null;
      let override = null;
      if (headEntry !== null && headEntry.oid === stageEntry.oid && headEntry.mode !== stageEntry.mode) {
        override = { x: 'M', y: row[2] === 0 ? 'D' : (row[2] === 2 ? 'M' : ' ') };
      }
      if (row[2] === 1) {
        // Workdir content still equals HEAD. When the index blob is the HEAD
        // blob, any workdir mode difference is a pure worktree mode change.
        const workMode = workdirModeOf(repo, repoRel);
        if (workMode !== null && workMode !== stageEntry.mode && headEntry !== null && headEntry.oid === stageEntry.oid) {
          const existingX = entries.find((entry) => entry.repoRel === repoRel && !(entry.x === '?' && entry.y === '?'))?.x;
          override = { x: override ? override.x : (existingX ?? ' '), y: 'M' };
        }
      }
      if (override !== null) {
        for (let i = entries.length - 1; i >= 0; i -= 1) if (entries[i].repoRel === repoRel && !(entries[i].x === '?' && entries[i].y === '?')) entries.splice(i, 1);
        entries.push({ x: override.x, y: override.y, repoRel, path: displayPath(repo, repoRel) });
      }
    }
  } catch { /* mode augmentation is best-effort; content status remains authoritative */ }
  entries.sort((a, b) => (a.repoRel < b.repoRel ? -1 : a.repoRel > b.repoRel ? 1 : 0));
  return entries;
}

function statusBranchLine(head) {
  if (head.branch !== null && head.oid === null) return `## No commits yet on ${head.branch}`;
  if (head.branch !== null) return `## ${head.branch}`;
  if (head.oid !== null) return '## HEAD (no branch)';
  return '## No commits yet on (unknown)';
}

const LONG_LABELS = { M: 'modified:   ', A: 'new file:   ', D: 'deleted:    ', R: 'renamed:    ', C: 'copied:     ', T: 'typechange: ', U: 'unmerged:   ' };

function renderStatusLong(repo, head, entries) {
  const lines = [];
  if (head.branch !== null) lines.push(`On branch ${head.branch}`);
  else if (head.oid !== null) lines.push(`HEAD detached at ${head.oid.slice(0, SHORT_OID)}`);
  else lines.push('Not currently on any branch.');
  const unborn = head.oid === null && head.branch !== null;
  if (unborn) lines.push('', 'No commits yet', '');
  if (entries.length === 0) {
    lines.push(unborn ? 'nothing to commit (create/copy files and use "git add" to track)' : 'nothing to commit, working tree clean');
    return `${lines.join('\n')}\n`;
  }
  const staged = entries.filter((e) => e.x !== '?' && e.x !== ' ');
  const unstaged = entries.filter((e) => e.x !== '?' && e.y !== ' ' && e.y !== '?');
  const untracked = entries.filter((e) => e.x === '?' && e.y === '?');
  const label = (code) => LONG_LABELS[code] ?? 'changed:    ';
  if (staged.length > 0) {
    lines.push('Changes to be committed:');
    lines.push('  (use "git restore --staged <file>..." to unstage)');
    for (const entry of staged) lines.push(`\t${label(entry.x)}${entry.path}`);
    lines.push('');
  }
  if (unstaged.length > 0) {
    lines.push('Changes not staged for commit:');
    lines.push(`  (use "${unstaged.some((e) => e.y === 'D') ? 'git add/rm' : 'git add'} <file>..." to update what will be committed)`);
    lines.push('  (use "git restore <file>..." to discard changes in working directory)');
    for (const entry of unstaged) lines.push(`\t${label(entry.y)}${entry.path}`);
    lines.push('');
  }
  if (untracked.length > 0) {
    lines.push('Untracked files:');
    lines.push('  (use "git add <file>..." to include in what will be committed)');
    for (const entry of untracked) lines.push(`\t${entry.path}`);
    lines.push('');
  }
  if (staged.length === 0 && (unstaged.length > 0 || untracked.length > 0)) {
    lines.push(unstaged.length > 0
      ? 'no changes added to commit (use "git add" and/or "git commit -a")'
      : 'nothing added to commit but untracked files present (use "git add" to track)');
  }
  return `${lines.join('\n')}\n`;
}

async function gitStatus(git, repo, args) {
  let short = false;
  let branch = false;
  let untracked = 'normal';
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i];
    if (arg === '--short' || arg === '--porcelain') { short = true; continue; }
    if (arg.startsWith('--porcelain=')) {
      const value = arg.slice('--porcelain='.length);
      if (value === 'v1') { short = true; continue; }
      usage(`error: unsupported option '${arg}' for git status (only --porcelain=v1 is available)`);
    }
    if (arg === '--branch') { branch = true; continue; }
    if (arg === '--long') { short = false; continue; }
    if (arg === '--untracked-files' || arg.startsWith('--untracked-files=')) {
      let value;
      if (arg === '--untracked-files') { i += 1; value = args[i]; } else value = arg.slice('--untracked-files='.length);
      if (value === 'no' || value === 'normal') { untracked = value; continue; }
      usage(`error: unsupported value '${String(value)}' for --untracked-files (no|normal only)`);
    }
    if (/^-[a-zA-Z]+$/.test(arg)) {
      for (const flag of arg.slice(1)) {
        if (flag === 's') short = true;
        else if (flag === 'b') branch = true;
        else usage(`error: unknown option '-${flag}' for git status`);
      }
      continue;
    }
    if (arg === '--') usage('error: pathspec filtering for git status is not supported by this PoC');
    usage(`error: unknown argument '${arg}' for git status`);
  }
  if (!short) branch = false;
  const head = await readHead(git, repo);
  let entries;
  try { entries = await readStatusEntries(git, repo); } catch (error) { fatal(`status failed: ${error?.message ?? error}`); }
  if (untracked === 'no') entries = entries.filter((e) => !(e.x === '?' && e.y === '?'));
  if (short) {
    let out = branch ? `${statusBranchLine(head)}\n` : '';
    for (const entry of entries) out += `${entry.x}${entry.y} ${quoteGitPath(entry.path)}\n`;
    return out;
  }
  return renderStatusLong(repo, head, entries);
}

// ---------------------------------------------------------------------------
// git log
// ---------------------------------------------------------------------------

async function decorationMap(git, repo, head) {
  const map = new Map();
  const add = (oid, label) => {
    if (!oid) return;
    if (!map.has(oid)) map.set(oid, []);
    if (!map.get(oid).includes(label)) map.get(oid).push(label);
  };
  if (head.branch !== null && head.oid !== null) add(head.oid, `HEAD -> ${head.branch}`);
  else if (head.oid !== null) add(head.oid, 'HEAD');
  let tags = [];
  try { tags = await git.listTags({ ...api(repo) }); } catch { tags = []; }
  for (const tag of [...tags].sort()) {
    const raw = await resolveRefMaybe(git, repo, `refs/tags/${tag}`);
    if (raw === null) continue;
    try {
      const peeled = await peelToCommitOid(git, repo, raw, tag);
      add(peeled.oid, `tag: ${tag}`);
    } catch { /* tag pointing at a non-commit is not shown */ }
  }
  let branches = [];
  try { branches = await git.listBranches({ ...api(repo) }); } catch { branches = []; }
  for (const name of [...branches].sort()) {
    if (name === head.branch) continue;
    const oid = await resolveRefMaybe(git, repo, `refs/heads/${name}`);
    if (oid !== null) add(oid, name);
  }
  return map;
}

function subjectOf(message) {
  const text = String(message ?? '');
  const index = text.indexOf('\n');
  return index < 0 ? text : text.slice(0, index);
}

function renderMediumCommit(commit, decoration) {
  const lines = [];
  lines.push(`commit ${commit.oid}${decoration ? ` (${decoration})` : ''}`);
  if (commit.commit.parent && commit.commit.parent.length > 1) lines.push(`Merge: ${commit.commit.parent.map((p) => p.slice(0, SHORT_OID)).join(' ')}`);
  lines.push(`Author: ${formatAuthor(commit.commit.author)}`);
  lines.push(`Date:   ${gitDate(commit.commit.author.timestamp, commit.commit.author.timezoneOffset)}`);
  lines.push('');
  const message = String(commit.commit.message ?? '');
  const body = message.endsWith('\n') ? message.slice(0, -1) : message;
  for (const line of body.split('\n')) lines.push(`    ${line}`);
  return `${lines.join('\n')}\n`;
}

async function gitLog(git, repo, args) {
  let oneline = false;
  let decorate = false;
  let maxCount = null;
  let ref = null;
  let pathSpec = null;
  let afterDash = false;
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i];
    if (afterDash) {
      if (pathSpec !== null) usage('error: multiple paths for git log are not supported by this PoC');
      pathSpec = pathspecToRepo(repo, arg);
      continue;
    }
    if (arg === '--') { afterDash = true; continue; }
    if (arg === '--oneline') { oneline = true; continue; }
    if (arg === '--decorate') { decorate = true; continue; }
    if (arg === '--no-decorate') { decorate = false; continue; }
    if (arg.startsWith('--decorate=')) {
      const value = arg.slice('--decorate='.length);
      if (value === 'no') decorate = false;
      else if (value === 'short' || value === 'full' || value === 'auto') decorate = true;
      else usage(`error: unsupported value '${value}' for --decorate`);
      continue;
    }
    if (arg === '--no-color' || arg === '--color=never') continue;
    if (arg === '-n' || arg === '--max-count') {
      i += 1;
      const value = args[i];
      if (value === undefined || !/^\d+$/.test(value)) usage(`error: option '${arg}' requires a non-negative number`);
      maxCount = Number.parseInt(value, 10);
      continue;
    }
    if (/^-n\d+$/.test(arg)) { maxCount = Number.parseInt(arg.slice(2), 10); continue; }
    if (arg.startsWith('--max-count=')) {
      const value = arg.slice('--max-count='.length);
      if (!/^\d+$/.test(value)) usage("error: option '--max-count' requires a non-negative number");
      maxCount = Number.parseInt(value, 10);
      continue;
    }
    if (/^-\d+$/.test(arg)) { maxCount = Number.parseInt(arg.slice(1), 10); continue; }
    if (arg.startsWith('-')) usage(`error: unsupported option '${arg}' for git log (read-only PoC supports --oneline, --decorate, -n/--max-count, -- <path>)`);
    if (ref !== null) usage('error: multiple revisions for git log are not supported by this PoC');
    ref = arg;
  }
  const head = await readHead(git, repo);
  let commits;
  try {
    commits = await git.log({
      ...api(repo),
      ref: ref ?? 'HEAD',
      ...(maxCount !== null ? { depth: maxCount } : {}),
      ...(pathSpec !== null && pathSpec !== '' ? { filepath: pathSpec, force: true } : {}),
    });
  } catch (error) {
    if (ref === null && head.oid === null) fatal(`your current branch '${head.branch ?? 'HEAD'}' does not have any commits yet`);
    fatal(`bad revision '${ref ?? 'HEAD'}' or history could not be read: ${error?.message ?? error}`);
  }
  if (maxCount === 0) commits = [];
  let decorations = null;
  if (decorate) decorations = await decorationMap(git, repo, head);
  if (oneline) {
    let out = '';
    for (const commit of commits) {
      const labels = decorations?.get(commit.oid);
      const decoration = labels && labels.length > 0 ? ` (${labels.join(', ')})` : '';
      out += `${commit.oid.slice(0, SHORT_OID)}${decoration} ${subjectOf(commit.commit.message)}\n`;
    }
    return out;
  }
  const blocks = commits.map((commit) => {
    const labels = decorations?.get(commit.oid);
    const decoration = labels && labels.length > 0 ? labels.join(', ') : '';
    return renderMediumCommit(commit, decoration);
  });
  return blocks.join('\n');
}

// ---------------------------------------------------------------------------
// Diffs (trees + index read through isomorphic-git; worktree read directly)
// ---------------------------------------------------------------------------

function blobOid(buffer) {
  return crypto.createHash('sha1').update(`blob ${buffer.length}\0`).update(buffer).digest('hex');
}

function isBinaryBuffer(buffer) {
  if (!buffer || buffer.length === 0) return false;
  const limit = Math.min(buffer.length, 8000);
  for (let i = 0; i < limit; i += 1) if (buffer[i] === 0) return true;
  return false;
}

async function walkBlobMap(git, repo, tree) {
  const map = new Map();
  await git.walk({
    ...api(repo),
    trees: [tree],
    map: async (filepath, entries) => {
      const entry = entries[0];
      if (!entry) return;
      const type = await entry.type();
      if (type !== 'blob') return; // trees, gitlinks/submodules handled by the walker itself
      map.set(filepath, { oid: await entry.oid(), mode: await entry.mode(), source: 'object', content: null });
    },
  });
  return map;
}

async function treeEntries(git, repo, ref) {
  return walkBlobMap(git, repo, git.TREE({ ref }));
}

async function stageEntries(git, repo) {
  return walkBlobMap(git, repo, git.STAGE());
}

/** Read-only worktree snapshot of one tracked path (null when deleted / not a file). */
function workdirModeOf(repo, repoRel) {
  let stats;
  try { stats = fs.lstatSync(repoAbs(repo, repoRel)); } catch { return null; }
  if (stats.isSymbolicLink()) return 0o120000;
  if (!stats.isFile()) return null;
  return (stats.mode & 0o111) !== 0 ? 0o100755 : 0o100644;
}

function workdirEntry(repo, repoRel) {
  const absolute = repoAbs(repo, repoRel);
  let stats;
  try { stats = fs.lstatSync(absolute); } catch (error) { if (error?.code === 'ENOENT' || error?.code === 'ENOTDIR') return null; throw error; }
  if (stats.isSymbolicLink()) {
    let target;
    try { target = fs.readlinkSync(absolute); } catch { return null; }
    const content = Buffer.from(target, 'utf8');
    return { oid: blobOid(content), mode: 0o120000, source: 'workdir', content };
  }
  if (!stats.isFile()) return null;
  const content = fs.readFileSync(absolute);
  const mode = (stats.mode & 0o111) !== 0 ? 0o100755 : 0o100644;
  return { oid: blobOid(content), mode, source: 'workdir', content };
}

async function entryContent(git, repo, entry) {
  if (!entry) return Buffer.alloc(0);
  if (entry.content instanceof Buffer) return entry.content;
  if (typeof entry.content === 'string') return Buffer.from(entry.content, 'utf8');
  const result = await git.readBlob({ ...api(repo), oid: entry.oid });
  const buffer = Buffer.from(result?.blob ?? result);
  entry.content = buffer;
  return buffer;
}

function diffCounts(a, b) { return a === b ? 0 : 1; }

function compareEntry(oldEntry, newEntry) {
  if (!oldEntry && newEntry) return 'A';
  if (oldEntry && !newEntry) return 'D';
  if (oldEntry && newEntry) return diffCounts(oldEntry.oid, newEntry.oid) || diffCounts(oldEntry.mode, newEntry.mode) ? 'M' : null;
  return null;
}

/**
 * Build the list of changes for the requested comparison.
 * mode: 'worktree' (index -> worktree), 'cached' (HEAD tree -> index),
 *       'commit' (commit tree -> worktree), 'commits' (tree1 -> tree2).
 */
async function collectChanges(git, repo, mode, left, right, specs) {
  const oldMap = new Map();
  let newMap = new Map();
  if (mode === 'worktree') {
    for (const [p, e] of await stageEntries(git, repo)) oldMap.set(p, e);
  } else if (mode === 'cached') {
    if (left.oid !== null) for (const [p, e] of await treeEntries(git, repo, left.oid)) oldMap.set(p, e);
    for (const [p, e] of await stageEntries(git, repo)) newMap.set(p, e);
  } else if (mode === 'commit') {
    for (const [p, e] of await treeEntries(git, repo, left.oid)) oldMap.set(p, e);
    // Only paths known to the commit or to the index are considered; untracked
    // working-tree files are never part of `git diff <commit>`.
    for (const [p, e] of await stageEntries(git, repo)) newMap.set(p, e);
  } else {
    // left.oid is null for a root commit's (empty) parent tree.
    if (left.oid !== null) for (const [p, e] of await treeEntries(git, repo, left.oid)) oldMap.set(p, e);
    if (right.oid !== null) for (const [p, e] of await treeEntries(git, repo, right.oid)) newMap.set(p, e);
  }
  const paths = new Set([...oldMap.keys(), ...newMap.keys()]);
  const changes = [];
  for (const repoRel of [...paths].sort()) {
    if (!underPathspec(repoRel, specs)) continue;
    let oldEntry = oldMap.get(repoRel) ?? null;
    let newEntry;
    if (mode === 'worktree') {
      newEntry = workdirEntry(repo, repoRel);
    } else if (mode === 'commit') {
      newEntry = workdirEntry(repo, repoRel);
    } else {
      newEntry = newMap.get(repoRel) ?? null;
    }
    const status = compareEntry(oldEntry, newEntry);
    if (status === null) continue;
    changes.push({ path: repoRel, status, oldEntry, newEntry });
  }
  return changes;
}

function analyzeChange(change) {
  if (change.analysis) return change.analysis;
  const oldBuffer = change.oldBuffer ?? Buffer.alloc(0);
  const newBuffer = change.newBuffer ?? Buffer.alloc(0);
  const binary = (change.oldEntry && isBinaryBuffer(change.oldBuffer)) || (change.newEntry && isBinaryBuffer(change.newBuffer));
  if (binary) {
    change.analysis = { binary: true, added: 0, deleted: 0, oldSize: change.oldEntry ? oldBuffer.length : null, newSize: change.newEntry ? newBuffer.length : null, oldText: '', newText: '' };
    return change.analysis;
  }
  const oldText = change.oldEntry ? oldBuffer.toString('utf8') : '';
  const newText = change.newEntry ? newBuffer.toString('utf8') : '';
  const { ops } = diffLines(oldText, newText);
  let added = 0;
  let deleted = 0;
  for (const op of ops) { if (op.t === '+') added += 1; else if (op.t === '-') deleted += 1; }
  change.analysis = { binary: false, added, deleted, oldText, newText, oldBuffer, newBuffer, ops };
  return change.analysis;
}

async function loadChangeBuffers(git, repo, changes) {
  for (const change of changes) {
    change.oldBuffer = await entryContent(git, repo, change.oldEntry);
    change.newBuffer = await entryContent(git, repo, change.newEntry);
  }
}

// --- line diff (LCS with common prefix/suffix trimming; bounded fallback) ---

function splitTextLines(text) {
  if (text === '') return { lines: [], finalNewline: true };
  const finalNewline = text.endsWith('\n');
  const body = finalNewline ? text.slice(0, -1) : text;
  return { lines: body.split('\n'), finalNewline };
}

function computeOps(oldLines, newLines) {
  const n = oldLines.length;
  const m = newLines.length;
  const ops = [];
  let prefix = 0;
  while (prefix < n && prefix < m && oldLines[prefix] === newLines[prefix]) prefix += 1;
  for (let i = 0; i < prefix; i += 1) ops.push({ t: ' ', text: oldLines[i] });
  let oldEnd = n;
  let newEnd = m;
  while (oldEnd > prefix && newEnd > prefix && oldLines[oldEnd - 1] === newLines[newEnd - 1]) { oldEnd -= 1; newEnd -= 1; }
  const a = oldLines.slice(prefix, oldEnd);
  const b = newLines.slice(prefix, newEnd);
  const an = a.length;
  const bm = b.length;
  if (an === 0 || bm === 0 || an * bm > MAX_LCS_CELLS) {
    for (const line of a) ops.push({ t: '-', text: line });
    for (const line of b) ops.push({ t: '+', text: line });
  } else {
    const cols = bm + 1;
    const dp = new Uint32Array((an + 1) * cols);
    for (let i = an - 1; i >= 0; i -= 1) {
      for (let j = bm - 1; j >= 0; j -= 1) {
        dp[i * cols + j] = a[i] === b[j]
          ? dp[(i + 1) * cols + j + 1] + 1
          : Math.max(dp[(i + 1) * cols + j], dp[i * cols + j + 1]);
      }
    }
    let i = 0;
    let j = 0;
    while (i < an && j < bm) {
      if (a[i] === b[j]) { ops.push({ t: ' ', text: a[i] }); i += 1; j += 1; }
      else if (dp[(i + 1) * cols + j] >= dp[i * cols + j + 1]) { ops.push({ t: '-', text: a[i] }); i += 1; }
      else { ops.push({ t: '+', text: b[j] }); j += 1; }
    }
    while (i < an) { ops.push({ t: '-', text: a[i] }); i += 1; }
    while (j < bm) { ops.push({ t: '+', text: b[j] }); j += 1; }
  }
  for (let k = oldEnd; k < n; k += 1) ops.push({ t: ' ', text: oldLines[k] });
  return ops;
}

function diffLines(oldText, newText) {
  const oldSplit = splitTextLines(oldText);
  const newSplit = splitTextLines(newText);
  const ops = computeOps(oldSplit.lines, newSplit.lines);
  // annotate coordinates
  let oi = 0;
  let ni = 0;
  for (const op of ops) {
    if (op.t === ' ') { op.old = oi + 1; op.new = ni + 1; oi += 1; ni += 1; }
    else if (op.t === '-') { op.old = oi + 1; op.new = ni + 1; oi += 1; }
    else { op.old = oi + 1; op.new = ni + 1; ni += 1; }
  }
  return { ops, oldLines: oldSplit.lines, newLines: newSplit.lines, oldEol: oldSplit.finalNewline, newEol: newSplit.finalNewline };
}

function hunkRange(start, count) { return count === 1 ? String(start) : `${start},${count}`; }

/** Git's default hunk-header "function context": nearest preceding old line starting with [A-Za-z_$]. */
function funcContextLine(oldLines, ops, start, oldCount) {
  let before;
  if (oldCount > 0) {
    let firstOld = null;
    for (let k = start; k < ops.length; k += 1) { if (ops[k].t !== '+') { firstOld = ops[k].old; break; } }
    if (firstOld === null) return '';
    before = firstOld - 1;
  } else {
    before = ops[start].old - 1;
  }
  for (let k = before - 1; k >= 0; k -= 1) {
    const line = oldLines[k] ?? '';
    if (/^[A-Za-z_$]/.test(line)) return line.replace(/\s+$/, '').slice(0, 80);
  }
  return '';
}

function renderHunks(diff) {
  const { ops, oldLines, newLines, oldEol, newEol } = diff;
  const changes = [];
  for (let i = 0; i < ops.length; i += 1) if (ops[i].t !== ' ') changes.push(i);
  if (changes.length === 0) return '';
  let out = '';
  let idx = 0;
  while (idx < changes.length) {
    const first = changes[idx];
    let last = first;
    let next = idx + 1;
    while (next < changes.length && changes[next] - last - 1 <= DIFF_CONTEXT * 2) { last = changes[next]; next += 1; }
    const start = Math.max(0, first - DIFF_CONTEXT);
    const end = Math.min(ops.length, last + DIFF_CONTEXT + 1);
    let oldCount = 0;
    let newCount = 0;
    for (let k = start; k < end; k += 1) { if (ops[k].t !== '+') oldCount += 1; if (ops[k].t !== '-') newCount += 1; }
    let oldStart = ops[start].old;
    let newStart = ops[start].new;
    if (oldCount === 0) oldStart -= 1;
    if (newCount === 0) newStart -= 1;
    const context = funcContextLine(oldLines, ops, start, oldCount);
    out += `@@ -${hunkRange(oldStart, oldCount)} +${hunkRange(newStart, newCount)} @@${context ? ` ${context}` : ''}\n`;
    for (let k = start; k < end; k += 1) {
      const op = ops[k];
      out += `${op.t}${op.text}\n`;
      let marker = false;
      if (op.t === ' ' && !oldEol && op.old === oldLines.length) marker = true;
      if (op.t === ' ' && !newEol && op.new === newLines.length) marker = true;
      if (op.t === '-' && !oldEol && op.old === oldLines.length) marker = true;
      if (op.t === '+' && !newEol && op.new === newLines.length) marker = true;
      if (marker) out += '\\ No newline at end of file\n';
    }
    idx = next;
  }
  return out;
}

function displayPrefix(repo, repoRel) {
  const shown = displayPath(repo, repoRel);
  return shown;
}

function gitHeaderPath(prefix, shownPath) {
  return quoteGitPath(`${prefix}${shownPath}`);
}

function renderUnifiedPatch(repo, change, analysis) {
  const shown = displayPrefix(repo, change.path);
  const oldEntry = change.oldEntry;
  const newEntry = change.newEntry;
  let out = `diff --git ${gitHeaderPath('a/', shown)} ${gitHeaderPath('b/', shown)}\n`;
  const oldMode = oldEntry ? oldEntry.mode : null;
  const newMode = newEntry ? newEntry.mode : null;
  if (!oldEntry) out += `new file mode ${newMode.toString(8)}\n`;
  else if (!newEntry) out += `deleted file mode ${oldMode.toString(8)}\n`;
  else if (oldMode !== newMode) out += `old mode ${oldMode.toString(8)}\nnew mode ${newMode.toString(8)}\n`;
  const contentChanged = !oldEntry || !newEntry || oldEntry.oid !== newEntry.oid;
  if (oldEntry && newEntry && !contentChanged) return out; // mode-only change
  out += `index ${oldEntry ? oldEntry.oid.slice(0, SHORT_OID) : '0000000'}..${newEntry ? newEntry.oid.slice(0, SHORT_OID) : '0000000'}${oldEntry && newEntry && oldMode === newMode ? ` ${oldMode.toString(8)}` : ''}\n`;
  if (analysis.binary) {
    out += `Binary files ${oldEntry ? gitHeaderPath('a/', shown) : '/dev/null'} and ${newEntry ? gitHeaderPath('b/', shown) : '/dev/null'} differ\n`;
    return out;
  }
  out += `--- ${oldEntry ? gitHeaderPath('a/', shown) : '/dev/null'}\n+++ ${newEntry ? gitHeaderPath('b/', shown) : '/dev/null'}\n`;
  out += renderHunks(diffLines(analysis.oldText, analysis.newText));
  return out;
}

function shortStatPath(shown) {
  const quoted = quoteGitPath(shown);
  return quoted;
}

function renderStatLine(repo, change, analysis, width, numericWidth) {
  const shown = displayPrefix(repo, change.path);
  const label = shortStatPath(shown).padEnd(width);
  if (analysis.binary) {
    const oldSize = change.oldEntry ? analysis.oldSize : 0;
    const newSize = change.newEntry ? analysis.newSize : 0;
    return ` ${label} | Bin ${oldSize} -> ${newSize} bytes\n`;
  }
  const total = analysis.added + analysis.deleted;
  let graph = '+'.repeat(analysis.added) + '-'.repeat(analysis.deleted);
  if (graph.length > 120) graph = `${'+'.repeat(Math.round(120 * analysis.added / total))}${'-'.repeat(120 - Math.round(120 * analysis.added / total))}`;
  return ` ${label} | ${String(total).padStart(numericWidth)}${total > 0 ? ` ${graph}` : ''}\n`;
}

function plural(count, singular, pluralForm) { return count === 1 ? singular : pluralForm; }

function renderStat(repo, changes, analyses) {
  const shownWidths = changes.map((c) => shortStatPath(displayPrefix(repo, c.path)).length);
  const width = Math.max(0, ...shownWidths);
  const binaryCount = analyses.filter((a) => a.binary).length;
  const maxDigits = Math.max(0, ...analyses.filter((a) => !a.binary).map((a) => String(a.added + a.deleted).length));
  // git right-aligns the change count; when a binary line ("Bin ...") exists
  // the number column is at least as wide as that word.
  const numericWidth = Math.max(binaryCount > 0 ? 3 : 1, maxDigits);
  let out = '';
  let added = 0;
  let deleted = 0;
  for (let i = 0; i < changes.length; i += 1) {
    const analysis = analyses[i];
    out += renderStatLine(repo, changes[i], analysis, width, numericWidth);
    if (!analysis.binary) { added += analysis.added; deleted += analysis.deleted; }
  }
  let summary = ` ${changes.length} ${plural(changes.length, 'file', 'files')} changed`;
  if (added > 0 || deleted === 0) summary += `, ${added} ${plural(added, 'insertion', 'insertions')}(+)`;
  if (deleted > 0 || added === 0) summary += `, ${deleted} ${plural(deleted, 'deletion', 'deletions')}(-)`;
  if (binaryCount > 0 && added === 0 && deleted === 0) summary += `, ${binaryCount} ${plural(binaryCount, 'binary', 'binaries')}`;
  return `${out}${summary}\n`;
}

const DIFF_MODES = new Set(['stat', 'numstat', 'name-only', 'name-status', 'patch']);

async function emitChanges(git, repo, changes, mode) {
  if (changes.length === 0) return '';
  await loadChangeBuffers(git, repo, changes);
  if (mode === 'name-only') return changes.map((c) => `${quoteGitPath(displayPath(repo, c.path))}\n`).join('');
  if (mode === 'name-status') return changes.map((c) => `${c.status}\t${quoteGitPath(displayPath(repo, c.path))}\n`).join('');
  const analyses = changes.map((c) => analyzeChange(c));
  if (mode === 'numstat') {
    return changes.map((c, i) => {
      const a = analyses[i];
      const shown = quoteGitPath(displayPath(repo, c.path));
      return a.binary ? `-\t-\t${shown}\n` : `${a.added}\t${a.deleted}\t${shown}\n`;
    }).join('');
  }
  if (mode === 'stat') return renderStat(repo, changes, analyses);
  let out = '';
  for (let i = 0; i < changes.length; i += 1) out += renderUnifiedPatch(repo, changes[i], analyses[i]);
  return out;
}

async function gitDiff(git, repo, args) {
  let mode = 'patch';
  let cached = false;
  let afterDash = false;
  const revisions = [];
  const specs = [];
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i];
    if (afterDash) { specs.push(pathspecToRepo(repo, arg)); continue; }
    if (arg === '--') { afterDash = true; continue; }
    if (arg === '--cached' || arg === '--staged') { cached = true; continue; }
    if (arg === '--stat') { mode = 'stat'; continue; }
    if (arg === '--numstat') { mode = 'numstat'; continue; }
    if (arg === '--name-only') { mode = 'name-only'; continue; }
    if (arg === '--name-status') { mode = 'name-status'; continue; }
    if (arg === '-p' || arg === '--patch' || arg === '--no-color' || arg === '--color=never' || arg === '--no-renames' || arg === '--no-ext-diff') { if (arg === '-p' || arg === '--patch') mode = 'patch'; continue; }
    if (arg.startsWith('-')) usage(`error: unsupported option '${arg}' for git diff (read-only PoC supports --cached/--staged, --stat, --numstat, --name-only, --name-status, -- <path>)`);
    if (revisions.length >= 2) usage('error: too many revisions for git diff');
    revisions.push(arg);
  }
  if (cached && revisions.length > 0) usage("error: '--cached' cannot be combined with revisions in this PoC");
  // Like git, a diff started inside a subdirectory is limited to that prefix.
  const effectiveSpecs = specs.length > 0 ? specs : (repo.prefix !== '' ? [repo.prefix] : []);
  let changes;
  if (cached) {
    const head = await readHead(git, repo);
    changes = await collectChanges(git, repo, 'cached', { oid: head.oid }, null, effectiveSpecs);
  } else if (revisions.length === 0) {
    changes = await collectChanges(git, repo, 'worktree', null, null, effectiveSpecs);
  } else if (revisions.length === 1) {
    const left = await resolveRevision(git, repo, revisions[0]);
    changes = await collectChanges(git, repo, 'commit', left, null, effectiveSpecs);
  } else {
    const left = await resolveRevision(git, repo, revisions[0]);
    const right = await resolveRevision(git, repo, revisions[1]);
    changes = await collectChanges(git, repo, 'commits', left, right, effectiveSpecs);
  }
  return emitChanges(git, repo, changes, mode);
}

// ---------------------------------------------------------------------------
// git show
// ---------------------------------------------------------------------------

async function gitShow(git, repo, args) {
  let mode = 'patch';
  let noPatch = false;
  let ref = null;
  let decorate = false;
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i];
    if (arg === '--stat') { mode = 'stat'; continue; }
    if (arg === '--numstat') { mode = 'numstat'; continue; }
    if (arg === '--name-only') { mode = 'name-only'; continue; }
    if (arg === '--name-status') { mode = 'name-status'; continue; }
    if (arg === '-s' || arg === '--no-patch') { noPatch = true; continue; }
    if (arg === '-p' || arg === '--patch') { mode = 'patch'; continue; }
    if (arg === '--no-color' || arg === '--color=never' || arg === '--no-renames' || arg === '--no-ext-diff') continue;
    if (arg === '--decorate') { decorate = true; continue; }
    if (arg === '--no-decorate') { decorate = false; continue; }
    if (arg.startsWith('-')) usage(`error: unsupported option '${arg}' for git show (read-only PoC supports --stat, --numstat, --name-only, --name-status, -s/--no-patch, <ref>)`);
    if (ref !== null) usage('error: git show takes a single revision in this PoC');
    ref = arg;
  }
  const commit = await resolveRevision(git, repo, ref ?? 'HEAD');
  let decoration = '';
  if (decorate) {
    const decorated = await decorationMap(git, repo, await readHead(git, repo));
    const labels = decorated.get(commit.oid);
    if (labels && labels.length > 0) decoration = labels.join(', ');
  }
  let out = renderMediumCommit(commit, decoration);
  if (noPatch) return out;
  const parentOid = commit.commit.parent && commit.commit.parent[0];
  const left = parentOid ? { oid: parentOid } : { oid: null };
  const changes = await collectChanges(git, repo, 'commits', left, { oid: commit.oid }, null);
  const body = await emitChanges(git, repo, changes, mode);
  if (body !== '') out += `\n${body}`;
  return out;
}

// ---------------------------------------------------------------------------
// git branch
// ---------------------------------------------------------------------------

const BRANCH_WRITE_FLAGS = new Set(['-d', '-D', '--delete', '-m', '-M', '--move', '-c', '-C', '--copy', '-f', '--force', '-u', '--set-upstream-to', '--unset-upstream', '--edit-description', '--track', '--no-track', '--create-reflog']);

async function gitBranch(git, repo, args) {
  let showCurrent = false;
  let list = true;
  for (const arg of args) {
    if (arg === '--show-current') { showCurrent = true; continue; }
    if (arg === '--list' || arg === '-l') { list = true; continue; }
    if (arg === '--no-color' || arg === '--color=never') continue;
    if (arg === '-a' || arg === '--all' || arg === '-r' || arg === '--remotes') usage(`error: '${arg}' is not available: remote-tracking branches are not implemented in the read-only git PoC`);
    if (BRANCH_WRITE_FLAGS.has(arg) || arg.startsWith('--set-upstream-to=') || arg.startsWith('--delete=') || arg.startsWith('--move=')) fatal(`this git PoC is read-only: '${arg}' (branch creation/deletion/renaming) is not supported`);
    if (arg === '-v' || arg === '-vv' || arg === '--verbose') usage(`error: '${arg}' is not supported for git branch in this PoC`);
    if (arg.startsWith('-') && arg !== '-') usage(`error: unknown option '${arg}' for git branch`);
    fatal(`this git PoC is read-only: creating branch '${arg}' is not supported`);
  }
  const head = await readHead(git, repo);
  if (showCurrent) {
    if (args.length > 1) usage("error: '--show-current' cannot be combined with other arguments");
    return head.oid !== null && head.branch !== null ? `${head.branch}\n` : '';
  }
  if (!list) usage('error: unsupported git branch invocation');
  let branches = [];
  try { branches = await git.listBranches({ ...api(repo) }); } catch (error) { fatal(`cannot list branches: ${error?.message ?? error}`); }
  branches = [...branches].sort();
  let out = '';
  for (const name of branches) out += `${name === head.branch && head.oid !== null ? '* ' : '  '}${name}\n`;
  return out;
}

// ---------------------------------------------------------------------------
// git rev-parse
// ---------------------------------------------------------------------------

async function gitRevParse(git, repo, args) {
  if (args.length === 0) usage('usage: git rev-parse <option>|<ref>...');
  let verify = false;
  let quiet = false;
  let onlyOption = false;
  let abbrevRef = false;
  let short = 0;
  const outputs = [];
  const handleRef = async (token, mode) => {
    if (mode === 'verify') {
      const raw = await resolveRefMaybe(git, repo, token);
      if (raw === null) { if (quiet) throw new GitFail('', 1); fatal(`Needed a single revision`); }
      outputs.push(raw);
      return;
    }
    if (mode === 'short') {
      let oid = await resolveRefMaybe(git, repo, token);
      if (oid === null) {
        try { oid = (await resolveRevision(git, repo, token)).oid; } catch { fatal(`ambiguous argument '${token}': unknown revision or path`); }
      }
      outputs.push(oid.slice(0, short));
      return;
    }
    if (mode === 'abbrev-ref') {
      if (token === 'HEAD') {
        const current = await readHead(git, repo);
        outputs.push(current.branch !== null ? current.branch : 'HEAD');
        return;
      }
      if (token.startsWith('refs/heads/')) { outputs.push(token.slice('refs/heads/'.length)); return; }
      fatal(`ambiguous argument '${token}': unknown revision`);
    }
    if (/[~^]/.test(token)) {
      outputs.push((await resolveRevision(git, repo, token)).oid);
      return;
    }
    const raw = await resolveRefMaybe(git, repo, token);
    if (raw === null) fatal(`ambiguous argument '${token}': unknown revision or path not in the working tree.`);
    outputs.push(raw);
  };
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i];
    if (arg === '--verify') { verify = true; continue; }
    if (arg === '--quiet' || arg === '-q') { quiet = true; continue; }
    if (arg === '--is-inside-work-tree') { outputs.push('true'); continue; }
    if (arg === '--is-inside-git-dir') { outputs.push('false'); continue; }
    if (arg === '--is-bare-repository') { outputs.push('false'); continue; }
    if (arg === '--show-toplevel') { outputs.push(toPosix(repo.dir)); continue; }
    if (arg === '--absolute-git-dir') { outputs.push(toPosix(repo.gitdir)); continue; }
    if (arg === '--git-dir') { outputs.push(toPosix(path.relative(repo.cwd, repo.gitdir)) || '.'); continue; }
    if (arg === '--show-prefix') { outputs.push(repo.prefix === '' ? '' : `${repo.prefix}/`); continue; }
    if (arg === '--abbrev-ref') { abbrevRef = true; onlyOption = false; continue; }
    if (arg.startsWith('--abbrev-ref=')) { const value = arg.slice('--abbrev-ref='.length); if (value !== 'strict') usage(`error: unsupported --abbrev-ref mode '${value}'`); abbrevRef = true; continue; }
    if (arg === '--short') { short = SHORT_OID; onlyOption = true; continue; }
    if (/^--short=\d+$/.test(arg)) { short = Number.parseInt(arg.slice('--short='.length), 10); if (short < 4) fatal('fatal: --short length must be at least 4'); onlyOption = true; continue; }
    if (arg === '--') { usage('error: pathspec arguments for git rev-parse are not supported by this PoC'); }
    if (arg.startsWith('-')) usage(`error: unknown option '${arg}' for git rev-parse`);
    let mode = 'rev';
    if (verify) mode = 'verify';
    else if (abbrevRef) mode = 'abbrev-ref';
    else if (onlyOption || short > 0) mode = 'short';
    await handleRef(arg, mode);
  }
  if (quiet && !verify) usage("error: '--quiet' is only valid with '--verify'");
  return outputs.map((line) => `${line}\n`).join('');
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// Offline local writes (task-42): init / add / commit / branch / checkout /
// switch / config. All paths are canonicalized inside policy writable roots.
// ---------------------------------------------------------------------------

async function gitInit(git, cwd, args, roots) {
  let defaultBranch = 'main';
  let dirArg = null;
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i];
    if (arg === '-b' || arg === '--initial-branch') {
      i += 1;
      if (i >= args.length) usage(`option '${arg}' requires a branch name`);
      defaultBranch = String(args[i]);
      continue;
    }
    if (arg.startsWith('--initial-branch=')) { defaultBranch = arg.slice('--initial-branch='.length); continue; }
    if (arg.startsWith('-')) usage(`error: unsupported option '${arg}' for git init`);
    if (dirArg !== null) usage('error: git init accepts at most one directory');
    dirArg = arg;
  }
  validateRefName(defaultBranch);
  const target = hostFromVirtual(dirArg ?? '.', cwd);
  assertWritableFinal(target, roots, 'init target');
  if (fs.existsSync(target)) {
    if (!fs.statSync(target).isDirectory()) fatal(`cannot initialize '${target}': Not a directory`);
  } else {
    fs.mkdirSync(target, { recursive: true });
  }
  const canonicalTarget = nearestExistingCanonical(target);
  const gitdir = path.join(canonicalTarget, '.git');
  assertWritableFinal(gitdir, roots, 'git directory');
  if (fs.existsSync(gitdir) && fs.lstatSync(gitdir).isSymbolicLink()) fatal('init refuses a symlinked .git entry');
  await git.init({ fs, dir: canonicalTarget, gitdir, defaultBranch });
  return `Initialized empty Git repository in ${toPosix(gitdir)}/\n`;
}

async function stageTrackedChanges(git, repo, roots, trackedOnly, specRels) {
  const rows = await git.statusMatrix({ ...api(repo), refresh: false });
  for (const [filepath, head, workdir, stage] of rows) {
    if (trackedOnly && head === 0 && stage === 0) continue;
    if (!underPathspec(filepath, specRels)) continue;
    assertWritableFinal(repoAbs(repo, filepath), roots, 'staged path');
    if (workdir === 0 && (head === 1 || stage !== 0)) {
      await git.remove({ ...api(repo), filepath });
    } else if (workdir === 2 && (!trackedOnly || head === 1)) {
      await git.add({ ...api(repo), filepath });
    }
  }
}

async function gitAdd(git, repo, args, roots) {
  let mode = 'specs';
  let afterDash = false;
  const specs = [];
  for (const arg of args) {
    if (afterDash) { specs.push(arg); continue; }
    if (arg === '--') { afterDash = true; continue; }
    if (arg === '-A' || arg === '--all') { mode = 'all'; continue; }
    if (arg === '-u' || arg === '--update') { mode = 'tracked'; continue; }
    if (arg === '-f' || arg === '--force') continue; // ignored: no force bypass needed
    if (arg.startsWith('-')) usage(`error: unsupported option '${arg}' for git add`);
    specs.push(arg);
  }
  if (mode !== 'specs' && specs.length > 0) usage('error: git add does not combine -A/-u with pathspecs in this PoC');
  if (mode === 'specs' && specs.length === 0) usage('Nothing specified, nothing added.');
  const specRels = mode === 'specs' ? specs.map((spec) => pathspecToRepo(repo, spec)) : [];
  for (const spec of specRels) {
    if (spec.split('/').includes('.git')) fatal(`'${spec}' is inside .git`);
    const abs = spec === '' ? repo.dir : repoAbs(repo, spec);
    assertWritableFinal(abs, roots, 'add path');
    if (!fs.existsSync(abs)) fatal(`pathspec '${spec}' did not match any files`);
  }
  await stageTrackedChanges(git, repo, roots, mode === 'tracked', specRels);
  return '';
}

async function gitCommit(git, repo, args, roots) {
  let all = false;
  const messages = [];
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i];
    if (arg === '-m' || arg === '--message') {
      i += 1;
      if (i >= args.length) usage(`option '${arg}' requires a value`);
      messages.push(String(args[i]));
      continue;
    }
    if (arg === '-a' || arg === '--all') { all = true; continue; }
    if (arg === '-am') {
      all = true;
      i += 1;
      if (i >= args.length) usage("option '-am' requires a commit message");
      messages.push(String(args[i]));
      continue;
    }
    if (/^-m.+/.test(arg)) { messages.push(arg.slice(2)); continue; }
    if (arg === '--amend' || arg === '--no-verify' || arg === '-S' || arg === '--allow-empty') {
      usage(`error: option '${arg}' is not supported in this offline PoC`);
    }
    if (arg.startsWith('-')) usage(`error: unsupported option '${arg}' for git commit`);
    usage(`error: unexpected argument '${arg}' for git commit`);
  }
  const message = messages.join('\n\n').trim();
  if (!message) usage('Aborting commit due to empty commit message.');
  const identity = await gitIdentity(git, repo);
  if (all) await stageTrackedChanges(git, repo, roots, true, []);
  const oid = await git.commit({
    fs, dir: repo.dir, gitdir: repo.gitdir, message, author: identity, committer: identity,
  });
  const head = await readHead(git, repo);
  return `[${head.branch ?? 'HEAD'} ${oid.slice(0, SHORT_OID)}] ${message.split('\n')[0]}\n`;
}

async function gitConfig(git, repo, args, roots) {
  let i = 0;
  if (args[i] === '--local') i += 1;
  if (args[i] === '--global' || args[i] === '--system') usage(`error: '${args[i]}' is refused: only repository-local config is supported`);
  const key = args[i];
  if (key !== 'user.name' && key !== 'user.email') {
    usage('error: git config supports only repository-local user.name and user.email in this offline PoC');
  }
  i += 1;
  if (i > args.length) usage('error: git config requires a key');
  if (i === args.length) {
    let value;
    try { value = await git.getConfig({ ...api(repo), path: key }); } catch { value = undefined; }
    if (typeof value !== 'string' || value.length === 0) throw new GitFail('', 1);
    return `${value}\n`;
  }
  if (i + 1 < args.length) usage('error: too many arguments for git config');
  const raw = String(args[i]);
  const value = raw.replace(/[\x00-\x1f\x7f]/g, '').trim();
  if (!value || value.length > 200) fatal('invalid config value (must be 1..200 printable characters)');
  await git.setConfig({ ...api(repo), path: key, value });
  return '';
}

async function gitWriteBranch(git, repo, args, roots) {
  const head = await readHead(git, repo);
  let name = null;
  let deleteFlag = false;
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i];
    if (arg === '-d' || arg === '-D') { deleteFlag = true; continue; }
    if (arg === '-m' || arg === '-M' || arg === '-c' || arg === '-C' || arg === '-f' || arg === '--force'
      || arg === '-a' || arg === '--all' || arg === '-v' || arg === '-vv' || arg === '--list' || arg === '-l'
      || arg === '--show-current' || arg.startsWith('--set-upstream-to')) {
      usage(`error: unsupported option '${arg}' for git branch`);
    }
    if (arg.startsWith('-')) usage(`error: unknown option '${arg}' for git branch`);
    if (name !== null) usage('error: too many branch names');
    name = arg;
  }
  if (name === null) usage('error: git branch requires a name or -d <name>');
  validateRefName(name);
  if (deleteFlag) {
    if (head.branch === name) fatal(`cannot delete branch '${name}' checked out at '${toPosix(repo.dir)}'`);
    await git.deleteBranch({ ...api(repo), ref: name });
    return `Deleted branch ${name}.\n`;
  }
  if (head.oid === null) fatal(`not a valid object name: 'HEAD'`);
  const existing = await git.listBranches({ ...api(repo) });
  if (existing.includes(name)) fatal(`a branch named '${name}' already exists`);
  await git.branch({ ...api(repo), ref: name, object: head.oid });
  return '';
}

async function gitCheckout(git, repo, command, args, roots) {
  const createFlag = command === 'switch' ? '-c' : '-b';
  const head = await readHead(git, repo);
  let createName = null;
  let target = null;
  let startPoint = null;
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i];
    if (arg === createFlag || arg === '--create') {
      i += 1;
      if (i >= args.length) usage(`option '${arg}' requires a branch name`);
      createName = String(args[i]);
      continue;
    }
    if (arg.startsWith('-')) usage(`error: unsupported option '${arg}' for git ${command}`);
    if (target === null) target = arg;
    else if (createName !== null && startPoint === null) startPoint = arg;
    else usage(`error: too many arguments for git ${command}`);
  }
  if (createName !== null) {
    validateRefName(createName);
    if (head.oid === null) fatal(`not a valid object name: 'HEAD'`);
    if (startPoint !== null && startPoint !== 'HEAD' && startPoint !== head.oid && startPoint !== head.oid.slice(0, SHORT_OID)) {
      usage(`error: ${command} ${createFlag} only supports creating from current HEAD in this offline PoC`);
    }
    const existing = await git.listBranches({ ...api(repo) });
    if (existing.includes(createName)) fatal(`a branch named '${createName}' already exists`);
    await git.branch({ ...api(repo), ref: createName, object: head.oid, checkout: true });
    return `Switched to a new branch '${createName}'\n`;
  }
  if (target === null) usage(`error: git ${command} requires ${createFlag} <name> or <existing-branch>`);
  const existing = await git.listBranches({ ...api(repo) });
  if (!existing.includes(target)) fatal(`pathspec '${target}' did not match any branch known to git`);
  const rows = await git.statusMatrix({ ...api(repo), refresh: false });
  if (rows.some(([, headState, workdir, stage]) => headState !== workdir || headState !== stage)) {
    fatal('本地有未提交改动，拒绝切换分支（避免覆盖工作区）');
  }
  await git.checkout({ fs, dir: repo.dir, gitdir: repo.gitdir, ref: target, force: false });
  return `Switched to branch '${target}'\n`;
}

function parseGlobal(argv, startCwd) {
  let cwd = startCwd;
  let i = 0;
  while (i < argv.length) {
    const arg = argv[i];
    if (arg === '-C') {
      i += 1;
      const target = argv[i];
      if (target === undefined) usage("error: option '-C' requires a path");
      const next = hostFromVirtual(target, cwd);
      let stats;
      try { stats = fs.statSync(next); } catch { fatal(`cannot change to '${target}': No such file or directory`); }
      if (!stats.isDirectory()) fatal(`cannot change to '${target}': Not a directory`);
      cwd = fs.realpathSync.native(next);
      i += 1;
      continue;
    }
    if (arg.startsWith('-C') && arg.length > 2) {
      const target = arg.slice(2);
      const next = hostFromVirtual(target, cwd);
      let stats;
      try { stats = fs.statSync(next); } catch { fatal(`cannot change to '${target}': No such file or directory`); }
      if (!stats.isDirectory()) fatal(`cannot change to '${target}': Not a directory`);
      cwd = fs.realpathSync.native(next);
      i += 1;
      continue;
    }
    if (arg === '--version' || arg === '-v' || arg === '--help' || arg === '-h') break;
    if (arg === '--no-pager' || arg === '-P' || arg === '--no-optional-locks' || arg === '--literal-pathspecs' || arg === '--no-replace-objects') { i += 1; continue; }
    if (arg === '-p' || arg === '--paginate') { i += 1; continue; } // we never page
    if (arg.startsWith('-')) usage(`error: unknown global option '${arg}'`);
    break;
  }
  return { cwd, rest: argv.slice(i) };
}

export async function runGitCli(args, ctx, options = {}) {
  const argv = Array.isArray(args) ? args.map(String) : [];
  const startCwd = hostFromVirtual(ctx?.cwd ?? '/', process.cwd());
  try {
    const { cwd, rest } = parseGlobal(argv, startCwd);
    if (rest.length === 0) return { stdout: '', stderr: HELP, exitCode: 1 };
    const command = rest[0];
    const commandArgs = rest.slice(1);
    if (command === '--version' || command === '-v' || command === 'version') {
      return { stdout: `git version ${GIT_POC_VERSION}-ios-poc (isomorphic-git, offline local-write subset)\n`, stderr: '', exitCode: 0 };
    }
    if (command === '--help' || command === '-h' || command === 'help') return { stdout: HELP, stderr: '', exitCode: 0 };
    if (!GIT_SUPPORTED_COMMANDS.includes(command)) {
      const network = new Set(['clone', 'fetch', 'pull', 'push', 'ls-remote', 'remote']);
      if (network.has(command)) fatal(`'${command}' is not available: this git PoC is offline and never uses the network`);
      const unsupportedWrite = new Set(['restore', 'reset', 'rm', 'mv', 'merge', 'rebase', 'cherry-pick', 'revert', 'tag', 'stash', 'clean', 'apply', 'worktree', 'submodule', 'gc', 'prune', 'reflog', 'am', 'format-patch']);
      if (unsupportedWrite.has(command)) fatal(`'${command}' is not available in this offline git PoC (supported: ${GIT_SUPPORTED_COMMANDS.join(', ')})`);
      return { stdout: '', stderr: `git: '${command}' is not supported by the offline iOS git PoC (supported: ${GIT_SUPPORTED_COMMANDS.join(', ')})\n`, exitCode: 1 };
    }
    let git;
    try {
      git = await loadGit();
    } catch (error) {
      return { stdout: '', stderr: `git: isomorphic-git backend is not installed in this build (${error?.message ?? error})\n`, exitCode: 1 };
    }
    const roots = resolveWritableRoots(options, ctx);
    if (!fs.existsSync(cwd) || !fs.statSync(cwd).isDirectory()) fatal(`cannot change to '${cwd}': No such file or directory`);
    if (command === 'init') {
      assertWritableFinal(cwd, roots, 'working directory');
      return { stdout: await gitInit(git, cwd, commandArgs, roots), stderr: '', exitCode: 0 };
    }
    const repo = await openRepo(git, cwd);
    let stdout;
    if (command === 'status') stdout = await gitStatus(git, repo, commandArgs);
    else if (command === 'log') stdout = await gitLog(git, repo, commandArgs);
    else if (command === 'diff') stdout = await gitDiff(git, repo, commandArgs);
    else if (command === 'show') stdout = await gitShow(git, repo, commandArgs);
    else if (command === 'rev-parse') stdout = await gitRevParse(git, repo, commandArgs);
    else {
      // All remaining commands write inside the repository/.git.
      assertRepoWritable(repo, roots);
      if (command === 'add') stdout = await gitAdd(git, repo, commandArgs, roots);
      else if (command === 'commit') stdout = await gitCommit(git, repo, commandArgs, roots);
      else if (command === 'config') stdout = await gitConfig(git, repo, commandArgs, roots);
      else if (command === 'branch') {
        const isList = commandArgs.length === 0
          || commandArgs.some((a) => a === '--list' || a === '-l' || a === '--show-current');
        stdout = isList ? await gitBranch(git, repo, commandArgs) : await gitWriteBranch(git, repo, commandArgs, roots);
      } else stdout = await gitCheckout(git, repo, command, commandArgs, roots);
    }
    return { stdout, stderr: '', exitCode: 0 };
  } catch (error) {
    if (error instanceof GitFail) return { stdout: '', stderr: error.message, exitCode: error.exitCode };
    const code = error?.code === 'EROFS' || error?.code === 'EACCES' ? 1 : 128;
    return { stdout: '', stderr: `fatal: ${error?.message ?? String(error)}\n`, exitCode: code };
  }
}
