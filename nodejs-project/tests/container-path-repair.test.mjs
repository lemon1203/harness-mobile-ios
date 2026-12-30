// Offline regression tests for the pre-boot iOS container path repair.
//
// A reinstall or re-sign gives the app a new data-container UUID while DSH
// still has absolute paths from the old container persisted. These tests build
// a throwaway container tree in a workspace-local temp directory (not TEMP:
// sandboxed node may not be allowed to write there) and exercise every repair
// stage without starting the engine.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { repairStaleContainerState } from '../container-path-repair.mjs';

const testDir = path.dirname(fileURLToPath(import.meta.url));
const CURRENT_UUID = '11111111-2222-3333-4444-555555555555';
const OLD_UUID = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
const CUSTOM_WORKSPACE_UUID = 'deadbeef-0000-4000-8000-cafebabe0001';
let sequence = 0;

function realpath(target) {
  return typeof fs.realpathSync.native === 'function' ? fs.realpathSync.native(target) : fs.realpathSync(target);
}

function mkdirp(dir) {
  fs.mkdirSync(dir, { recursive: true });
}

function writeJson(file, value) {
  mkdirp(path.dirname(file));
  fs.writeFileSync(file, `${JSON.stringify(value, null, 2)}\n`, 'utf8');
}

function readJson(file) {
  return JSON.parse(fs.readFileSync(file, 'utf8'));
}

function makeRoot(t, label) {
  sequence += 1;
  const root = path.join(testDir, `.cr-${process.pid}-${sequence}-${label}`);
  fs.rmSync(root, { recursive: true, force: true });
  mkdirp(root);
  t.after(() => {
    try {
      fs.rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
    } catch { /* leave the temp tree rather than fail the test */ }
  });
  return realpath(root);
}

function containerLayout(root, uuid) {
  const container = path.join(root, 'Containers', 'Data', 'Application', uuid);
  const appSupport = path.join(container, 'Library', 'Application Support', 'harness-mobile');
  return {
    container,
    appSupport,
    workspace: path.join(appSupport, 'workspace'),
    dshHome: path.join(appSupport, 'home', '.dsh'),
  };
}

function workspaceRecord(pathValue, sessionIds = [], title = path.basename(pathValue)) {
  return {
    path: pathValue,
    title,
    sessionIds,
    createdAt: '2026-01-01T00:00:00.000Z',
    updatedAt: '2026-01-01T00:00:00.000Z',
  };
}

function workspaceDocument({ initialized = true, global = {}, workspaces = {} } = {}) {
  return {
    unit: { name: 'workspace', version: 2 },
    global: {
      initialized,
      workspaceIds: [],
      archivedSessionIds: [],
      pinnedSessionIds: [],
      ...global,
    },
    tables: { workspaces },
  };
}

function registryFile(layout) {
  return path.join(layout.dshHome, 'storages', 'workspace.json');
}

function projcacheDir(layout) {
  return path.join(layout.dshHome, 'storages', 'session_projcache', 'sessions');
}

function sessionsDir(layout) {
  return path.join(layout.dshHome, 'sessions');
}

function quarantineRoot(layout, stamp) {
  return path.join(layout.dshHome, 'container-repair-quarantine', stamp);
}

/** Mirrors rc.4's projectKey() for the ASCII paths used by these tests. */
function projectKey(cwd) {
  let readable = '';
  let separatorRun = false;
  for (let index = 0; index < cwd.length; index += 1) {
    const code = cwd.charCodeAt(index);
    const ch = String.fromCharCode(code);
    if (ch === '/' || ch === '\\' || ch === ':') {
      if (!separatorRun) readable += '-';
      separatorRun = true;
    } else if (ch !== '~' && /^[A-Za-z0-9._-]$/.test(ch)) {
      readable += ch;
      separatorRun = false;
    } else {
      readable += `~${code.toString(16).toUpperCase().padStart(4, '0')}`;
      separatorRun = false;
    }
  }
  const slug = readable.replace(/^-+/, '') || 'root';
  return `--${slug.slice(0, 251)}--`;
}

