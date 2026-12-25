// Offline regression for the App's third-party plugin resolve hooks in main.mjs.
// Run: node nodejs-project/tests/web-search-free-hook.test.mjs
// Uses only Node built-ins and copies the installed desktop plugin package into
// a temporary project tree; no real keys, URLs, or network calls.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { registerHooks } from 'node:module';

const here = path.dirname(fileURLToPath(import.meta.url));
const mainSource = fs.readFileSync(path.join(here, '..', 'main.mjs'), 'utf8');
const desktopPlugin = 'C:/Users/Administrator/.dsh/profiles/desktop/node_modules/dsh-web-search-free';
const tempRoot = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'hm-web-search-hook-')));

function extractHook(source) {
  const start = source.indexOf('registerHooks({');
  const end = source.indexOf('\n  load(url, context, nextLoad)', start);
  assert.ok(start >= 0 && end > start, 'main.mjs registerHooks block found');
  const snippet = source.slice(start, end);
  const last = snippet.lastIndexOf('  },');
  assert.ok(last > 0, 'registerHooks resolve method ends cleanly');
  return `${snippet.slice(0, last)}  },\n});`;
}

const tempNodeModules = path.join(tempRoot, 'node_modules');
fs.mkdirSync(path.join(tempNodeModules, '@xrn1997', 'dsh-session-delete', 'lib'), { recursive: true });
fs.mkdirSync(path.join(tempNodeModules, '@deepseek-ai', 'schemastery'), { recursive: true });
fs.writeFileSync(
  path.join(tempNodeModules, '@deepseek-ai', 'schemastery', 'package.json'),
  '{"name":"@deepseek-ai/schemastery","version":"3.20.1","type":"module","exports":{".":"./index.js"}}\n',
);
fs.writeFileSync(
  path.join(tempNodeModules, '@deepseek-ai', 'schemastery', 'index.js'),
  'const schema = (value) => ({ value, volatile() { return this; }, description() { return this; }, default() { return this; }, min() { return this; }, max() { return this; } });\n'
  + 'schema.string = () => schema("string");\n'
  + 'schema.boolean = () => schema("boolean");\n'
  + 'schema.natural = () => schema("natural");\n'
  + 'schema.array = () => schema("array");\n'
  + 'schema.union = () => schema("union");\n'
  + 'schema.object = (fields) => ({ fields, type: "object" });\n'
  + 'export default schema;\n',
);

const hasDesktopPlugin = fs.existsSync(path.join(desktopPlugin, 'dist', 'index.js'));
if (hasDesktopPlugin) {
  fs.cpSync(desktopPlugin, path.join(tempNodeModules, 'dsh-web-search-free'), { recursive: true });
}

const scriptDirectory = tempRoot;
const flockStandInURL = pathToFileURL(path.join(scriptDirectory, 'shims', 'flock-ios.mjs')).href;
const sharpStandInURL = pathToFileURL(path.join(scriptDirectory, 'shims', 'sharp-ios.mjs')).href;
const ripgrepStandInURL = pathToFileURL(path.join(scriptDirectory, 'shims', 'ripgrep-ios.mjs')).href;
const sessionDeleteRoot = path.join(scriptDirectory, 'node_modules', '@xrn1997', 'dsh-session-delete');
const sessionDeletePrefix = '@xrn1997/dsh-session-delete';
const sessionDeleteEntryURL = pathToFileURL(path.join(sessionDeleteRoot, 'lib', 'index.js')).href;
const webSearchFreeRoot = path.join(scriptDirectory, 'node_modules', 'dsh-web-search-free');
const webSearchFreePrefix = 'dsh-web-search-free';
const webSearchFreeEntryURL = pathToFileURL(path.join(webSearchFreeRoot, 'dist', 'index.js')).href;

