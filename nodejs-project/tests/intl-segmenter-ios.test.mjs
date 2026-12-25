// Pure-JavaScript Intl.Segmenter fallback regression tests.
// Run: node nodejs-project/tests/intl-segmenter-ios.test.mjs
// Uses only Node built-ins and never calls the native Segmenter.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { Worker } from 'node:worker_threads';
import { SafeSegmenter, installSafeIntlSegmenter, shouldInstallSafeIntlSegmenter } from '../patches/intl-segmenter-ios.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const temporaryRoot = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'harness-mobile-intl-')));
const tests = [];
function check(name, body) { tests.push({ name, body }); }

function values(segments) {
  return Array.from(segments, ({ segment, index, input }) => {
    assert.equal(typeof input, 'string');
    assert.equal(input.slice(index, index + segment.length), segment);
    return [segment, index];
  });
}

function verifyCoverage(items, input) {
  let offset = 0;
  for (const item of items) {
    assert.equal(item.index, offset);
    assert.equal(item.input, input);
    assert.equal(input.slice(item.index, item.index + item.segment.length), item.segment);
    offset += item.segment.length;
  }
  assert.equal(offset, input.length);
}

check('isolated install replaces only target Segmenter without reading native constructor', () => {
  const originalGlobal = Intl.Segmenter;
  let touched = 0;
  const target = {};
  Object.defineProperty(target, 'Segmenter', {
    configurable: true,
    enumerable: true,
    get() { touched += 1; throw new Error('native Segmenter getter was touched'); },
    set() { touched += 1; throw new Error('native Segmenter setter was touched'); },
  });
  assert.equal(installSafeIntlSegmenter(target), true);
  assert.equal(touched, 0);
  const descriptor = Object.getOwnPropertyDescriptor(target, 'Segmenter');
  assert.equal(descriptor.value, SafeSegmenter);
  assert.equal(descriptor.writable, true);
  assert.equal(descriptor.configurable, true);
  assert.equal(descriptor.enumerable, false);
  assert.equal(installSafeIntlSegmenter(target), true);
  assert.equal(touched, 0);
  assert.equal(Intl.Segmenter, originalGlobal);
  assert.throws(() => installSafeIntlSegmenter(null), TypeError);
  assert.throws(() => installSafeIntlSegmenter('not-an-object'), TypeError);
});

check('small-icu detection is strict, boolean-only and independent of platform', () => {
  const runtime = (platform, variables) => ({ platform, config: { variables } });
  assert.equal(shouldInstallSafeIntlSegmenter(runtime('linux', { icu_small: true })), true);
  assert.equal(shouldInstallSafeIntlSegmenter(runtime('win32', { icu_small: true })), true);
  assert.equal(shouldInstallSafeIntlSegmenter(runtime('ios', { icu_small: false })), false);
  assert.equal(shouldInstallSafeIntlSegmenter(runtime('win32', { icu_small: false })), false);
  assert.equal(shouldInstallSafeIntlSegmenter(runtime('ios', {})), false);
  assert.equal(shouldInstallSafeIntlSegmenter(runtime('ios', { icu_small: 1 })), false);
  assert.equal(shouldInstallSafeIntlSegmenter(runtime('ios', { icu_small: 'true' })), false);
  assert.equal(shouldInstallSafeIntlSegmenter(runtime('ios', { icu_small: null })), false);
  assert.equal(shouldInstallSafeIntlSegmenter({ platform: 'ios', config: { variables: null } }), false);
  assert.equal(shouldInstallSafeIntlSegmenter({ platform: 'ios', config: {} }), false);
  assert.equal(shouldInstallSafeIntlSegmenter({ platform: 'ios' }), false);
  assert.equal(shouldInstallSafeIntlSegmenter({}), false);
  assert.equal(shouldInstallSafeIntlSegmenter(null), false);
});

