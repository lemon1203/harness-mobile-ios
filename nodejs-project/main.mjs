// Node entry for Harness Mobile on iOS.
//
// Runs the official DeepSeek Harness `web` profile (not the trimmed SDK
// profile) inside the app's Node runtime. The server binds loopback only and
// prints a launch URL carrying a one-time token. This file captures that URL,
// performs the official browser handshake, removes the retired agent2api route
// from older app settings, and publishes the launch URL for the Swift client
// (which talks to the official HTTP + WebSocket API directly).
import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import { registerHooks } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { isAttachmentLocalModuleURL, patchAttachmentLocalSource } from './patches/attachment-local-ios.mjs';
import { installSafeIntlSegmenter, shouldInstallSafeIntlSegmenter } from './patches/intl-segmenter-ios.mjs';
import { ensureWebSearchFreeProfilePatch } from './patches/ensure-web-search-free-profile-patch.mjs';
import { repairStaleContainerState } from './container-path-repair.mjs';

const scriptDirectory = path.dirname(fileURLToPath(import.meta.url));
const data = process.env.HARNESS_MOBILE_DATA;
if (!data) throw new Error('HARNESS_MOBILE_DATA is not set');

const dirs = {
  root: data,
  home: path.join(data, 'home'),
  dshHome: path.join(data, 'home', '.dsh'),
  tmp: path.join(data, 'tmp'),
  workspace: path.join(data, 'workspace'),
};
Object.values(dirs).forEach((directory) => fs.mkdirSync(directory, { recursive: true }));

const statusFile = path.join(data, 'node-host.json');
const listenerRecoveryFile = path.join(data, 'listener-recovery.request');
try { fs.rmSync(listenerRecoveryFile, { force: true }); } catch { /* ignore */ }
const logStream = fs.createWriteStream(path.join(data, 'engine.log'), { flags: 'a' });
const realStdout = process.stdout;
const originalStdoutWrite = realStdout.write.bind(realStdout);
const startedAt = Date.now();

function log(text) {
  const line = `[${new Date().toISOString()}] ${String(text).replace(/token=[^&\s]+/g, 'token=<redacted>')}\n`;
  try { logStream.write(line); } catch { /* ignore */ }
}

// Node builds with small-icu can lack a safe native Intl.Segmenter on iOS
// NodeMobile; it may segfault inside V8/ICU while the official DeepSeek model
// listing measures badge text. Use the build capability check
// (process.config.variables.icu_small === true, as in Fish Pocket), not a
// platform string: only actual small-icu builds get the pure-JS fallback;
// full-ICU builds keep native. Install before any DSH module is imported.
if (shouldInstallSafeIntlSegmenter(process)) {
  installSafeIntlSegmenter(Intl);
  log('intl segmenter small-icu fallback installed');
}

function publish(state, extra = {}) {
  const status = {
    state,
    node: process.version,
    v8: process.versions.v8,
    platform: process.platform,
    arch: process.arch,
    pid: process.pid,
    uptime: Number(((Date.now() - startedAt) / 1000).toFixed(3)),
    ...extra,
  };
  try {
    fs.writeFileSync(`${statusFile}.tmp`, JSON.stringify(status));
    fs.renameSync(`${statusFile}.tmp`, statusFile);
  } catch (error) {
    log('failed to publish status: ' + (error?.stack || error));
  }
}

process.on('uncaughtException', (error) => {
  log('uncaught exception: ' + (error?.stack || error));
  publish('failed', { error: String(error?.message || error) });
});
process.on('unhandledRejection', (error) => {
  log('unhandled rejection: ' + (error?.stack || error));
});