/** The registry invariants enforced by dsh-workspace validateStoredState(). */
function assertRegistryValid(document) {
  assert.equal(document.unit.name, 'workspace');
  assert.equal(document.unit.version, 2);
  const order = document.global.workspaceIds;
  const table = document.tables.workspaces;
  assert.ok(Array.isArray(order));
  const inOrder = new Set();
  for (const id of order) {
    assert.equal(typeof id, 'string');
    assert.equal(inOrder.has(id), false, `duplicate workspace id in order: ${id}`);
    assert.ok(Object.hasOwn(table, id), `order references missing workspace: ${id}`);
    inOrder.add(id);
  }
  assert.equal(document.global.initialized, true);
  assert.equal(inOrder.size, Object.keys(table).length, 'initialized registry order must cover every table row');
  assert.ok(!Object.hasOwn(document.global, 'pendingMutation'));
  assert.ok(!Object.hasOwn(document.global, 'defaultWorkspaceId') || inOrder.has(document.global.defaultWorkspaceId));
  const paths = new Set();
  const sessions = new Set();
  for (const [id, record] of Object.entries(table)) {
    assert.equal(typeof record.path, 'string', `path of ${id}`);
    assert.equal(paths.has(record.path), false, `duplicate path ${record.path}`);
    paths.add(record.path);
    assert.equal(typeof record.title, 'string');
    assert.equal(typeof record.createdAt, 'string');
    assert.equal(typeof record.updatedAt, 'string');
    assert.ok(Array.isArray(record.sessionIds));
    for (const sessionId of record.sessionIds) {
      assert.equal(typeof sessionId, 'string');
      assert.equal(sessions.has(sessionId), false, `duplicate session owner: ${sessionId}`);
      sessions.add(sessionId);
    }
  }
}

const STAMP = new Date('2026-01-02T03:04:05.000Z');
const STAMP_SLUG = '2026-01-02T03-04-05-000Z';

test('drops a stale workspace colliding with the current container workspace; fixes order, default and pendingMutation', (t) => {
  const root = makeRoot(t, 'collide');
  const current = containerLayout(root, CURRENT_UUID);
  const previous = containerLayout(root, OLD_UUID);
  mkdirp(current.workspace);
  const file = registryFile(current);
  const original = workspaceDocument({
    global: {
      defaultWorkspaceId: 'w-stale',
      workspaceIds: ['w-stale', 'w-current', 'w-ghost', 'w-current'],
      archivedSessionIds: ['s-archived'],
      pinnedSessionIds: ['s-current'],
      pendingMutation: { operation: 'delete', workspaceId: 'w-stale' },
    },
    workspaces: {
      'w-stale': workspaceRecord(path.join(previous.appSupport, 'workspace'), ['s-old'], 'Old'),
      'w-current': workspaceRecord(current.workspace, ['s-current'], 'Current'),
    },
  });
  writeJson(file, original);
  const originalText = fs.readFileSync(file, 'utf8');
  const logs = [];

  const report = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    log: (line) => logs.push(line),
    now: () => STAMP,
  });
  assert.equal(report.skipped, false);
  assert.equal(report.changed, true);
  assert.equal(report.error, undefined);
  assert.equal(report.currentContainerUuid, CURRENT_UUID);
  assert.equal(report.backupDir, quarantineRoot(current, STAMP_SLUG));
  assert.deepEqual(report.workspaces.kept, ['w-current']);
  assert.deepEqual(report.workspaces.remapped, []);
  assert.equal(report.workspaces.dropped.length, 1);
  assert.equal(report.workspaces.dropped[0].id, 'w-stale');
  assert.equal(report.workspaces.dropped[0].reason, 'stale-and-collides-with-current-workspace');

  const after = readJson(file);
  assert.deepEqual(Object.keys(after.tables.workspaces), ['w-current']);
  assert.deepEqual(after.global.workspaceIds, ['w-current']);
  assert.equal(Object.hasOwn(after.global, 'defaultWorkspaceId'), false);
  assert.equal(Object.hasOwn(after.global, 'pendingMutation'), false);
  assert.deepEqual(after.global.archivedSessionIds, ['s-archived']);
  assert.deepEqual(after.global.pinnedSessionIds, ['s-current']);
  assert.equal(after.tables.workspaces['w-current'].path, current.workspace);
  assertRegistryValid(after);

  const written = fs.readFileSync(file, 'utf8');
  assert.equal(written, `${JSON.stringify(after, null, 2)}\n`);
  assert.equal(fs.readFileSync(path.join(report.backupDir, 'workspace.json'), 'utf8'), originalText);
  assert.equal(fs.existsSync(path.join(previous.appSupport, 'workspace')), false, 'must never recreate old-container dirs');
  assert.ok(logs.some((line) => line.includes('workspace registry repaired')));

  const second = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    log: (line) => logs.push(line),
    now: () => STAMP,
  });
  assert.equal(second.skipped, false);
  assert.equal(second.changed, false);
  assert.equal(second.backupDir, null);
  assert.equal(fs.readFileSync(file, 'utf8'), written);
  assert.equal(fs.existsSync(path.join(report.backupDir, 'workspace.json')), true);
});