check('constructor options and resolvedOptions are compatible', () => {
  const plain = new SafeSegmenter();
  assert.deepEqual(plain.resolvedOptions(), { locale: 'en-US', granularity: 'grapheme' });
  const options = plain.resolvedOptions();
  options.granularity = 'changed';
  assert.equal(plain.resolvedOptions().granularity, 'grapheme');

  const word = new SafeSegmenter(['zh-CN', 'en'], { granularity: 'word' });
  assert.deepEqual(word.resolvedOptions(), { locale: 'zh-CN', granularity: 'word' });
  assert.deepEqual(new SafeSegmenter(undefined, { granularity: 'sentence' }).resolvedOptions(), { locale: 'en-US', granularity: 'sentence' });
  assert.equal(Object.prototype.toString.call(word), '[object Intl.Segmenter]');
  assert.throws(() => new SafeSegmenter(undefined, { granularity: 'line' }), RangeError);
  assert.throws(() => new SafeSegmenter(undefined, null), TypeError);
  assert.throws(() => new SafeSegmenter(undefined, 'word'), TypeError);
});

check('grapheme segmentation covers CJK/Latin, surrogates, marks, VS, emoji, ZWJ, flags, keycaps, tags and CRLF', () => {
  const segmenter = new SafeSegmenter(undefined, { granularity: 'grapheme' });
  const cases = [
    ['Hi!', [['H', 0], ['i', 1], ['!', 2]]],
    ['你好，世界', [['你', 0], ['好', 1], ['，', 2], ['世', 3], ['界', 4]]],
    ['a😀b', [['a', 0], ['😀', 1], ['b', 3]]],
    ['e\u0301', [['e\u0301', 0]]],
    ['a\u0301\u0327b', [['a\u0301\u0327', 0], ['b', 3]]],
    ['\u2764\uFE0F', [['\u2764\uFE0F', 0]]],
    ['👍🏽', [['👍🏽', 0]]],
    ['👩‍👩‍👧‍👦', [['👩‍👩‍👧‍👦', 0]]],
    ['👩‍💻', [['👩‍💻', 0]]],
    ['\u2764\uFE0F\u200D🔥', [['\u2764\uFE0F\u200D🔥', 0]]],
    ['🇨🇳🇺🇸', [['🇨🇳', 0], ['🇺🇸', 4]]],
    ['🇨🇳🇺🇸🇯', [['🇨🇳', 0], ['🇺🇸', 4], ['🇯', 8]]],
    ['a\r\nb\rc\nd', [['a', 0], ['\r\n', 1], ['b', 3], ['\r', 4], ['c', 5], ['\n', 6], ['d', 7]]],
    ['1\uFE0F\u20E3', [['1\uFE0F\u20E3', 0]]],
    ['🏴󠁧󠁢󠁥󠁮󠁧󠁿', [['🏴󠁧󠁢󠁥󠁮󠁧󠁿', 0]]],
    ['e\u0301😀中文', [['e\u0301', 0], ['😀', 2], ['中', 4], ['文', 5]]],
    ['\n\u0301x', [['\n', 0], ['\u0301', 1], ['x', 2]]],
  ];
  for (const [input, expected] of cases) {
    const first = values(segmenter.segment(input));
    assert.deepEqual(first, expected, JSON.stringify(input));
    assert.equal(first.map(([segment]) => segment).join(''), input);
  }
  assert.deepEqual(values(segmenter.segment('')), []);
});

check('segments are repeatable, keep UTF-16 indices and support containing()', () => {
  const segmenter = new SafeSegmenter('en', { granularity: 'grapheme' });
  const input = 'e\u0301😀中文';
  const segments = segmenter.segment(input);
  const expected = [['e\u0301', 0], ['😀', 2], ['中', 4], ['文', 5]];
  assert.deepEqual(values(segments), expected);
  assert.deepEqual(values(segments), expected);
  const iteratorA = segments[Symbol.iterator]();
  const iteratorB = segments[Symbol.iterator]();
  assert.notEqual(iteratorA, iteratorB);
  assert.deepEqual(Array.from(iteratorA, (item) => [item.segment, item.index]), expected);
  assert.deepEqual(Array.from(iteratorB, (item) => [item.segment, item.index]), expected);
  assert.equal(segments.containing(0).segment, 'e\u0301');
  assert.equal(segments.containing(1).segment, 'e\u0301');
  assert.equal(segments.containing(2).segment, '😀');
  assert.equal(segments.containing(3).segment, '😀');
  assert.equal(segments.containing(4).segment, '中');
  assert.equal(segments.containing(99), undefined);
  assert.deepEqual(values(segmenter.segment('')), []);
  assert.deepEqual(values(segmenter.segment(123)), [['1', 0], ['2', 1], ['3', 2]]);
});