// The app bundle cannot load the native POSIX flock addon. Inside the app only
// this Node process accesses the session store, so resolve DSH's flock import
// to our in-process stand-in before the engine loads its persistence plugins.
const flockStandInURL = new URL('./shims/flock-ios.mjs', import.meta.url).href;
const sharpStandInURL = new URL('./shims/sharp-ios.mjs', import.meta.url).href;
// @vscode/ripgrep ships native binaries only for desktop platforms. The official
// glob/grep tools only need its `rgPath`; point it at our in-process read-only
// search executable handled by ios-subprocess.mjs (see patches/plugins/ios-runtime/rg-tools.mjs).
const ripgrepStandInURL = new URL('./shims/ripgrep-ios.mjs', import.meta.url).href;
// DSH's loader (with --expose-internals) resolves plugin package names from the
// generated profile baseUrl, not from this bundle's node_modules. Official
// @deepseek-ai plugins are resolved by the loader's own layout; third-party
// plugins installed in nodejs-project/node_modules need an explicit mapping.
const sessionDeleteRoot = path.join(scriptDirectory, 'node_modules', '@xrn1997', 'dsh-session-delete');
const sessionDeletePrefix = '@xrn1997/dsh-session-delete';
const sessionDeleteEntryURL = pathToFileURL(path.join(sessionDeleteRoot, 'lib', 'index.js')).href;
// App-bundled third-party host plugin for optional web search/fetch. Only the
// host entry (dist/index.js) is used; the React browser client is not loaded
// on iOS. Its relative imports stay under the package directory, and its
// @deepseek-ai/schemastery dependency resolves upward from the package's real
// file URL to nodejs-project/node_modules.
const webSearchFreeRoot = path.join(scriptDirectory, 'node_modules', 'dsh-web-search-free');
const webSearchFreePrefix = 'dsh-web-search-free';
const webSearchFreeEntryURL = pathToFileURL(path.join(webSearchFreeRoot, 'dist', 'index.js')).href;
registerHooks({
  resolve(specifier, context, nextResolve) {
    if (specifier === '@deepseek-ai/node-addon-system/flock') {
      return { shortCircuit: true, url: flockStandInURL };
    }
    if (specifier === 'sharp') {
      return { shortCircuit: true, url: sharpStandInURL };
    }
    if (specifier === '@vscode/ripgrep') {
      return { shortCircuit: true, url: ripgrepStandInURL };
    }
    if (specifier === sessionDeletePrefix) {
      return { shortCircuit: true, url: sessionDeleteEntryURL };
    }
    if (specifier.startsWith(sessionDeletePrefix + '/')) {
      return {
        shortCircuit: true,
        url: pathToFileURL(path.join(sessionDeleteRoot, specifier.slice(sessionDeletePrefix.length + 1))).href,
      };
    }
    if (specifier === webSearchFreePrefix) {
      return { shortCircuit: true, url: webSearchFreeEntryURL };
    }
    if (specifier.startsWith(webSearchFreePrefix + '/')) {
      const subpath = specifier.slice(webSearchFreePrefix.length + 1);
      const resolved = path.resolve(webSearchFreeRoot, subpath);
      if (resolved !== webSearchFreeRoot && !resolved.startsWith(webSearchFreeRoot + path.sep)) {
        return nextResolve(specifier, context);
      }
      return { shortCircuit: true, url: pathToFileURL(resolved).href };
    }
    return nextResolve(specifier, context);
  },
  load(url, context, nextLoad) {
    const loaded = nextLoad(url, context);
    if (!isAttachmentLocalModuleURL(url) || loaded.source == null) return loaded;
    const patched = patchAttachmentLocalSource(loaded.source);
    if (patched === null) {
      log('attachment-local iOS durability patch marker not found; check @deepseek-ai/dsh-attachment-local version');
      return loaded;
    }
    if (typeof loaded.source === 'string' && patched === loaded.source) return loaded;
    log('attachment-local iOS durability patch applied (directory fsync skipped for sandboxed ancestors)');
    return { ...loaded, source: patched };
  },
});

// ---- official web server capture / configuration --------------------------

let configured = false;
let stdoutTail = '';
let cookieHeader = '';
let origin = '';
let watchdog = null;
let boundPort = 0;

async function officialCall(method, args = {}) {
  const rpcId = crypto.randomUUID();
  const response = await fetch(origin + '/api/' + method, {
    method: 'POST',
    headers: { 'content-type': 'application/json', cookie: cookieHeader },
    body: JSON.stringify({ type: 'client-request', rpcId, method, payload: { args } }),
  });
  const text = await response.text();
  let body = null;
  try { body = JSON.parse(text); } catch { body = text.slice(0, 300); }
  if (!response.ok || body?.result?.ok !== true) {
    const detail = body?.result?.error?.message || body?.error?.message || JSON.stringify(body).slice(0, 300);
    throw new Error(`${method} failed: ${detail}`);
  }
  return body.result.value;
}