test('remaps a stale workspace to the same relative directory in the current container; keeps outside/current-missing paths and drops unmappable foreign records', (t) => {
  const root = makeRoot(t, 'remap');
  const current = containerLayout(root, CURRENT_UUID);
  const previous = containerLayout(root, OLD_UUID);
  mkdirp(current.workspace);
  const keepme = path.join(current.appSupport, 'projects', 'keepme');
  mkdirp(keepme);
  const outside = path.join(root, 'elsewhere', 'project');
  mkdirp(outside);
  const oldKeepme = path.join(previous.appSupport, 'projects', 'keepme');
  const file = registryFile(current);
  const original = workspaceDocument({
    global: {
      defaultWorkspaceId: 'w-remap',
      workspaceIds: ['w-remap', 'w-missing', 'w-outside', 'w-current-missing'],
    },
    workspaces: {
      'w-remap': workspaceRecord(oldKeepme, ['s-remap'], 'Keep me'),
      'w-missing': workspaceRecord(path.join(previous.appSupport, 'projects', 'gone'), [], 'Gone'),
      'w-outside': workspaceRecord(outside, [], 'Outside'),
      'w-current-missing': workspaceRecord(path.join(current.appSupport, 'projects', 'never-created'), [], 'Never'),
      'w-current': workspaceRecord(current.workspace, ['s-current'], 'Current'),
    },
  });
  writeJson(file, original);

  const report = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    now: () => STAMP,
  });
  assert.equal(report.changed, true);
  assert.equal(report.error, undefined);
  const after = readJson(file);
  assert.equal(after.tables.workspaces['w-remap'].path, realpath(keepme));
  assert.equal(after.tables.workspaces['w-remap'].title, 'Keep me');
  assert.deepEqual(report.workspaces.remapped, [{ id: 'w-remap', from: oldKeepme, to: realpath(keepme) }]);
  assert.equal(Object.hasOwn(after.tables.workspaces, 'w-missing'), false);
  assert.equal(after.tables.workspaces['w-outside'].path, outside);
  assert.equal(after.tables.workspaces['w-current-missing'].path, path.join(current.appSupport, 'projects', 'never-created'));
  assert.equal(Object.hasOwn(after.tables.workspaces, 'w-current'), true);
  assert.deepEqual(after.global.workspaceIds, ['w-remap', 'w-outside', 'w-current-missing', 'w-current']);
  assert.equal(after.global.defaultWorkspaceId, 'w-remap');
  assertRegistryValid(after);

  const reasons = new Map(report.workspaces.dropped.map((entry) => [entry.id, entry.reason]));
  assert.deepEqual(report.workspaces.dropped, [{ id: 'w-missing', path: path.join(previous.appSupport, 'projects', 'gone'), reason: 'stale-and-unmappable' }]);
  assert.equal(fs.existsSync(path.join(previous.appSupport, 'projects', 'keepme')), false);
});