check('DSH badge-length pattern counts graphemes sensibly for the <=12 check', () => {
  const segmenter = new SafeSegmenter(undefined, { granularity: 'grapheme' });
  const badgeLength = (text) => Array.from(segmenter.segment(text)).length;
  const cases = [
    ['DeepSeek', 8],
    ['DeepSeek V4', 11],
    ['DeepSeek V4.1', 13],
    ['深度求索', 4],
    ['DeepSeek 🇨🇳', 10],
    ['e\u0301', 1],
    ['👩‍👩‍👧‍👦', 1],
    ['👍🏽', 1],
    ['1️⃣', 1],
    ['👩‍💻🇨🇳e\u0301', 3],
  ];
  for (const [text, expected] of cases) assert.equal(badgeLength(text), expected, JSON.stringify(text));
  assert.ok(badgeLength('DeepSeek V4') <= 12);
  assert.ok(badgeLength('DeepSeek V4.1') > 12);
});

check('word granularity is a simple repeatable approximation with isWordLike', () => {
  const segmenter = new SafeSegmenter('en', { granularity: 'word' });
  const input = 'Hello, world! 你好 2026';
  const first = Array.from(segmenter.segment(input));
  verifyCoverage(first, input);
  assert.deepEqual(first.map(({ segment, index, isWordLike }) => [segment, index, isWordLike]), [
    ['Hello', 0, true], [',', 5, false], [' ', 6, false], ['world', 7, true], ['!', 12, false],
    [' ', 13, false], ['你好', 14, true], [' ', 16, false], ['2026', 17, true],
  ]);
  assert.ok(first.every((item) => typeof item.isWordLike === 'boolean'));
  assert.deepEqual(Array.from(segmenter.segment(input)), first);
  const segments = segmenter.segment(input);
  assert.equal(segments.containing(8).segment, 'world');
  assert.equal(segments.containing(6).isWordLike, false);

  const accents = 'cafe\u0301 na\u00EFve 😀👍🏽';
  const accentedItems = Array.from(segmenter.segment(accents));
  verifyCoverage(accentedItems, accents);
  assert.deepEqual(accentedItems.map(({ segment, isWordLike }) => [segment, isWordLike]), [
    ['cafe\u0301', true], [' ', false], ['na\u00EFve', true], [' ', false], ['😀', false], ['👍🏽', false],
  ]);
  assert.deepEqual(Array.from(segmenter.segment('')), []);
});

check('sentence granularity is a simple repeatable approximation', () => {
  const segmenter = new SafeSegmenter('en', { granularity: 'sentence' });
  const input = 'Hello world. Next! 你好。再见';
  const items = Array.from(segmenter.segment(input));
  verifyCoverage(items, input);
  assert.deepEqual(items.map(({ segment, index }) => [segment, index]), [
    ['Hello world. ', 0], ['Next! ', 13], ['你好。', 19], ['再见', 22],
  ]);
  assert.deepEqual(Array.from(segmenter.segment(input)), items);
  assert.equal(segmenter.segment(input).containing(14).segment, 'Next! ');
  const quoted = 'He said "Hi." Next... ok';
  const quotedItems = Array.from(segmenter.segment(quoted));
  verifyCoverage(quotedItems, quoted);
  assert.deepEqual(quotedItems.map(({ segment }) => segment), ['He said "Hi." ', 'Next... ', 'ok']);
  assert.deepEqual(Array.from(segmenter.segment('')), []);
});

