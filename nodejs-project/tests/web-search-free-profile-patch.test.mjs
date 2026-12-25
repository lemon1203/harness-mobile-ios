// Offline regression for web-search-free registration in the writable web
// profile patch ($DSH_HOME/profiles/web/cordis.patch.yml).
// Run: node nodejs-project/tests/web-search-free-profile-patch.test.mjs
// Uses only Node built-ins + `yaml`, a fake local plugin, and (when present)
// the real installed DSH config-editor/settings HTTP API. No network calls,
// no real keys, no DSH installation modifications.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { createRequire } from 'node:module';
import { once } from 'node:events';
import { fileURLToPath, pathToFileURL } from 'node:url';
import {
  ensureWebSearchFreeProfilePatch,
  WEB_SEARCH_FREE_ID,
  WEB_SEARCH_FREE_NAME,
} from '../patches/ensure-web-search-free-profile-patch.mjs';

const { isMap, isSeq, parseDocument } = createRequire(import.meta.url)('yaml');
const TEST_SEARXNG_URL = 'http://127.0.0.1:8888';

function parsePatch(text) {
  const document = parseDocument(text, {
    customTags: [{ tag: 'tag:yaml.org,2002:js', resolve: (value) => value }],
  });
  assert.equal(document.errors.length, 0, 'patch parses cleanly');
  assert.ok(isSeq(document.contents), 'patch is a YAML sequence');
  return document;
}

function insertRows(document) {
  return document.contents.items.flatMap((item) => (
    isMap(item) && isSeq(item.get('insert')) ? item.get('insert').items : []
  ));
}

function overrideRows(document) {
  return document.contents.items.filter((item) => isMap(item) && item.get('insert') === undefined);
}