test('keeps non-data-container workspaces (App Group / external dirs) and leaves their projcache untouched', (t) => {
  const root = makeRoot(t, 'non-data');
  const current = containerLayout(root, CURRENT_UUID);
  mkdirp(current.workspace);
  const appGroupWorkspace = path.join(root, 'Containers', 'Shared', 'AppGroup', 'group.com.example.harness', 'shared-project');
  const externalWorkspace = path.join(root, 'external-volumes', 'picked-project');
  mkdirp(appGroupWorkspace);
  mkdirp(externalWorkspace);

  const file = registryFile(current);
  const original = workspaceDocument({
    global: {
      workspaceIds: ['w-appgroup', 'w-external'],
      defaultWorkspaceId: 'w-appgroup',
    },
    workspaces: {
      'w-appgroup': workspaceRecord(appGroupWorkspace, ['s-app', 's-app', 42], 'App Group'),
      'w-external': workspaceRecord(externalWorkspace, ['s-ext'], 'External'),
    },
  });
  writeJson(file, original);

  const cacheDir = projcacheDir(current);
  const appGroupCache = { version: 7, record: { identity: { cwd: appGroupWorkspace }, rows: {} } };
  const externalCache = { version: 7, record: { identity: { cwd: externalWorkspace }, rows: {} } };
  writeJson(path.join(cacheDir, 'appgroup.json'), appGroupCache);
  writeJson(path.join(cacheDir, 'external.json'), externalCache);
  const appGroupCacheBefore = fs.readFileSync(path.join(cacheDir, 'appgroup.json'), 'utf8');
  const externalCacheBefore = fs.readFileSync(path.join(cacheDir, 'external.json'), 'utf8');

  const report = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    now: () => STAMP,
  });
  assert.equal(report.changed, true, 'duplicate/invalid sessionIds still trigger sanitizing');
  assert.equal(report.error, undefined);
  assert.deepEqual(report.workspaces.remapped, []);
  assert.deepEqual(report.workspaces.dropped, []);
  assert.deepEqual([...report.workspaces.kept].sort(), ['w-appgroup', 'w-external']);
  assert.deepEqual(report.projcacheQuarantined, []);

  const after = readJson(file);
  assert.equal(after.tables.workspaces['w-appgroup'].path, appGroupWorkspace);
  assert.deepEqual(after.tables.workspaces['w-appgroup'].sessionIds, ['s-app']);
  assert.equal(after.tables.workspaces['w-external'].path, externalWorkspace);
  assert.deepEqual(after.global.workspaceIds, ['w-appgroup', 'w-external']);
  assert.equal(after.global.defaultWorkspaceId, 'w-appgroup');
  assertRegistryValid(after);

  assert.equal(fs.readFileSync(path.join(cacheDir, 'appgroup.json'), 'utf8'), appGroupCacheBefore);
  assert.equal(fs.readFileSync(path.join(cacheDir, 'external.json'), 'utf8'), externalCacheBefore);
  assert.equal(fs.existsSync(path.join(quarantineRoot(current, STAMP_SLUG), 'session_projcache')), false);

  const written = fs.readFileSync(file, 'utf8');
  const second = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    now: () => STAMP,
  });
  assert.equal(second.changed, false);
  assert.equal(second.backupDir, null);
  assert.deepEqual(second.projcacheQuarantined, []);
  assert.equal(fs.readFileSync(file, 'utf8'), written);
});

test('keeps a current-container workspace whose directory is temporarily missing while still dropping unmappable old-container paths', (t) => {
  const root = makeRoot(t, 'current-missing');
  const current = containerLayout(root, CURRENT_UUID);
  const previous = containerLayout(root, OLD_UUID);
  mkdirp(current.appSupport);
  const missingRelative = path.join('Documents', 'projects', 'not-mounted-yet');
  const missingCurrentPath = path.join(current.container, missingRelative);
  const staleOldPath = path.join(previous.container, missingRelative);
  assert.equal(fs.existsSync(missingCurrentPath), false);

  const file = registryFile(current);
  writeJson(file, workspaceDocument({
    global: {
      workspaceIds: ['w-current-missing', 'w-old-unmappable'],
      defaultWorkspaceId: 'w-current-missing',
    },
    workspaces: {
      'w-current-missing': workspaceRecord(missingCurrentPath, ['s-cur'], 'Not Mounted'),
      'w-old-unmappable': workspaceRecord(staleOldPath, ['s-old'], 'Old Missing'),
    },
  }));
  const cacheDir = projcacheDir(current);
  writeJson(path.join(cacheDir, 'current-missing.json'), {
    version: 7,
    record: { identity: { cwd: missingCurrentPath }, rows: {} },
  });

  const report = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    now: () => STAMP,
  });
  assert.equal(report.changed, true);
  assert.equal(report.error, undefined);
  assert.deepEqual(report.workspaces.kept, ['w-current-missing']);
  assert.deepEqual(report.workspaces.remapped, []);
  assert.deepEqual(report.workspaces.dropped, [{ id: 'w-old-unmappable', path: staleOldPath, reason: 'stale-and-unmappable' }]);
  assert.deepEqual(report.projcacheQuarantined, []);

  const after = readJson(file);
  assert.deepEqual(Object.keys(after.tables.workspaces), ['w-current-missing']);
  assert.equal(after.tables.workspaces['w-current-missing'].path, missingCurrentPath);
  assert.deepEqual(after.global.workspaceIds, ['w-current-missing']);
  assert.equal(after.global.defaultWorkspaceId, 'w-current-missing');
  assertRegistryValid(after);
  assert.equal(fs.existsSync(missingCurrentPath), false, 'repair must not recreate a missing current workspace directory');
  assert.ok(fs.existsSync(path.join(cacheDir, 'current-missing.json')));

  const written = fs.readFileSync(file, 'utf8');
  const second = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    now: () => STAMP,
  });
  assert.equal(second.changed, false);
  assert.equal(second.backupDir, null);
  assert.deepEqual(second.workspaces.dropped, []);
  assert.equal(fs.readFileSync(file, 'utf8'), written);
});