/**
 * Remove only the retired app-seeded route from the user settings layer.
 * Other custom providers stay untouched, and an absent route causes no write.
 */
async function removeLegacyAgent2Api() {
  const described = await officialCall('settings/describe', {});
  const namespaces = Array.isArray(described?.namespaces) ? described.namespaces : [];
  const llm = namespaces.find((entry) => entry?.ns === 'llm-pi-ai');
  const user = llm?.user;
  if (user === undefined) return;
  if (user === null || typeof user !== 'object' || Array.isArray(user)) {
    log('legacy agent2api cleanup skipped: unexpected llm-pi-ai user settings');
    return;
  }
  const providers = user.providers;
  if (providers === undefined) return;
  if (providers === null || typeof providers !== 'object' || Array.isArray(providers)) {
    log('legacy agent2api cleanup skipped: unexpected llm-pi-ai providers');
    return;
  }
  if (!Object.hasOwn(providers, 'agent2api')) return;
  const args = {
    ns: 'llm-pi-ai',
    ops: [{ op: 'unset', path: ['providers', 'agent2api'] }],
  };
  if (typeof llm?.revision === 'number') args.expectedRevision = llm.revision;
  await officialCall('settings/mutate', args);
  log('legacy agent2api route removed; other custom providers preserved');
}

function catalogDefault(catalog) {
  const groups = Array.isArray(catalog?.groups) ? catalog.groups : [];
  let provider = typeof catalog?.default?.provider === 'string' ? catalog.default.provider : '';
  let model = typeof catalog?.default?.model === 'string' ? catalog.default.model : '';
  if (!provider || !model) {
    for (const group of groups) {
      if (!Array.isArray(group?.models) || group.models.length === 0) continue;
      provider ||= typeof group.id === 'string' ? group.id : '';
      model ||= typeof group.models[0]?.id === 'string' ? group.models[0].id : '';
      break;
    }
  }
  return { provider, model, groupCount: groups.length };
}

function installListenerWatch() {
  if (!boundPort) return;
  // iOS may reclaim the listening socket during suspension. The official server
  // object is owned by the engine, so we cannot close/relisten it from here;
  // this probe only detects and reports the condition until a web-profile
  // recovery plugin is added. (Documented in HANDOFF.md.)
  setInterval(() => {
    if (!fs.existsSync(listenerRecoveryFile)) return;
    try { fs.rmSync(listenerRecoveryFile, { force: true }); } catch { /* ignore */ }
    const probe = net.connect({ host: '127.0.0.1', port: boundPort });
    probe.setTimeout(2000, () => probe.destroy());
    probe.once('connect', () => { probe.destroy(); log('loopback listener probe ok'); });
    probe.once('error', (error) => log('loopback listener probe error: ' + (error?.code || error)));
  }, 500);
}

async function onLaunchURL(launchURL) {
  if (configured) return;
  configured = true;
  try {
    const launch = new URL(launchURL);
    origin = launch.origin;
    boundPort = Number(launch.port);
    const auth = await fetch(launch, { redirect: 'manual' });
    const setCookies = typeof auth.headers.getSetCookie === 'function'
      ? auth.headers.getSetCookie()
      : [auth.headers.get('set-cookie') || ''];
    cookieHeader = setCookies.map((value) => value.split(';')[0]).filter(Boolean).join('; ');
    if (!cookieHeader) throw new Error(`launch handshake returned HTTP ${auth.status} without cookie`);
    try {
      await removeLegacyAgent2Api();
    } catch (error) {
      // Cleanup is best-effort: a transient settings conflict must not block startup.
      log('legacy agent2api cleanup failed: ' + String(error?.message || error));
    }
    const catalog = await officialCall('models/catalog', {});
    const active = catalogDefault(catalog);
    log(`official catalog ready; groups=${active.groupCount}`);
    publish('running', {
      url: origin,
      launchUrl: launchURL,
      engine: { state: 'ready', profile: 'web', provider: active.provider, model: active.model, error: null },
    });
    log(`official web engine ready at ${origin}`);
  } catch (error) {
    log('web engine configuration failed: ' + (error?.stack || error));
    publish('failed', { error: String(error?.message || error) });
  }
}