const root = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'hm-wsf-profile-')));
try {
  // 1. First launch: profile directory and patch file do not exist yet.
  const freshHome = path.join(root, 'fresh-home');
  const first = ensureWebSearchFreeProfilePatch(freshHome);
  assert.equal(first.created, true);
  assert.equal(first.changed, true);
  assert.equal(first.patchPath, path.join(freshHome, 'profiles', 'web', 'cordis.patch.yml'));
  const freshText = fs.readFileSync(first.patchPath, 'utf8');
  const freshInserts = insertRows(parsePatch(freshText));
  assert.equal(freshInserts.length, 1);
  assert.equal(freshInserts[0].get('id'), WEB_SEARCH_FREE_ID);
  assert.equal(freshInserts[0].get('name'), WEB_SEARCH_FREE_NAME);

  // 2. Idempotency: second and third calls must not rewrite the file.
  const second = ensureWebSearchFreeProfilePatch(freshHome);
  assert.equal(second.changed, false);
  assert.equal(fs.readFileSync(first.patchPath, 'utf8'), freshText);

  // 3. Upgrade from an existing profile patch: keep comments, other insert
  // rows, config overrides, and !!js expressions intact.
  const upgradeHome = path.join(root, 'upgrade-home');
  const upgradePatch = path.join(upgradeHome, 'profiles', 'web', 'cordis.patch.yml');
  fs.mkdirSync(path.dirname(upgradePatch), { recursive: true });
  const userPatch = [
    '# Your patch layer for this dsh profile',
    '- id: agent-preset-registry',
    '  config:',
    '    default: chat',
    '- id: demo-expression',
    '  config:',
    "    value: !!js '1 + 1'",
    '- insert:',
    '    - id: ios-listener-recovery',
    '      name: ./plugins/listener-recovery.mjs',
    '',
  ].join('\n');
  fs.writeFileSync(upgradePatch, userPatch);
  const upgraded = ensureWebSearchFreeProfilePatch(upgradeHome);
  assert.equal(upgraded.created, false);
  assert.equal(upgraded.changed, true);
  const upgradedText = fs.readFileSync(upgradePatch, 'utf8');
  assert.match(upgradedText, /^# Your patch layer for this dsh profile/);
  assert.match(upgradedText, /!!js '1 \+ 1'/);
  const upgradedDoc = parsePatch(upgradedText);
  assert.equal(overrideRows(upgradedDoc).length, 2);
  const upgradedInserts = insertRows(upgradedDoc);
  assert.deepEqual(
    upgradedInserts.map((row) => [row.get('id'), row.get('name')]),
    [['ios-listener-recovery', './plugins/listener-recovery.mjs'], [WEB_SEARCH_FREE_ID, WEB_SEARCH_FREE_NAME]],
  );
  assert.equal(ensureWebSearchFreeProfilePatch(upgradeHome).changed, false);

  // 4. Upgrade with a saved web-search-free config override but no insert row:
  // add the declaration without altering the user's saved config.
  const savedHome = path.join(root, 'saved-home');
  const savedPatch = path.join(savedHome, 'profiles', 'web', 'cordis.patch.yml');
  fs.mkdirSync(path.dirname(savedPatch), { recursive: true });
  const savedConfig = `- id: web-search-free\n  name: dsh-web-search-free\n  config:\n    searxngApiKey: ${TEST_SEARXNG_URL}\n`;
  fs.writeFileSync(savedPatch, savedConfig);
  assert.equal(ensureWebSearchFreeProfilePatch(savedHome).changed, true);
  const savedText = fs.readFileSync(savedPatch, 'utf8');
  assert.ok(savedText.startsWith(savedConfig), 'existing config override untouched');
  assert.equal(insertRows(parsePatch(savedText)).length, 1);
  assert.equal(overrideRows(parsePatch(savedText)).length, 1);
  assert.equal(ensureWebSearchFreeProfilePatch(savedHome).changed, false);

  // 5. Custom user insert row with the same id is respected, not duplicated.
  const customHome = path.join(root, 'custom-home');
  const customPatch = path.join(customHome, 'profiles', 'web', 'cordis.patch.yml');
  fs.mkdirSync(path.dirname(customPatch), { recursive: true });
  fs.writeFileSync(customPatch, '- insert:\n    - id: web-search-free\n      name: ./custom-web-search.mjs\n');
  const customResult = ensureWebSearchFreeProfilePatch(customHome);
  assert.equal(customResult.changed, false);
  assert.equal(customResult.customName, true);
  assert.equal(fs.readFileSync(customPatch, 'utf8'), '- insert:\n    - id: web-search-free\n      name: ./custom-web-search.mjs\n');

  // 6. Static integration checks: main.mjs seeds before boot; overlay no
  // longer declares web-search-free.
  const project = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
  const mainSource = fs.readFileSync(path.join(project, 'main.mjs'), 'utf8');
  const overlaySource = fs.readFileSync(path.join(project, 'patches', 'web-ios.yml'), 'utf8');
  assert.match(mainSource, /ensureWebSearchFreeProfilePatch\(dirs\.dshHome/);
  assert.ok(mainSource.indexOf('ensureWebSearchFreeProfilePatch(dirs.dshHome') < mainSource.indexOf('runCli()'));
  assert.doesNotMatch(overlaySource, /- id: web-search-free/);
  assert.match(overlaySource, /- id: ios-listener-recovery/);
  assert.match(overlaySource, /- id: session-delete/);

  // 7. Real DSH config-editor/settings reproduction (optional when an
  // installed DSH 0.3.0-rc.x is available on this machine).
  const dshModules = process.env.HM_DSH_INSTALL_ROOT
    || 'C:/Users/Administrator/AppData/Local/Programs/DeepSeek Harness/resources/app/dsh/node_modules/@deepseek-ai';
  const dshBin = path.join(dshModules, 'dsh', 'lib', 'bin.js');
  const schemasteryIndex = path.join(dshModules, 'schemastery', 'lib', 'index.mjs');
  if (process.env.HM_SKIP_DSH_REAL_TEST === '1' || !fs.existsSync(dshBin) || !fs.existsSync(schemasteryIndex)) {
    process.stdout.write('SKIP: real DSH config-editor/settings check (installed DSH not found or disabled)\n');
  } else {
    await runRealDshChecks(root, dshBin, schemasteryIndex);
  }

  process.stdout.write('PASS: web-search-free profile patch seed, upgrades, idempotency, real DSH settings save\n');
} finally {
  fs.rmSync(root, { recursive: true, force: true });
}

async function runRealDshChecks(tempRoot, dshBin, schemasteryIndex) {
  const mutateArgs = {
    ns: 'web-search-free',
    ops: [{ op: 'set', path: ['searxngApiKey'], value: TEST_SEARXNG_URL }],
  };
  const schemasteryURL = pathToFileURL(schemasteryIndex).href;

  function createFixture(mode) {
    const base = path.join(tempRoot, mode);
    const home = path.join(base, 'home');
    const profileDir = path.join(home, 'profiles', 'web');
    const packageDir = path.join(profileDir, 'node_modules', 'dsh-web-search-free');
    fs.mkdirSync(packageDir, { recursive: true });
    fs.writeFileSync(
      path.join(packageDir, 'package.json'),
      '{"name":"dsh-web-search-free","version":"1.11.1","type":"module","exports":{".":"./index.mjs"}}\n',
    );
    // Minimal stand-in with the same volatile Config shape; absolute schema
    // import lets it resolve transitive deps inside the installed DSH tree.
    fs.writeFileSync(path.join(packageDir, 'index.mjs'), [
      `import Schema from ${JSON.stringify(schemasteryURL)};`,
      "export const name = 'web-search-free';",
      'export const Config = Schema.object({',
      '  searxngApiKey: Schema.string().volatile(),',
      '  enableFetch: Schema.boolean().default(true).volatile(),',
      '});',
      'export function apply() {}',
      '',
    ].join('\n'));
    const overlay = path.join(base, 'overlay.yml');
    if (mode === 'overlay') {
      fs.writeFileSync(overlay, '- insert:\n    - id: web-search-free\n      name: dsh-web-search-free\n');
    } else {
      const seeded = ensureWebSearchFreeProfilePatch(home);
      assert.equal(seeded.changed, true);
      fs.writeFileSync(overlay, '[]\n');
    }
    return { home, profileDir, patchPath: path.join(profileDir, 'cordis.patch.yml'), overlay, logPath: path.join(base, 'dsh.log') };
  }

  async function boot(fixture) {
    const logFd = fs.openSync(fixture.logPath, 'a');
    const child = spawn(process.execPath, [
      dshBin, '--profile', 'web', '--patch', fixture.overlay,
      '--no-open', '--host', '127.0.0.1', '--port', '0',
    ], {
      env: { ...process.env, DSH_HOME: fixture.home, HOME: fixture.home, TMPDIR: tempRoot, DSH_TELEMETRY_DISABLED: '1' },
      stdio: ['ignore', logFd, logFd],
    });
    fs.closeSync(logFd);
    const deadline = Date.now() + 45000;
    let launch = null;
    let text = '';
    while (Date.now() < deadline && launch === null && child.exitCode === null) {
      await new Promise((resolve) => setTimeout(resolve, 250));
      try { text = fs.readFileSync(fixture.logPath, 'utf8'); } catch { continue; }
      launch = text.match(/dsh web:\s+(http:\/\/\S+)/)?.[1] ?? null;
    }
    if (launch === null) {
      child.kill('SIGTERM');
      throw new Error(`DSH web did not print a launch URL: ${text.slice(-1200)}`);
    }
    const url = new URL(launch);
    const auth = await fetch(url, { redirect: 'manual' });
    const setCookies = typeof auth.headers.getSetCookie === 'function'
      ? auth.headers.getSetCookie()
      : [auth.headers.get('set-cookie') || ''];
    const cookie = setCookies.map((value) => value.split(';')[0]).filter(Boolean).join('; ');
    assert.ok(cookie, 'official launch handshake returns a session cookie');
    const call = async (method, args = {}) => {
      const response = await fetch(url.origin + '/api/' + method, {
        method: 'POST',
        headers: { 'content-type': 'application/json', cookie },
        body: JSON.stringify({ type: 'client-request', rpcId: crypto.randomUUID(), method, payload: { args } }),
      });
      return response.json();
    };
    return { child, call };
  }

  async function stop(child) {
    child.kill('SIGTERM');
    await Promise.race([once(child, 'exit').catch(() => {}), new Promise((resolve) => setTimeout(resolve, 2000))]);
  }

  // Overlay case reproduces the build42 failure with real DSH settings.
  const overlayFixture = createFixture('overlay');
  const overlayDsh = await boot(overlayFixture);
  try {
    const rejected = await overlayDsh.call('settings/mutate', mutateArgs);
    assert.equal(rejected.result?.ok, false, 'overlay insert rejects settings/mutate');
    assert.match(rejected.result.error.message, /overridden by a home patch or command-line overlay/);
  } finally {
    await stop(overlayDsh.child);
  }

  // Profile patch case reproduces the fix: settings/mutate succeeds, persists
  // to the same patch, and subsequent seeding coexists with the config row.
  const profileFixture = createFixture('profile');
  const profileDsh = await boot(profileFixture);
  try {
    const saved = await profileDsh.call('settings/mutate', mutateArgs);
    assert.equal(saved.result?.ok, true, JSON.stringify(saved.result));
    assert.equal(saved.result.value.user.searxngApiKey, TEST_SEARXNG_URL);
    const described = await profileDsh.call('settings/describe');
    const namespace = described.result.value.namespaces.find((row) => row.ns === 'web-search-free');
    assert.ok(namespace, 'settings/describe includes web-search-free');
    assert.equal(namespace.user.searxngApiKey, TEST_SEARXNG_URL);
    assert.ok(namespace.revision >= 1);
    const afterSave = fs.readFileSync(profileFixture.patchPath, 'utf8');
    assert.equal(insertRows(parsePatch(afterSave)).length, 1);
    assert.ok(overrideRows(parsePatch(afterSave)).some((row) => row.get('id') === 'web-search-free'));
    assert.match(afterSave, /searxngApiKey:/);
    const reseed = ensureWebSearchFreeProfilePatch(profileFixture.home);
    assert.equal(reseed.changed, false, 'reseeding after settings save is a no-op');
    assert.equal(fs.readFileSync(profileFixture.patchPath, 'utf8'), afterSave);
  } finally {
    await stop(profileDsh.child);
  }
}
