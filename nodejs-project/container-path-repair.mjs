// Pre-boot repair for persisted DSH state that still points at an older iOS
// app-container path (the container UUID changes after reinstall / re-sign).
//
// DSH stores canonical absolute workspace paths in its workspace registry and
// session cwd in its projection cache. When the app's data container moves
// those paths point outside the current sandbox, and creating/resuming a
// session fails with EPERM while ensuring the old directory. This module runs
// before the engine opens its storages:
//   - workspace records inside the current container (even when temporarily
//     missing on disk) or outside any data container (App Group, external
//     folders) stay, subject only to record sanitizing;
//   - stale foreign-container records are remapped when the same relative
//     directory exists in the current container and is not claimed by another
//     workspace;
//   - otherwise the stale foreign-container registration is dropped (DSH
//     keeps session logs and files on disk; this only clears the entry);
//   - projection-cache records and session project directories bound to a
//     foreign data container are moved into a quarantine folder under DSH_HOME
//     so the engine never indexes or resumes them. Nothing is deleted.
// Every stage is fail-soft: a repair error must not block engine startup.
import fs from 'node:fs';
import path from 'node:path';

const IS_WINDOWS = process.platform === 'win32';

function toPosix(value) {
  return String(value).replace(/\\/g, '/');
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

/** `/…/Containers/Data/Application/<uuid>` prefix of an iOS data-container path. */
function containerRootOf(value) {
  const posix = toPosix(value);
  const match = /^(.*?\/Containers\/Data\/Application\/[^/]+)(?:\/|$)/.exec(posix);
  return match ? match[1] : null;
}

/** `/private/var/...` and `/var/...` name the same location on iOS. */
function stripPrivateVar(posix) {
  return posix.replace(/^\/private(?=\/var(?:\/|$))/, '');
}

function realpathSync(candidate) {
  if (typeof fs.realpathSync.native === 'function') return fs.realpathSync.native(candidate);
  return fs.realpathSync(candidate);
}

/**
 * Resolve symlinks for the deepest existing ancestor of `candidate` and append
 * the remaining (not yet existing) segments verbatim. Unlike a plain
 * path.resolve fallback this canonicalizes `/var` → `/private/var` and drive
 * letter casing even when the leaf directory is gone.
 */
function canonicalize(candidate) {
  const absolute = path.resolve(candidate);
  let current = absolute;
  const missing = [];
  for (;;) {
    try {
      const real = realpathSync(current);
      return missing.length === 0 ? real : path.join(real, ...missing.reverse());
    } catch {
      const parent = path.dirname(current);
      if (parent === current) return absolute;
      missing.push(path.basename(current));
      current = parent;
    }
  }
}

function isDirectory(candidate) {
  try { return fs.statSync(candidate).isDirectory(); } catch { return false; }
}

/** Comparable key of a path: canonical, POSIX separators, `/var` normalized. */
function makePathKey(candidate, lowerCase) {
  const key = stripPrivateVar(toPosix(canonicalize(candidate)));
  return lowerCase ? key.toLowerCase() : key;
}

/** DSH projectKey(): separators become '-', unsafe units become '~XXXX'. */
function containerUuidFromProjectDirName(name) {
  if (!name.startsWith('--')) return null;
  const match = /Containers-Data-Application-([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})(?:-|$)/.exec(name);
  return match ? match[1].toLowerCase() : null;
}

/** Never overwrite an earlier quarantine entry with the same name. */
function uniqueDestination(to) {
  if (!fs.existsSync(to)) return to;
  for (let index = 1; index < 1000; index += 1) {
    const candidate = `${to}-${index}`;
    if (!fs.existsSync(candidate)) return candidate;
  }
  return `${to}-${process.pid}-${Date.now()}`;
}

function moveInto(from, to) {
  const destination = uniqueDestination(to);
  fs.mkdirSync(path.dirname(destination), { recursive: true });
  fs.renameSync(from, destination);
  return destination;
}

/** Replace `file` in one rename after writing a same-directory temp file. */
function writeFileAtomic(file, content) {
  const temporary = `${file}.${process.pid}.${Date.now()}.container-repair.tmp`;
  try {
    fs.writeFileSync(temporary, content, { encoding: 'utf8', mode: 0o600 });
    fs.renameSync(temporary, file);
  } catch (error) {
    try { fs.rmSync(temporary, { force: true }); } catch { /* ignore */ }
    throw error;
  }
}

function defaultTitle(pathValue) {
  const base = path.basename(pathValue);
  return base.length > 0 ? base : pathValue;
}

/**
 * Bring a kept workspace record back to the rc.4 zod shape (title string,
 * unique string sessionIds, ISO-ish timestamps). Returns the same object when
 * nothing changed so callers can detect edits by identity.
 */
function sanitizeWorkspaceRecord(record, nowIso) {
  let changed = false;
  let sessionIds;
  if (Array.isArray(record.sessionIds)) {
    sessionIds = [];
    const seen = new Set();
    for (const sessionId of record.sessionIds) {
      if (typeof sessionId !== 'string' || seen.has(sessionId)) { changed = true; continue; }
      seen.add(sessionId);
      sessionIds.push(sessionId);
    }
    if (sessionIds.length !== record.sessionIds.length) changed = true;
  } else {
    sessionIds = [];
    changed = true;
  }
  let title = record.title;
  if (typeof title !== 'string') { title = defaultTitle(record.path); changed = true; }
  let createdAt = record.createdAt;
  if (typeof createdAt !== 'string') { createdAt = nowIso; changed = true; }
  let updatedAt = record.updatedAt;
  if (typeof updatedAt !== 'string') { updatedAt = nowIso; changed = true; }
  if (!changed) return record;
  return { ...record, title, sessionIds, createdAt, updatedAt };
}

function repairWorkspaceRegistry({ dshHome, containerRootPosix, containerKey, backupRoot, log, report, nowIso }) {
  const file = path.join(dshHome, 'storages', 'workspace.json');
  let originalText;
  try {
    originalText = fs.readFileSync(file, 'utf8');
  } catch (error) {
    if (error?.code !== 'ENOENT') {
      log(`container-repair: workspace.json unreadable, left untouched (${error?.message || error})`);
    }
    return;
  }

  let document;
  try {
    document = JSON.parse(originalText);
  } catch (error) {
    log(`container-repair: workspace.json is not valid JSON, left untouched (${error?.message || error})`);
    return;
  }
  const global = document?.global;
  const table = document?.tables?.workspaces;
  const shapeOk = isPlainObject(document)
    && isPlainObject(document.unit)
    && document.unit.name === 'workspace'
    && document.unit.version === 2
    && isPlainObject(global)
    && isPlainObject(table);
  if (!shapeOk) {
    log('container-repair: workspace.json has an unexpected shape/version, left untouched');
    return;
  }

  const containerCompare = IS_WINDOWS ? containerKey.toLowerCase() : containerKey;
  const pathKey = (candidate) => makePathKey(candidate, IS_WINDOWS);
  const insideCurrentContainer = (candidate) => {
    const key = pathKey(candidate);
    return key === containerCompare || key.startsWith(containerCompare + '/');
  };

  const entries = Object.entries(table);
  const decided = new Set();
  const keep = new Map();
  const claimed = new Map();
  const dropped = [];
  const remapped = [];
  let structuralChanged = false;

  const noteDropped = (entry) => {
    dropped.push(entry);
    decided.add(entry.id);
  };

  // Pass 1: records that already live in the current container keep priority
  // over stale records that would remap onto the same directory. Keep them
  // even when the directory is temporarily missing (unmounted / not yet
  // materialized at boot).
  for (const [id, record] of entries) {
    if (!isPlainObject(record)) continue;
    const rawPath = record.path;
    if (typeof rawPath !== 'string' || rawPath.length === 0 || !path.isAbsolute(rawPath)) continue;
    if (!insideCurrentContainer(rawPath)) continue;
    const key = pathKey(rawPath);
    if (claimed.has(key)) {
      noteDropped({ id, path: rawPath, reason: 'duplicate-path' });
      continue;
    }
    claimed.set(key, id);
    const clean = sanitizeWorkspaceRecord(record, nowIso);
    if (clean !== record) structuralChanged = true;
    keep.set(id, clean);
    decided.add(id);
  }

  // Pass 2: remaining records — keep non-container paths as-is, remap foreign
  // container roots via the current root, or drop unmappable stale roots.
  for (const [id, record] of entries) {
    if (decided.has(id)) continue;
    const rawPath = isPlainObject(record) && typeof record.path === 'string' ? record.path : null;
    if (rawPath === null || rawPath.length === 0 || !path.isAbsolute(rawPath)) {
      noteDropped({ id, reason: 'invalid-record' });
      continue;
    }
    const oldRoot = containerRootOf(rawPath);
    if (oldRoot === null || pathKey(oldRoot) === containerCompare) {
      const key = pathKey(rawPath);
      if (claimed.has(key)) {
        noteDropped({ id, path: rawPath, reason: 'duplicate-path' });
        continue;
      }
      claimed.set(key, id);
      const clean = sanitizeWorkspaceRecord(record, nowIso);
      if (clean !== record) structuralChanged = true;
      keep.set(id, clean);
      decided.add(id);
      continue;
    }
    const remainder = toPosix(rawPath).slice(oldRoot.length);
    const segments = remainder.split('/').filter((segment) => segment.length > 0 && segment !== '.');
    if (segments.includes('..')) {
      noteDropped({ id, path: rawPath, reason: 'invalid-relative-path' });
      continue;
    }
    const candidate = path.join(path.normalize(containerRootPosix), ...segments);
    if (!isDirectory(candidate) || !insideCurrentContainer(candidate)) {
      noteDropped({ id, path: rawPath, reason: 'stale-and-unmappable' });
      continue;
    }
    const key = pathKey(candidate);
    if (claimed.has(key)) {
      noteDropped({ id, path: rawPath, reason: 'stale-and-collides-with-current-workspace' });
      continue;
    }
    const canonical = canonicalize(candidate);
    const clean = sanitizeWorkspaceRecord({ ...record, path: canonical }, nowIso);
    claimed.set(key, id);
    keep.set(id, clean);
    remapped.push({ id, from: rawPath, to: canonical });
    structuralChanged = true;
    decided.add(id);
  }

  // Publish the kept records back into the table (sanitized/remapped copies
  // included) and delete every dropped registration.
  for (const id of Object.keys(table)) {
    if (!keep.has(id)) {
      delete table[id];
      structuralChanged = true;
      continue;
    }
    const next = keep.get(id);
    if (table[id] !== next) {
      table[id] = next;
      structuralChanged = true;
    }
  }

  // Order: keep original relative order for surviving ids, append kept rows
  // that were missing from the order, drop duplicates and unknown ids.
  const originalOrder = Array.isArray(global.workspaceIds) ? global.workspaceIds : null;
  const newOrder = [];
  const inOrder = new Set();
  for (const id of originalOrder ?? []) {
    if (typeof id === 'string' && keep.has(id) && !inOrder.has(id)) {
      inOrder.add(id);
      newOrder.push(id);
    }
  }
  for (const id of keep.keys()) {
    if (!inOrder.has(id)) {
      inOrder.add(id);
      newOrder.push(id);
    }
  }
  const orderChanged = originalOrder === null
    || newOrder.length !== originalOrder.length
    || newOrder.some((id, index) => id !== originalOrder[index]);
  if (orderChanged) {
    global.workspaceIds = newOrder;
    structuralChanged = true;
  }

  // One session may be accounted to only one workspace; keep the first owner
  // in final order and strip the duplicate slot from later records.
  const sessionOwner = new Map();
  for (const id of newOrder) {
    const record = keep.get(id);
    const unique = [];
    let lost = false;
    for (const sessionId of record.sessionIds) {
      if (sessionOwner.has(sessionId)) { lost = true; continue; }
      sessionOwner.set(sessionId, id);
      unique.push(sessionId);
    }
    if (lost) {
      const next = { ...record, sessionIds: unique };
      keep.set(id, next);
      table[id] = next;
      structuralChanged = true;
    }
  }

  if (Object.hasOwn(global, 'pendingMutation')) {
    delete global.pendingMutation;
    structuralChanged = true;
  }
  if (Object.hasOwn(global, 'defaultWorkspaceId')) {
    const fallback = global.defaultWorkspaceId;
    if (typeof fallback !== 'string' || !keep.has(fallback)) {
      delete global.defaultWorkspaceId;
      structuralChanged = true;
    }
  }
  for (const field of ['archivedSessionIds', 'pinnedSessionIds']) {
    if (!Object.hasOwn(global, field)) continue;
    const value = global[field];
    if (!Array.isArray(value)) {
      global[field] = [];
      structuralChanged = true;
      continue;
    }
    const clean = [];
    const seen = new Set();
    for (const sessionId of value) {
      if (typeof sessionId !== 'string' || seen.has(sessionId)) continue;
      seen.add(sessionId);
      clean.push(sessionId);
    }
    if (clean.length !== value.length) {
      global[field] = clean;
      structuralChanged = true;
    }
  }
  if (typeof global.initialized !== 'boolean') {
    global.initialized = true;
    structuralChanged = true;
  }

  const changed = remapped.length > 0 || dropped.length > 0 || structuralChanged;
  if (!changed) return;

  fs.mkdirSync(backupRoot, { recursive: true });
  fs.copyFileSync(file, uniqueDestination(path.join(backupRoot, 'workspace.json')));
  writeFileAtomic(file, `${JSON.stringify(document, null, 2)}\n`);

  report.changed = true;
  report.backupDir = backupRoot;
  report.workspaces = { kept: [...keep.keys()], remapped, dropped };
  log(`container-repair: workspace registry repaired: kept=${keep.size} remapped=${remapped.length} dropped=${dropped.length}`);
}

function quarantineStaleProjectionCache({ dshHome, isForeignContainerPath, backupRoot, log, report }) {
  const dir = path.join(dshHome, 'storages', 'session_projcache', 'sessions');
  let names;
  try {
    names = fs.readdirSync(dir).filter((name) => name.endsWith('.json'));
  } catch {
    return;
  }
  for (const name of names) {
    const full = path.join(dir, name);
    let document;
    try {
      document = JSON.parse(fs.readFileSync(full, 'utf8'));
    } catch {
      log(`container-repair: projection cache ${name} unreadable, left as is`);
      continue;
    }
    const cwd = document?.record?.identity?.cwd;
    if (typeof cwd !== 'string' || cwd.length === 0) continue;
    if (!isForeignContainerPath(cwd)) continue;
    try {
      moveInto(full, path.join(backupRoot, 'session_projcache', name));
      report.projcacheQuarantined.push(name);
      report.changed = true;
      report.backupDir = backupRoot;
    } catch (error) {
      log(`container-repair: failed to quarantine projection cache ${name}: ${error?.message || error}`);
    }
  }
}

function quarantineStaleSessionDirs({ dshHome, currentUuid, backupRoot, log, report }) {
  const dir = path.join(dshHome, 'sessions');
  let entries;
  try {
    entries = fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return;
  }
  for (const entry of entries) {
    if (!entry.isDirectory()) continue;
    const uuid = containerUuidFromProjectDirName(entry.name);
    if (uuid === null || uuid === currentUuid) continue;
    const from = path.join(dir, entry.name);
    try {
      moveInto(from, path.join(backupRoot, 'sessions', entry.name));
      report.sessionDirsQuarantined.push(entry.name);
      report.changed = true;
      report.backupDir = backupRoot;
    } catch (error) {
      log(`container-repair: failed to quarantine session directory ${entry.name}: ${error?.message || error}`);
    }
  }
}

/**
 * Repair persisted DSH state whose workspace/session paths belong to an older
 * app container. Idempotent; a no-op when everything already lives in the
 * current container or outside data containers. Never throws for I/O or parse
 * failures — the failure is reported on the returned object and logged.
 *
 * @param {{ dataRoot: string, dshHome: string, log?: (text: string) => void, now?: () => Date }} options
 * @returns {{
 *   skipped: boolean, changed: boolean, backupDir: string | null, currentContainerUuid?: string,
 *   reason?: string, error?: string,
 *   workspaces: { kept: string[], remapped: { id: string, from: string, to: string }[], dropped: object[] },
 *   projcacheQuarantined: string[], sessionDirsQuarantined: string[],
 * }}
 */
export function repairStaleContainerState({ dataRoot, dshHome, log = () => {}, now = () => new Date() } = {}) {
  const report = {
    skipped: false,
    changed: false,
    backupDir: null,
    workspaces: { kept: [], remapped: [], dropped: [] },
    projcacheQuarantined: [],
    sessionDirsQuarantined: [],
  };
  try {
    if (typeof dataRoot !== 'string' || typeof dshHome !== 'string' || dataRoot.length === 0 || dshHome.length === 0) {
      throw new Error('dataRoot and dshHome are required');
    }
    const containerRootPosix = containerRootOf(canonicalize(dataRoot));
    if (containerRootPosix === null) {
      report.skipped = true;
      report.reason = 'data root is not inside an iOS app container';
      return report;
    }
    const containerKey = stripPrivateVar(toPosix(containerRootPosix));
    const currentUuid = containerKey.slice(containerKey.lastIndexOf('/') + 1).toLowerCase();
    report.currentContainerUuid = currentUuid;

    const timestamp = now().toISOString();
    const stamp = timestamp.replace(/[:.]/g, '-');
    const backupRoot = path.join(dshHome, 'container-repair-quarantine', stamp);
    const containerCompare = IS_WINDOWS ? containerKey.toLowerCase() : containerKey;
    const insideCurrentContainer = (candidate) => {
      const key = makePathKey(candidate, IS_WINDOWS);
      return key === containerCompare || key.startsWith(containerCompare + '/');
    };
    const isForeignContainerPath = (candidate) => {
      const oldRoot = containerRootOf(candidate);
      return oldRoot !== null && makePathKey(oldRoot, IS_WINDOWS) !== containerCompare;
    };

    const stage = (label, run) => {
      try {
        run();
      } catch (error) {
        if (report.error === undefined) report.error = String(error?.message || error);
        log(`container-repair: ${label} failed, continuing: ${error?.stack || error}`);
      }
    };

    stage('workspace registry', () => repairWorkspaceRegistry({
      dshHome, containerRootPosix, containerKey, backupRoot, log, report, nowIso: timestamp,
    }));
    stage('projection cache', () => quarantineStaleProjectionCache({
      dshHome, isForeignContainerPath, backupRoot, log, report,
    }));
    stage('session directories', () => quarantineStaleSessionDirs({
      dshHome, currentUuid, backupRoot, log, report,
    }));

    if (report.changed) {
      log(`container-repair: done (projcache=${report.projcacheQuarantined.length} sessionDirs=${report.sessionDirsQuarantined.length} quarantine=${backupRoot})`);
    }
  } catch (error) {
    report.error = String(error?.message || error);
    log('container-repair: failed, engine startup continues: ' + (error?.stack || error));
  }
  return report;
}
