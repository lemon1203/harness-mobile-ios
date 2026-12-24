// Offline `sqlite3` CLI subset backed by Node 24's native `node:sqlite`
// (DatabaseSync), NOT just-bash's sql.js WASM worker.
//
// Why this backend: just-bash 3.6.2's sqlite3 worker runs sql.js WASM with a
// hardcoded WorkerDefenseInDepth({}) where `function_constructor` is
// non-excludable; on iOS NodeMobile SQL execution fails with
// `globalThis.Function constructor is blocked in worker context` and file-backed
// DB creation crashed the app (build26). digidem NodeMobile 24.24.0-0 full
// includes native SQLite (`--without-sqlite` is only in the lite flavor), and
// real-device check confirmed `require('node:sqlite')` works (SQLite 3.54.1).
//
// IMPORTANT boundary note: native SQLite performs file I/O through the OS,
// bypassing our just-bash fs view and `node-worker-harness.mjs` JS fs wrappers.
// Therefore this command enforces its OWN path/root and SQL policy using the
// policy writable roots exposed by `createShellFs().iosWritableRoots`.
// Node is not a hard security sandbox: arbitrary `node -e` scripts can still
// require('node:sqlite') directly; this CLI is the confined command surface.
import fs from 'node:fs';
import path from 'node:path';

const MAX_SQL_LENGTH = 64 * 1024;
const MAX_BLOB_LENGTH = 8 * 1024 * 1024;
const BUSY_TIMEOUT_MS = 5000;

const HELP = [
  'sqlite3 (iOS offline subset via node:sqlite; DB paths confined to workspace/tmp writable roots)',
  '  sqlite3 -version | -help',
  '  sqlite3 :memory: "<SQL>"',
  '  sqlite3 [-readonly|-bail|-csv|-json|-header|-separator S] <db-file> ["<SQL>"]',
  'SQL may also be provided on stdin. Dot-commands (.tables, .schema, ...) are not supported.',
  'Refused: ATTACH DATABASE, VACUUM INTO, load_extension, PRAGMA writable_schema/temp_store_directory/database_list.',
].join('\n');

class SqlFail extends Error {
  constructor(message, exitCode = 1) { super(message); this.exitCode = exitCode; }
}
function fail(message) { throw new SqlFail(message, 1); }
function tr(value) { return String(value ?? '').replace(/\r\n/g, '\n'); }

let sqlitePromise = null;
async function loadSqlite() {
  if (sqlitePromise === null) {
    sqlitePromise = import('node:sqlite').catch((error) => {
      sqlitePromise = null;
      throw error;
    });
  }
  return sqlitePromise;
}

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