const hookSource = extractHook(mainSource);
const makeHook = new Function(
  'fs', 'path', 'fileURLToPath', 'pathToFileURL', 'scriptDirectory',
  'flockStandInURL', 'sharpStandInURL', 'ripgrepStandInURL',
  'sessionDeleteRoot', 'sessionDeletePrefix', 'sessionDeleteEntryURL',
  'webSearchFreeRoot', 'webSearchFreePrefix', 'webSearchFreeEntryURL',
  `${hookSource.replace(/registerHooks\(\{/, 'return ({').replace(/\}\);$/, '});')}`,
);
const hook = makeHook(
  fs, path, fileURLToPath, pathToFileURL, scriptDirectory,
  flockStandInURL, sharpStandInURL, ripgrepStandInURL,
  sessionDeleteRoot, sessionDeletePrefix, sessionDeleteEntryURL,
  webSearchFreeRoot, webSearchFreePrefix, webSearchFreeEntryURL,
);
const resolve = hook.resolve;
const next = (specifier) => ({ shortCircuit: false, url: `next:${specifier}` });

assert.deepEqual(resolve('dsh-web-search-free', {}, (s) => { throw new Error(`unexpected nextResolve(${s})`); }), {
  shortCircuit: true, url: webSearchFreeEntryURL,
});
assert.deepEqual(resolve('dsh-web-search-free/dist/providers/searxng.js', {}, next), {
  shortCircuit: true,
  url: pathToFileURL(path.join(webSearchFreeRoot, 'dist', 'providers', 'searxng.js')).href,
});
assert.deepEqual(resolve('dsh-web-search-free/client', {}, next), {
  shortCircuit: true, url: pathToFileURL(path.join(webSearchFreeRoot, 'client')).href,
});
assert.deepEqual(resolve('dsh-web-search-free/../@xrn1997/dsh-session-delete/lib/index.js', {}, next), next('dsh-web-search-free/../@xrn1997/dsh-session-delete/lib/index.js'));
assert.deepEqual(resolve('dsh-web-search-freeEvil', {}, next), next('dsh-web-search-freeEvil'));
assert.deepEqual(resolve('@xrn1997/dsh-session-delete', {}, next), { shortCircuit: true, url: sessionDeleteEntryURL });
assert.deepEqual(resolve('@xrn1997/dsh-session-delete/lib/index.js', {}, next), { shortCircuit: true, url: sessionDeleteEntryURL });
assert.deepEqual(resolve('@deepseek-ai/node-addon-system/flock', {}, next), { shortCircuit: true, url: flockStandInURL });
assert.deepEqual(resolve('sharp', {}, next), { shortCircuit: true, url: sharpStandInURL });
assert.deepEqual(resolve('@vscode/ripgrep', {}, next), { shortCircuit: true, url: ripgrepStandInURL });
assert.deepEqual(resolve('@deepseek-ai/dsh', {}, next), next('@deepseek-ai/dsh'));

// Verify the exact hook can really load the plugin ESM graph and resolve its
// @deepseek-ai/schemastery dependency upward from the package file URL.
registerHooks(hook);
if (hasDesktopPlugin) {
  const mod = await import(webSearchFreeEntryURL);
  assert.equal(mod.name, 'web-search-free');
  assert.equal(mod.SETTINGS_NAMESPACE, 'web-search-free');
  assert.equal(typeof mod.apply, 'function');
  assert.equal(typeof mod.Config, 'object');
}

const overlay = fs.readFileSync(path.join(here, '..', 'patches', 'web-ios.yml'), 'utf8');
assert.match(overlay, /- id: web-search-free\s*\n\s*name: dsh-web-search-free/);
assert.equal((overlay.match(/id: web-search-free/g) ?? []).length, 1);
assert.doesNotMatch(overlay, /^- id: web\s*$/m);

process.stdout.write(`PASS: main.mjs resolve hook mapping, traversal guard, existing mappings, ${hasDesktopPlugin ? 'real ESM import' : 'structure only'}, overlay insert-only\n`);
fs.rmSync(tempRoot, { recursive: true, force: true });