check('long inputs stay iterative and linear enough for badges and normal scripts', () => {
  const grapheme = new SafeSegmenter(undefined, { granularity: 'grapheme' });
  const cases = [
    ['e\u0301'.repeat(20000), 20000],
    ['👩‍👧‍👦'.repeat(5000), 5000],
    ['🇨🇳'.repeat(5000), 5000],
    ['ab'.repeat(30000), 60000],
  ];
  for (const [input, expectedCount] of cases) {
    const segments = grapheme.segment(input);
    let count = 0;
    let offset = 0;
    let previousWasExpected = true;
    for (const item of segments) {
      if (item.index !== offset || item.segment.length === 0) previousWasExpected = false;
      offset += item.segment.length;
      count += 1;
    }
    assert.equal(previousWasExpected, true);
    assert.equal(count, expectedCount);
    assert.equal(offset, input.length);
  }

  const wordInput = 'word '.repeat(5000);
  const wordItems = Array.from(new SafeSegmenter(undefined, { granularity: 'word' }).segment(wordInput));
  assert.equal(wordItems.length, 10000);
  verifyCoverage(wordItems, wordInput);
  assert.equal(wordItems[0].isWordLike, true);
  assert.equal(wordItems[1].isWordLike, false);

  const sentenceInput = 'Hi. '.repeat(3000);
  const sentenceItems = Array.from(new SafeSegmenter(undefined, { granularity: 'sentence' }).segment(sentenceInput));
  assert.equal(sentenceItems.length, 3000);
  verifyCoverage(sentenceItems, sentenceInput);
});