// Tee stdout into engine.log (redacted) and capture the official launch URL.
process.stdout.write = function patchedWrite(chunk, encoding, callback) {
  let text;
  try {
    text = typeof chunk === 'string' ? chunk : Buffer.from(chunk).toString('utf8');
  } catch {
    text = '';
  }
  if (text) {
    try { logStream.write(text.replace(/token=[^&\s]+/g, 'token=<redacted>')); } catch { /* ignore */ }
    stdoutTail += text;
    if (stdoutTail.length > 8192) stdoutTail = stdoutTail.slice(-4096);
    const match = stdoutTail.match(/dsh web:\s+(http:\/\/\S+)/);
    if (match) {
      stdoutTail = '';
      void onLaunchURL(match[1]);
    }
  }
  return originalStdoutWrite(chunk, encoding, callback);
};

const originalStderrWrite = process.stderr.write.bind(process.stderr);
process.stderr.write = function patchedStderr(chunk, encoding, callback) {
  try {
    const text = typeof chunk === 'string' ? chunk : Buffer.from(chunk).toString('utf8');
    logStream.write(text.replace(/token=[^&\s]+/g, 'token=<redacted>'));
  } catch { /* ignore */ }
  return originalStderrWrite(chunk, encoding, callback);
};

// ---- boot official dsh web profile ----------------------------------------

async function main() {
  // A reinstall / re-sign gives the app a new data-container UUID, while DSH
  // still has the old container's absolute paths persisted (workspace.json,
  // projection caches, session project directories). Repair that before the
  // engine opens its storages; otherwise session/create tries to mkdir the
  // stale path and fails with EPERM. Best-effort: never block startup.
  try {
    const repair = repairStaleContainerState({ dataRoot: dirs.root, dshHome: dirs.dshHome, log });
    if (repair.skipped) log(`container-repair: skipped (${repair.reason || 'not applicable'})`);
    else if (repair.error) log(`container-repair: completed with errors: ${repair.error}`);
    else if (repair.changed) {
      log(`container-repair: applied; workspaces kept=${repair.workspaces.kept.length} remapped=${repair.workspaces.remapped.length} dropped=${repair.workspaces.dropped.length} projcache=${repair.projcacheQuarantined.length} sessionDirs=${repair.sessionDirsQuarantined.length}`);
    } else log('container-repair: nothing to repair');
  } catch (error) {
    log('container-repair: failed, continuing startup: ' + (error?.stack || error));
  }
  const modulesRoot = process.env.HARNESS_MOBILE_ENGINE_ROOT || path.join(scriptDirectory, 'node_modules');
  const dshBin = path.join(modulesRoot, '@deepseek-ai', 'dsh', 'lib', 'bin.js');
  if (!fs.existsSync(dshBin)) throw new Error(`DSH entry not found: ${dshBin}`);
  process.env.DSH_HOME = dirs.dshHome;
  process.env.HOME = dirs.home;
  process.env.TMPDIR = dirs.tmp;
  process.env.DSH_TELEMETRY_DISABLED = '1';
  if (!process.env.DSH_CONTEXT_WINDOW) process.env.DSH_CONTEXT_WINDOW = '128000';
  // `web-search-free` is declared in the web profile's own cordis.patch.yml
  // instead of the --patch overlay below: DSH config-editor only allows
  // settings/mutate on entries declared inside the profile patch prefix.
  ensureWebSearchFreeProfilePatch(dirs.dshHome, { log });
  process.chdir(dirs.workspace);
  const overlay = path.join(scriptDirectory, 'patches', 'web-ios.yml');
  process.argv = [process.execPath, dshBin, '--profile', 'web', '--patch', overlay, '--no-open', '--host', '127.0.0.1', '--port', '0'];
  publish('starting', { engine: { state: 'starting', profile: 'web' } });
  const { runCli } = await import(pathToFileURL(dshBin).href);
  await runCli();
}

process.nextTick(() => {
  main().catch((error) => {
    log('web engine failed: ' + (error?.stack || error));
    publish('failed', { error: String(error?.message || error) });
  });
});

void watchdog;