test('quarantines stale projection caches and old-container session dirs while keeping current-container data', (t) => {
  const root = makeRoot(t, 'quarantine');
  const current = containerLayout(root, CURRENT_UUID);
  const previous = containerLayout(root, OLD_UUID);
  mkdirp(current.workspace);
  const customWorkspace = path.join(current.workspace, CUSTOM_WORKSPACE_UUID);
  mkdirp(customWorkspace);

  const cacheDir = projcacheDir(current);
  mkdirp(cacheDir);
  const cache = (cwd) => ({
    version: 7,
    record: {
      identity: {
        formatVersion: 42,
        createdAt: 1767225600000,
        ...(cwd === undefined ? {} : { cwd }),
        isSeeded: false,
        inheritedEventCount: 0,
      },
      rows: {},
    },
  });
  const staleCache = cache(path.join(previous.appSupport, 'workspace'));
  const staleStandalone = cache(path.join(previous.appSupport, 'standalone-project'));
  const currentCache = cache(current.workspace);
  const customCache = cache(customWorkspace);
  const noCwdCache = cache(undefined);
  const brokenCacheText = '{"version":7,"record":';
  writeJson(path.join(cacheDir, 'stale.json'), staleCache);
  writeJson(path.join(cacheDir, 'stale-standalone.json'), staleStandalone);
  writeJson(path.join(cacheDir, 'current.json'), currentCache);
  writeJson(path.join(cacheDir, 'custom.json'), customCache);
  writeJson(path.join(cacheDir, 'no-cwd.json'), noCwdCache);
  fs.writeFileSync(path.join(cacheDir, 'broken.json'), brokenCacheText, 'utf8');

  const sessionRoot = sessionsDir(current);
  const oldProjectName = projectKey(path.join(previous.appSupport, 'workspace'));
  const currentProjectName = projectKey(current.workspace);
  const customProjectName = projectKey(customWorkspace);
  const noCwdName = '_no-cwd';
  assert.notEqual(oldProjectName, currentProjectName);
  const oldSessionDir = path.join(sessionRoot, oldProjectName);
  mkdirp(path.join(oldSessionDir, 'session-old'));
  fs.writeFileSync(path.join(oldSessionDir, 'session-old', 'session.v4.jsonl.zstd'), 'old-bytes', 'utf8');
  const currentSessionDir = path.join(sessionRoot, currentProjectName);
  mkdirp(path.join(currentSessionDir, 'session-cur'));
  fs.writeFileSync(path.join(currentSessionDir, 'session-cur', 'session.v4.jsonl.zstd'), 'cur-bytes', 'utf8');
  const customSessionDir = path.join(sessionRoot, customProjectName);
  mkdirp(path.join(customSessionDir, 'session-custom'));
  fs.writeFileSync(path.join(customSessionDir, 'session-custom', 'session.v4.jsonl.zstd'), 'custom-bytes', 'utf8');
  mkdirp(path.join(sessionRoot, noCwdName));

  const logs = [];
  const report = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    log: (line) => logs.push(line),
    now: () => STAMP,
  });
  assert.equal(report.changed, true);
  assert.equal(report.error, undefined);
  assert.deepEqual([...report.projcacheQuarantined].sort(), ['stale-standalone.json', 'stale.json']);
  assert.deepEqual(report.sessionDirsQuarantined, [oldProjectName]);
  const backupRoot = quarantineRoot(current, STAMP_SLUG);
  assert.equal(report.backupDir, backupRoot);

  // Moved, not deleted, and byte-identical.
  assert.equal(fs.existsSync(path.join(cacheDir, 'stale.json')), false);
  assert.equal(fs.existsSync(path.join(cacheDir, 'stale-standalone.json')), false);
  assert.deepEqual(readJson(path.join(backupRoot, 'session_projcache', 'stale.json')), staleCache);
  assert.deepEqual(readJson(path.join(backupRoot, 'session_projcache', 'stale-standalone.json')), staleStandalone);

  // Current-container caches, no-cwd cache and unreadable cache stay untouched.
  assert.deepEqual(readJson(path.join(cacheDir, 'current.json')), currentCache);
  assert.deepEqual(readJson(path.join(cacheDir, 'custom.json')), customCache);
  assert.deepEqual(readJson(path.join(cacheDir, 'no-cwd.json')), noCwdCache);
  assert.equal(fs.readFileSync(path.join(cacheDir, 'broken.json'), 'utf8'), brokenCacheText);

  // Old session project directory is quarantined as a whole; current ones stay.
  assert.equal(fs.existsSync(oldSessionDir), false);
  assert.equal(
    fs.readFileSync(path.join(backupRoot, 'sessions', oldProjectName, 'session-old', 'session.v4.jsonl.zstd'), 'utf8'),
    'old-bytes',
  );
  assert.equal(
    fs.readFileSync(path.join(currentSessionDir, 'session-cur', 'session.v4.jsonl.zstd'), 'utf8'),
    'cur-bytes',
  );
  assert.equal(
    fs.readFileSync(path.join(customSessionDir, 'session-custom', 'session.v4.jsonl.zstd'), 'utf8'),
    'custom-bytes',
  );
  assert.ok(fs.existsSync(path.join(sessionRoot, noCwdName)));
  assert.ok(logs.some((line) => line.includes('projection cache broken.json unreadable')));

  // Second run is a no-op.
  const second = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    log: (line) => logs.push(line),
    now: () => STAMP,
  });
  assert.equal(second.changed, false);
  assert.equal(second.backupDir, null);
  assert.deepEqual(second.projcacheQuarantined, []);
  assert.deepEqual(second.sessionDirsQuarantined, []);
  assert.ok(fs.existsSync(currentSessionDir));
  assert.ok(fs.existsSync(customSessionDir));
  assert.ok(fs.existsSync(path.join(backupRoot, 'sessions', oldProjectName)));
});

