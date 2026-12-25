// Idempotently register the `web-search-free` provider row in the active web
// profile's own patch ($DSH_HOME/profiles/web/cordis.patch.yml).
//
// Why not in the --patch CLI overlay (patches/web-ios.yml): DSH 0.3.0-rc.4
// dsh-config-editor's replaceConfig() requires an entry's declaration index to
// be inside the profile prefix. A row declared by a command-line overlay has
// index >= prefix.length, so every settings/mutate on `web-search-free` rejects
// with: Configuration for "web-search-free" is overridden by a home patch or
// command-line overlay. A profile patch insert is inside the prefix, so
// dsh-settings can persist the user's engine keys and config there.
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';

export const WEB_SEARCH_FREE_ID = 'web-search-free';
export const WEB_SEARCH_FREE_NAME = 'dsh-web-search-free';
export const PROFILE_NAME = 'web';
export const PROFILE_PATCH_FILENAME = 'cordis.patch.yml';

// `yaml` is the same parser DSH's config-editor uses, kept as a direct
// dependency so the seed survives npm dependency-tree changes.
const { Scalar, isMap, isSeq, parseDocument, visit } = createRequire(import.meta.url)('yaml');

const PATCH_COMMENT = [
  '# Harness Mobile: web-search-free must be declared in this writable profile',
  '# patch (not a --patch overlay), so dsh-settings can save search engine config.',
].join('\n');

function parsePatchDocument(text) {
  const document = parseDocument(text, {
    // Matches dsh-config-editor: preserve !!js Loader expressions verbatim.
    customTags: [{ tag: 'tag:yaml.org,2002:js', resolve: (value) => value }],
  });
  if (document.errors[0] !== undefined) throw document.errors[0];
  if (!isSeq(document.contents)) throw new Error('web profile cordis.patch.yml must be a YAML sequence');
  document.contents.flow = false;
  return document;
}

/** 'present' | 'custom' | 'absent' — 'custom' means the user declared the same id differently. */
function findInsertState(items) {
  for (const item of items) {
    if (!isMap(item)) continue;
    const list = item.get('insert');
    if (!isSeq(list)) continue;
    for (const row of list.items) {
      if (!isMap(row) || row.get('id') !== WEB_SEARCH_FREE_ID) continue;
      return row.get('name') === WEB_SEARCH_FREE_NAME ? 'present' : 'custom';
    }
  }
  return 'absent';
}

/**
 * Ensure the web profile patch declares `web-search-free` exactly once.
 * Existing patch rows, comments, !!js expressions, and saved plugin config
 * overrides are preserved. Safe to call on every launch.
 * @param {string} dshHome - DSH home directory ($DSH_HOME).
 * @param {{ log?: (message: string) => void }} [options]
 * @returns {{ patchPath: string, changed: boolean, created: boolean, customName?: string }}
 */
export function ensureWebSearchFreeProfilePatch(dshHome, options = {}) {
  if (typeof dshHome !== 'string' || dshHome === '') throw new Error('dshHome is required');
  const log = typeof options.log === 'function' ? options.log : () => {};
  const profileDir = path.join(dshHome, 'profiles', PROFILE_NAME);
  const patchPath = path.join(profileDir, PROFILE_PATCH_FILENAME);
  fs.mkdirSync(profileDir, { recursive: true });

  let existing = null;
  try {
    existing = fs.readFileSync(patchPath, 'utf8');
  } catch (error) {
    if (error?.code !== 'ENOENT') throw error;
  }
  const document = parsePatchDocument(!existing || existing.trim() === '' ? '[]\n' : existing);
  const state = findInsertState(document.contents.items);
  if (state === 'present') return { patchPath, changed: false, created: existing === null };
  if (state === 'custom') {
    log('web-search-free insert row already exists with a custom name; leaving user patch untouched');
    return { patchPath, changed: false, created: existing === null, customName: true };
  }

  const node = document.createNode({ insert: [{ id: WEB_SEARCH_FREE_ID, name: WEB_SEARCH_FREE_NAME }] });
  node.commentBefore = PATCH_COMMENT;
  document.contents.add(node);
  // Restore !!js expression nodes converted to { __jsExpr } by the custom tag resolver.
  visit(document, { Map(_key, map) {
    if (map.items.length !== 1 || typeof map.get('__jsExpr') !== 'string') return;
    const expression = new Scalar(map.get('__jsExpr'));
    expression.tag = 'tag:yaml.org,2002:js';
    return expression;
  } });
  const text = String(document);
  parsePatchDocument(text); // fail before writing if serialization is invalid

  const tmpPath = `${patchPath}.tmp`;
  fs.writeFileSync(tmpPath, text, { mode: 0o600 });
  fs.renameSync(tmpPath, patchPath);
  log(`registered web-search-free in web profile patch: ${patchPath}`);
  return { patchPath, changed: true, created: existing === null };
}