function comparable(value) {
  const resolved = path.resolve(value);
  return process.platform === 'win32' ? resolved.toLowerCase() : resolved;
}
function isInside(root, child) {
  const parent = comparable(root);
  const target = comparable(child);
  if (target === parent) return true;
  const prefix = parent.endsWith(path.sep) ? parent : `${parent}${path.sep}`;
  return target.startsWith(prefix);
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

/**
 * Canonicalize the DB path (parent + basename, then the final target if it
 * exists) and require it to stay inside a policy writable root. Returns null
 * for `:memory:`.
 */
function assertDbPath(database, writableRoots) {
  if (database === ':memory:') return null;
  const resolved = nearestExistingCanonical(database);
  if (writableRoots !== null && !writableRoots.some((root) => isInside(root, resolved))) {
    fail(`sqlite3: database path outside writable roots: ${database}`);
  }
  let canonical;
  try {
    canonical = typeof fs.realpathSync.native === 'function'
      ? fs.realpathSync.native(resolved)
      : fs.realpathSync(resolved);
  } catch {
    return resolved; // new file: parent already canonicalized above
  }
  if (writableRoots !== null && !writableRoots.some((root) => isInside(root, canonical))) {
    fail(`sqlite3: database path resolves outside writable roots: ${database}`);
  }
  return resolved;
}

const FORBIDDEN_SQL = [
  /\bATTACH\s+(?:DATABASE|DB)\b/i,
  /\bVACUUM\b[\s\S]*\bINTO\b/i,
  /\bload_extension\s*\(/i,
  /\bPRAGMA\s+(?:writable_schema|temp_store_directory|data_store_directory|database_list)\b/i,
];
function assertSqlAllowed(sql) {
  if (Buffer.byteLength(sql, 'utf8') > MAX_SQL_LENGTH) fail('sqlite3: SQL statement too long');
  for (const pattern of FORBIDDEN_SQL) {
    if (pattern.test(sql)) fail(`sqlite3: SQL operation refused by path policy: ${pattern.source}`);
  }
}

function parseArgs(args) {
  const options = { mode: 'list', header: false, separator: '|', readonly: false, bail: false, version: false, help: false };
  let i = 0;
  for (; i < args.length; i += 1) {
    const arg = String(args[i]);
    if (arg === '--') { i += 1; break; }
    if (arg === '-version') { options.version = true; continue; }
    if (arg === '-help') { options.help = true; continue; }
    if (arg === '-list') { options.mode = 'list'; continue; }
    if (arg === '-csv') { options.mode = 'csv'; continue; }
    if (arg === '-json') { options.mode = 'json'; continue; }
    if (arg === '-header') { options.header = true; continue; }
    if (arg === '-readonly') { options.readonly = true; continue; }
    if (arg === '-bail') { options.bail = true; continue; }
    if (arg === '-separator') {
      i += 1;
      if (i >= args.length) fail('sqlite3: missing argument to -separator');
      options.separator = String(args[i]);
      continue;
    }
    if (arg.startsWith('-')) fail(`sqlite3: unknown option: ${arg}`);
    break;
  }
  return { options, database: args[i], sql: args[i + 1] ?? null };
}

function formatRows(rows, options) {
  if (rows.length === 0) return '';
  const columns = Object.keys(rows[0]);
  if (options.mode === 'json') return `${JSON.stringify(rows)}\n`;
  const sep = options.mode === 'csv' ? ',' : options.separator;
  const cell = (value) => {
    if (value === null || value === undefined) return '';
    const text = Buffer.isBuffer(value) || value instanceof Uint8Array
      ? `<blob ${value.length} bytes>`
      : String(value);
    if (options.mode === 'csv' && /[",\r\n]/.test(text)) return `"${text.replace(/"/g, '""')}"`;
    return text;
  };
  const lines = [];
  if (options.header) lines.push(columns.map(cell).join(sep));
  for (const row of rows) lines.push(columns.map((column) => cell(row[column])).join(sep));
  return `${lines.join('\n')}\n`;
}

function splitStatements(sql) {
  return sql
    .split(/;\s*(?=(?:[^'"]|'[^']*'|"[^"]*")*$)/)
    .map((part) => part.trim())
    .filter(Boolean);
}

export async function runSqliteCli(args, ctx = {}, options = {}) {
  try {
    const argv = Array.isArray(args) ? args.map(String) : [];
    const { options: cli, database, sql } = parseArgs(argv);
    if (cli.help) return { stdout: HELP, stderr: '', exitCode: 0 };
    let sqlite;
    try {
      sqlite = await loadSqlite();
    } catch (error) {
      return { stdout: '', stderr: `sqlite3: node:sqlite is unavailable in this runtime (${error?.message ?? error})\n`, exitCode: 1 };
    }
    const { DatabaseSync, constants } = sqlite;
    if (cli.version) {
      const probe = new DatabaseSync(':memory:');
      try { return { stdout: `${probe.prepare('select sqlite_version() as v').get().v}\n`, stderr: '', exitCode: 0 }; }
      finally { probe.close(); }
    }
    if (database === undefined) fail('sqlite3: missing database argument');
    const rawWritable = options.writableRoots !== undefined
      ? options.writableRoots
      : ctx.fs?.iosWritableRoots;
    const writableRoots = rawWritable === null || rawWritable === undefined
      ? null // danger-full-access: no confinement, or direct call without fs view
      : (Array.isArray(rawWritable) ? rawWritable.map((root) => path.resolve(String(root))) : []);
    const hostCwd = hostFromVirtual(ctx.cwd ?? '/', process.cwd());
    // Resolve both POSIX virtual (`/C:/...`) and native (`C:\...`) Windows
    // paths, plus relative paths against the shell cwd, on POSIX too.
    const target = hostFromVirtual(database, hostCwd);
    const dbPath = database === ':memory:'
      ? null
      : assertDbPath(target, writableRoots);
    if (cli.readonly && dbPath !== null && !fs.existsSync(dbPath)) {
      fail(`sqlite3: unable to open database "${database}": readonly requires an existing file`);
    }
    const statement = sql !== null ? sql : tr(ctx.stdin ?? '').trim();
    if (!statement) fail('sqlite3: no SQL provided');
    if (statement.split('\n').some((line) => /^\s*\./.test(line))) fail('sqlite3: dot-commands are not supported');
    assertSqlAllowed(statement);

    const db = new DatabaseSync(dbPath === null ? ':memory:' : dbPath, {
      readOnly: cli.readonly,
      allowExtension: false,
      defensive: true,
      // Real sqlite3 CLI accepts double-quoted string literals; node:sqlite
      // disables them by default for strict SQL. No fs-policy impact.
      enableDoubleQuotedStringLiterals: true,
      timeout: BUSY_TIMEOUT_MS,
      limits: { sqlLength: MAX_SQL_LENGTH, length: MAX_BLOB_LENGTH, attach: 0 },
    });
    try {
      db.setAuthorizer((actionCode) => (
        actionCode === constants.SQLITE_ATTACH || actionCode === constants.SQLITE_COPY
          ? constants.SQLITE_DENY
          : constants.SQLITE_OK
      ));
      let stdout = '';
      let stderr = '';
      let exitCode = 0;
      for (const part of splitStatements(statement)) {
        let stmt;
        try {
          stmt = db.prepare(part);
          if (stmt.columns().length > 0) {
            stdout += formatRows(stmt.all(), cli);
          } else {
            stmt.run();
          }
        } catch (error) {
          stderr += `Error: ${error?.message ?? String(error)}\n`;
          exitCode = 1;
          if (cli.bail) break;
        } finally {
          try { stmt?.close(); } catch { /* ignore */ }
        }
      }
      return { stdout, stderr, exitCode };
    } finally {
      db.close();
    }
  } catch (error) {
    if (error instanceof SqlFail) return { stdout: '', stderr: `${error.message}\n`, exitCode: error.exitCode };
    return { stdout: '', stderr: `sqlite3: ${error?.message ?? String(error)}\n`, exitCode: 1 };
  }
}