test('malformed or foreign workspace.json is left untouched without throwing; other stages still run', (t) => {
  const root = makeRoot(t, 'malformed');
  const current = containerLayout(root, CURRENT_UUID);
  const previous = containerLayout(root, OLD_UUID);
  mkdirp(current.workspace);
  const file = registryFile(current);
  mkdirp(path.dirname(file));
  const malformedText = '{"unit":{"name":"workspace","version":2},"global":';
  fs.writeFileSync(file, malformedText, 'utf8');

  const cacheDir = projcacheDir(current);
  writeJson(path.join(cacheDir, 'stale.json'), {
    version: 7,
    record: { identity: { cwd: path.join(previous.appSupport, 'workspace') }, rows: {} },
  });
  const logs = [];
  const report = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    log: (line) => logs.push(line),
    now: () => STAMP,
  });
  assert.equal(report.error, undefined);
  assert.equal(report.changed, true, 'projection-cache quarantine still runs');
  assert.equal(fs.readFileSync(file, 'utf8'), malformedText);
  assert.equal(fs.existsSync(path.join(report.backupDir, 'workspace.json')), false);
  assert.deepEqual(report.projcacheQuarantined, ['stale.json']);
  assert.ok(logs.some((line) => line.includes('workspace.json is not valid JSON')));

  // Foreign / unexpected shape (wrong unit version) is also untouched.
  const foreign = workspaceDocument({ global: { workspaceIds: [] } });
  foreign.unit.version = 3;
  const foreignText = `${JSON.stringify(foreign, null, 2)}\n`;
  fs.writeFileSync(file, foreignText, 'utf8');
  const second = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    log: (line) => logs.push(line),
    now: () => STAMP,
  });
  assert.equal(second.error, undefined);
  assert.equal(second.changed, false);
  assert.equal(fs.readFileSync(file, 'utf8'), foreignText);
  assert.ok(logs.some((line) => line.includes('unexpected shape/version')));

  // A structurally invalid global is also left alone.
  const badShape = { unit: { name: 'workspace', version: 2 }, global: null, tables: { workspaces: {} } };
  const badShapeText = `${JSON.stringify(badShape, null, 2)}\n`;
  fs.writeFileSync(file, badShapeText, 'utf8');
  const third = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    log: (line) => logs.push(line),
    now: () => STAMP,
  });
  assert.equal(third.error, undefined);
  assert.equal(third.changed, false);
  assert.equal(fs.readFileSync(file, 'utf8'), badShapeText);
});