check('actual main.mjs installs only for simulated small-icu and does so before dynamic DSH import', async () => {
  const mainSource = fs.readFileSync(path.join(here, '..', 'main.mjs'), 'utf8');
  const importIndex = mainSource.indexOf("import { installSafeIntlSegmenter, shouldInstallSafeIntlSegmenter } from './patches/intl-segmenter-ios.mjs';");
  const guardIndex = mainSource.indexOf('if (shouldInstallSafeIntlSegmenter(process)) {');
  const callIndex = mainSource.indexOf('installSafeIntlSegmenter(Intl);');
  const logIndex = mainSource.indexOf("log('intl segmenter small-icu fallback installed');");
  const dshImportIndex = mainSource.indexOf('await import(pathToFileURL(dshBin).href)');
  assert.ok(importIndex >= 0, 'main imports the fallback and build predicate');
  assert.ok(guardIndex >= 0 && callIndex > guardIndex, 'install is guarded by the small-icu predicate');
  assert.ok(callIndex < logIndex, 'small-icu log follows install');
  assert.ok(logIndex < dshImportIndex, 'install/log precedes the dynamic DSH import');
  assert.equal((mainSource.slice(0, dshImportIndex).match(/installSafeIntlSegmenter\(Intl\)/g) ?? []).length, 1);
  assert.doesNotMatch(mainSource, /process\.platform\s*===?\s*['"]ios['"]/);
  const fallbackSource = fs.readFileSync(path.join(here, '..', 'patches', 'intl-segmenter-ios.mjs'), 'utf8');
  assert.doesNotMatch(fallbackSource, /new\s+(?:globalThis\.)?Intl\s*\.\s*Segmenter\b/);
  assert.match(fallbackSource, /runtime\?\.config\?\.variables\?\.icu_small === true/);

  const fakeDshRoot = path.join(temporaryRoot, 'fake-engine', '@deepseek-ai', 'dsh');
  fs.mkdirSync(path.join(fakeDshRoot, 'lib'), { recursive: true });
  fs.writeFileSync(path.join(fakeDshRoot, 'package.json'), '{"type":"module"}\n');
  fs.writeFileSync(path.join(fakeDshRoot, 'lib', 'bin.js'), [
    'export async function runCli() {',
    "  throw new Error('fake-dsh-observed:' + Intl.Segmenter.name);",
    '}',
    '',
  ].join('\n'));
  const mainUrl = pathToFileURL(path.join(here, '..', 'main.mjs')).href;
  const workerSource = [
    "const { parentPort, workerData } = require('node:worker_threads');",
    "if (workerData.platform) Object.defineProperty(process, 'platform', { value: workerData.platform, configurable: true });",
    'const originalConfig = process.config || {};',
    "const originalVariables = originalConfig.variables && typeof originalConfig.variables === 'object' ? originalConfig.variables : {};",
    'const variables = { ...originalVariables };',
    "if (workerData.icuMode === 'true') variables.icu_small = true;",
    "else if (workerData.icuMode === 'false') variables.icu_small = false;",
    'else delete variables.icu_small;',
    "Object.defineProperty(process, 'config', { value: { ...originalConfig, variables }, writable: false, enumerable: true, configurable: true });",
    'const nativeBefore = Intl.Segmenter;',
    'process.env.HARNESS_MOBILE_DATA = workerData.dataRoot;',
    'process.env.HARNESS_MOBILE_ENGINE_ROOT = workerData.engineRoot;',
    'try { process.chdir = () => {}; } catch { /* the isolated harness worker cannot chdir */ }',
    'import(workerData.mainUrl).then(() => {',
    "  const descriptor = Object.getOwnPropertyDescriptor(Intl, 'Segmenter');",
    "  const safe = Intl.Segmenter?.name === 'SafeSegmenter';",
    '  let count = null;',
    "  if (safe) count = Array.from(new Intl.Segmenter(undefined, { granularity: 'grapheme' }).segment('e\\u0301x')).length;",
    "  const injected = Object.prototype.hasOwnProperty.call(process.config.variables, 'icu_small') ? process.config.variables.icu_small : 'missing';",
    "  parentPort.postMessage({ safe, sameNative: Intl.Segmenter === nativeBefore, injected, name: Intl.Segmenter?.name ?? null, count, writable: descriptor?.writable === true, configurable: descriptor?.configurable === true, enumerable: descriptor?.enumerable === true, valueType: typeof descriptor?.value });",
    '}, (error) => parentPort.postMessage({ error: String(error?.stack ?? error) }));',
  ].join('\n');

  async function runMain(icuMode, platform) {
    const dataRoot = path.join(temporaryRoot, `data-${icuMode}-${platform ?? 'actual'}`);
    const workerResult = await new Promise((resolve, reject) => {
      const worker = new Worker(workerSource, {
        eval: true,
        execArgv: [],
        trackUnmanagedFds: false,
        workerData: { dataRoot, engineRoot: path.join(temporaryRoot, 'fake-engine'), mainUrl, icuMode, platform },
      });
      let outcome = null;
      let timer = null;
      const finish = (value) => {
        if (timer !== null) clearTimeout(timer);
        resolve(value);
      };
      worker.on('message', (message) => { outcome = message; });
      worker.on('error', (error) => { if (timer !== null) clearTimeout(timer); reject(error); });
      worker.on('exit', (code) => finish({ outcome, code }));
      timer = setTimeout(() => {
        void worker.terminate();
        reject(new Error('isolated main.mjs startup check timed out'));
      }, 8000);
    });
    assert.equal(workerResult.code, 0);
    assert.equal(workerResult.outcome?.error, undefined);
    return { outcome: workerResult.outcome, log: fs.readFileSync(path.join(dataRoot, 'engine.log'), 'utf8') };
  }

  // Simulated small-icu build, even on the host's normal win32 platform.
  const small = await runMain('true');
  assert.deepEqual(small.outcome, {
    safe: true, sameNative: false, injected: true, name: 'SafeSegmenter', count: 2,
    writable: true, configurable: true, enumerable: false, valueType: 'function',
  });
  const smallLines = small.log.split('\n').filter(Boolean);
  assert.match(smallLines[0], /\] intl segmenter small-icu fallback installed$/);
  assert.match(small.log, /fake-dsh-observed:SafeSegmenter/);
  assert.doesNotMatch(small.log, /DataCloneError/);

  // Full-ICU reports icu_small=false. Even an iOS-looking platform string
  // must leave the native constructor in place.
  for (const [mode, injected] of [['false', false], ['missing', 'missing']]) {
    const full = await runMain(mode, 'ios');
    assert.equal(full.outcome.safe, false);
    assert.equal(full.outcome.sameNative, true);
    assert.equal(full.outcome.injected, injected);
    assert.notEqual(full.outcome.name, 'SafeSegmenter');
    assert.equal(full.outcome.count, null);
    assert.equal(full.outcome.valueType, 'function');
    assert.match(full.log, /fake-dsh-observed:/);
    assert.doesNotMatch(full.log, /intl segmenter small-icu fallback installed/);
    assert.doesNotMatch(full.log, /fake-dsh-observed:SafeSegmenter/);
  }
});

let failedCount = 0;
try {
  for (const test of tests) {
    try {
      await test.body();
      process.stdout.write(`PASS ${test.name}\n`);
    } catch (error) {
      failedCount += 1;
      process.stderr.write(`FAIL ${test.name}\n${error?.stack ?? error}\n`);
    }
  }
} finally {
  fs.rmSync(temporaryRoot, { recursive: true, force: true });
}
process.stdout.write(`\n${tests.length - failedCount}/${tests.length} test groups passed\n`);
if (failedCount > 0) process.exitCode = 1;