test('skips entirely when dataRoot is not inside an iOS app container', (t) => {
  const root = makeRoot(t, 'plain');
  const dataRoot = path.join(root, 'plain-data', 'harness-mobile');
  mkdirp(path.join(dataRoot, 'workspace'));
  const dshHome = path.join(dataRoot, 'home', '.dsh');
  const layout = { dshHome };
  const oldPath = path.join(
    root, 'Containers', 'Data', 'Application', OLD_UUID,
    'Library', 'Application Support', 'harness-mobile', 'workspace',
  );
  const file = registryFile(layout);
  const original = workspaceDocument({
    global: { workspaceIds: ['w-old'] },
    workspaces: { 'w-old': workspaceRecord(oldPath, ['s-old']) },
  });
  writeJson(file, original);
  const before = fs.readFileSync(file, 'utf8');
  const cacheDir = projcacheDir(layout);
  writeJson(path.join(cacheDir, 'stale.json'), {
    version: 7,
    record: { identity: { cwd: oldPath }, rows: {} },
  });
  const oldProject = projectKey(oldPath);
  mkdirp(path.join(sessionsDir(layout), oldProject));

  const logs = [];
  const report = repairStaleContainerState({
    dataRoot,
    dshHome,
    log: (line) => logs.push(line),
    now: () => STAMP,
  });
  assert.equal(report.skipped, true);
  assert.equal(report.changed, false);
  assert.equal(report.backupDir, null);
  assert.equal(report.reason, 'data root is not inside an iOS app container');
  assert.equal(fs.readFileSync(file, 'utf8'), before);
  assert.ok(fs.existsSync(path.join(cacheDir, 'stale.json')));
  assert.ok(fs.existsSync(path.join(sessionsDir(layout), oldProject)));
  assert.equal(fs.existsSync(path.join(dshHome, 'container-repair-quarantine')), false);
  assert.deepEqual(logs, []);
});

test('cleans pendingMutation, orphan/duplicate order ids and duplicate session ownership so the registry validates', (t) => {
  const root = makeRoot(t, 'consistency');
  const current = containerLayout(root, CURRENT_UUID);
  mkdirp(current.workspace);
  const secondDir = path.join(current.appSupport, 'projects', 'second');
  const thirdDir = path.join(current.appSupport, 'projects', 'third');
  mkdirp(secondDir);
  mkdirp(thirdDir);
  const file = registryFile(current);
  const original = workspaceDocument({
    global: {
      workspaceIds: ['w-one', 'w-one', 'w-missing', 'w-two'],
      pendingMutation: { operation: 'create', workspaceId: 'w-three' },
      defaultWorkspaceId: 'w-missing',
    },
    workspaces: {
      'w-one': workspaceRecord(current.workspace, ['s-shared', 's-one']),
      'w-two': workspaceRecord(secondDir, ['s-shared', 's-two']),
      'w-three': workspaceRecord(thirdDir, ['s-three']),
    },
  });
  writeJson(file, original);

  const report = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    now: () => STAMP,
  });
  assert.equal(report.changed, true);
  assert.equal(report.error, undefined);
  const after = readJson(file);
  assert.deepEqual(after.global.workspaceIds, ['w-one', 'w-two', 'w-three']);
  assert.deepEqual(after.tables.workspaces['w-one'].sessionIds, ['s-shared', 's-one']);
  assert.deepEqual(after.tables.workspaces['w-two'].sessionIds, ['s-two']);
  assert.deepEqual(after.tables.workspaces['w-three'].sessionIds, ['s-three']);
  assert.equal(Object.hasOwn(after.global, 'defaultWorkspaceId'), false);
  assert.deepEqual(report.workspaces.kept.sort(), ['w-one', 'w-three', 'w-two']);
  assert.deepEqual(report.workspaces.dropped, []);
  assertRegistryValid(after);
  assert.ok(fs.existsSync(path.join(report.backupDir, 'workspace.json')));
});

test('keeps the first current-container record on a duplicate path and drops invalid records', (t) => {
  const root = makeRoot(t, 'duplicate');
  const current = containerLayout(root, CURRENT_UUID);
  mkdirp(current.workspace);
  const file = registryFile(current);
  const original = workspaceDocument({
    global: { workspaceIds: ['w-second', 'w-first', 'w-bad'] },
    workspaces: {
      'w-first': workspaceRecord(current.workspace, ['s-first'], 'First'),
      'w-second': workspaceRecord(current.workspace, ['s-second'], 'Second'),
      'w-bad': { path: 42, title: 'Bad object' },
    },
  });
  writeJson(file, original);

  const report = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    now: () => STAMP,
  });
  assert.equal(report.changed, true);
  assert.equal(report.error, undefined);
  const after = readJson(file);
  assert.deepEqual(after.global.workspaceIds, ['w-first']);
  assert.deepEqual(Object.keys(after.tables.workspaces), ['w-first']);
  const reasons = new Map(report.workspaces.dropped.map((entry) => [entry.id, entry.reason]));
  assert.equal(reasons.get('w-second'), 'duplicate-path');
  assert.equal(reasons.get('w-bad'), 'invalid-record');
  assertRegistryValid(after);
});

test('a blocked quarantine destination is logged fail-soft and does not stop the remaining repairs', (t) => {
  const root = makeRoot(t, 'failsoft');
  const current = containerLayout(root, CURRENT_UUID);
  const previous = containerLayout(root, OLD_UUID);
  mkdirp(current.workspace);
  const stampSlug = '2026-02-03T04-05-06-000Z';
  const backupRoot = quarantineRoot(current, stampSlug);
  mkdirp(backupRoot);
  // A regular file where the projection-cache quarantine directory should go.
  fs.writeFileSync(path.join(backupRoot, 'session_projcache'), 'blocker', 'utf8');

  const cacheDir = projcacheDir(current);
  const staleCache = {
    version: 7,
    record: { identity: { cwd: path.join(previous.appSupport, 'workspace') }, rows: {} },
  };
  writeJson(path.join(cacheDir, 'stale.json'), staleCache);
  const oldProject = projectKey(path.join(previous.appSupport, 'workspace'));
  const oldDir = path.join(sessionsDir(current), oldProject);
  mkdirp(path.join(oldDir, 'session-old'));

  const logs = [];
  const report = repairStaleContainerState({
    dataRoot: current.appSupport,
    dshHome: current.dshHome,
    log: (line) => logs.push(line),
    now: () => new Date('2026-02-03T04:05:06.000Z'),
  });
  assert.equal(report.error, undefined, 'per-item failure must not surface as a stage error');
  assert.equal(report.changed, true);
  assert.equal(report.backupDir, backupRoot);
  assert.deepEqual(report.projcacheQuarantined, []);
  assert.deepEqual(report.sessionDirsQuarantined, [oldProject]);
  assert.ok(logs.some((line) => line.includes('failed to quarantine projection cache stale.json')));
  assert.deepEqual(readJson(path.join(cacheDir, 'stale.json')), staleCache, 'failed move leaves the cache readable in place');
  assert.equal(fs.existsSync(oldDir), false);
  assert.ok(fs.existsSync(path.join(backupRoot, 'sessions', oldProject)));
});
