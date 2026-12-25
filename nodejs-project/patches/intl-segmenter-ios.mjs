// Pure-JavaScript Intl.Segmenter fallback for small-icu Node builds (such as
// the iOS NodeMobile runtime).
//
// The native Intl.Segmenter on small-icu iOS can crash inside V8/ICU (for
// example while the official DeepSeek model listing measures badge text).
// This module never reads or calls the native Segmenter. It provides the
// small, synchronous part of the API DSH needs, with a linear grapheme scan
// and simple word/sentence approximations. The implementation is our own;
// only the build-capability check follows Fish Pocket's detection approach.

const markPattern = /^\p{M}$/u;
const pictographicPattern = /^\p{Extended_Pictographic}$/u;
const wordCodePointPattern = /^[\p{L}\p{N}]$/u;
const whitespaceCodePointPattern = /^\s$/u;
const codePointInfoCache = new Map();

function codePointInfo(codePoint) {
  const cached = codePointInfoCache.get(codePoint);
  if (cached !== undefined) return cached;
  const character = String.fromCodePoint(codePoint);
  const info = {
    mark: markPattern.test(character),
    pictographic: pictographicPattern.test(character),
    word: wordCodePointPattern.test(character),
    whitespace: whitespaceCodePointPattern.test(character),
  };
  codePointInfoCache.set(codePoint, info);
  return info;
}

function isControl(codePoint) {
  return codePoint <= 0x1f || (codePoint >= 0x7f && codePoint <= 0x9f) || codePoint === 0x2028 || codePoint === 0x2029;
}

function isRegionalIndicator(codePoint) {
  return codePoint >= 0x1f1e6 && codePoint <= 0x1f1ff;
}

function isExtend(codePoint) {
  if (codePoint === 0x200c || codePoint === 0x20e3) return true;
  if (codePoint >= 0x1f3fb && codePoint <= 0x1f3ff) return true; // emoji skin-tone modifiers
  if (codePoint >= 0xfe00 && codePoint <= 0xfe0f) return true; // variation selectors
  if (codePoint >= 0xe0100 && codePoint <= 0xe01ef) return true; // variation selectors supplement
  if (codePoint >= 0xe0020 && codePoint <= 0xe007f) return true; // emoji tag sequences
  return codePointInfo(codePoint).mark;
}

// UAX #29-style grapheme clusters, kept deliberately small but iterative.
// Covers CRLF/control boundaries, combining marks, variation selectors,
// emoji modifiers, ZWJ pictographs, keycaps, tag sequences and RI flags.
function graphemeEntries(input) {
  const entries = [];
  const length = input.length;
  if (length === 0) return entries;
  let clusterStart = 0;
  let previous = null;
  let riRun = 0;
  let index = 0;
  while (index < length) {
    const codePoint = input.codePointAt(index);
    const width = codePoint > 0xffff ? 2 : 1;
    let attach = false;
    if (previous !== null) {
      if (previous === 0x0d && codePoint === 0x0a) attach = true; // CRLF
      else if (isControl(codePoint) || isControl(previous)) attach = false;
      else if (isExtend(codePoint)) attach = true;
      else if (codePoint === 0x200d) attach = true; // ZWJ joins the preceding cluster
      else if (previous === 0x200d && codePointInfo(codePoint).pictographic) attach = true;
      else if (isRegionalIndicator(codePoint) && isRegionalIndicator(previous) && riRun % 2 === 1) attach = true;
    }
    if (previous !== null && !attach) {
      entries.push({ segment: input.slice(clusterStart, index), index: clusterStart });
      clusterStart = index;
    }
    if (isRegionalIndicator(codePoint)) {
      riRun = previous !== null && attach ? riRun + 1 : 1;
    } else if (!isExtend(codePoint) && codePoint !== 0x200d) {
      riRun = 0;
    }
    previous = codePoint;
    index += width;
  }
  entries.push({ segment: input.slice(clusterStart), index: clusterStart });
  return entries;
}

function wordEntries(input) {
  const entries = [];
  let groupStart = -1;
  let groupEnd = -1;
  let groupWordLike = false;
  let groupWhitespace = false;
  const flush = () => {
    if (groupStart < 0) return;
    entries.push({ segment: input.slice(groupStart, groupEnd), index: groupStart, isWordLike: groupWordLike });
    groupStart = -1;
  };
  for (const cluster of graphemeEntries(input)) {
    const info = codePointInfo(cluster.segment.codePointAt(0));
    const wordLike = info.word;
    const whitespace = !wordLike && info.whitespace;
    const end = cluster.index + cluster.segment.length;
    if (groupStart >= 0 && ((wordLike && groupWordLike) || (whitespace && groupWhitespace))) {
      groupEnd = end;
      continue;
    }
    flush();
    groupStart = cluster.index;
    groupEnd = end;
    groupWordLike = wordLike;
    groupWhitespace = whitespace;
  }
  flush();
  return entries;
}

const sentenceTerminators = new Set([0x2e, 0x21, 0x3f, 0x3002, 0xff01, 0xff1f, 0x2026, 0x0a, 0x0d, 0x061f, 0x06d4, 0x0964, 0x0965]);
const sentenceClosers = new Set([0x22, 0x27, 0x29, 0x5d, 0x7d, 0xbb, 0x2019, 0x201d, 0x3009, 0x300b, 0x300d, 0x300f, 0x3011, 0xff09]);

function sentenceEntries(input) {
  const clusters = graphemeEntries(input);
  const entries = [];
  let sentenceStart = 0;
  let index = 0;
  while (index < clusters.length) {
    if (!sentenceTerminators.has(clusters[index].segment.codePointAt(0))) {
      index += 1;
      continue;
    }
    let end = index + 1;
    while (end < clusters.length && (sentenceTerminators.has(clusters[end].segment.codePointAt(0)) || sentenceClosers.has(clusters[end].segment.codePointAt(0)))) {
      end += 1;
    }
    while (end < clusters.length && codePointInfo(clusters[end].segment.codePointAt(0)).whitespace) end += 1;
    const start = clusters[sentenceStart].index;
    const nextIndex = end < clusters.length ? clusters[end].index : input.length;
    entries.push({ segment: input.slice(start, nextIndex), index: start });
    index = end;
    sentenceStart = end;
  }
  if (sentenceStart < clusters.length) {
    const start = clusters[sentenceStart].index;
    entries.push({ segment: input.slice(start), index: start });
  }
  return entries;
}

class SafeSegments {
  constructor(input, granularity) {
    this._input = input;
    this._granularity = granularity;
    this._items = null;
  }

  _materialize() {
    if (this._items !== null) return this._items;
    if (this._granularity === 'word') {
      this._items = wordEntries(this._input).map(({ segment, index, isWordLike }) => ({
        segment, index, input: this._input, isWordLike,
      }));
    } else if (this._granularity === 'sentence') {
      this._items = sentenceEntries(this._input).map(({ segment, index }) => ({
        segment, index, input: this._input,
      }));
    } else {
      this._items = graphemeEntries(this._input).map(({ segment, index }) => ({
        segment, index, input: this._input,
      }));
    }
    return this._items;
  }

  [Symbol.iterator]() {
    return this._materialize()[Symbol.iterator]();
  }

  containing(codeUnitIndex) {
    const target = Number(codeUnitIndex);
    if (!Number.isFinite(target)) return undefined;
    const items = this._materialize();
    let low = 0;
    let high = items.length - 1;
    while (low <= high) {
      const middle = (low + high) >> 1;
      const item = items[middle];
      if (target < item.index) high = middle - 1;
      else if (target >= item.index + item.segment.length) low = middle + 1;
      else return item;
    }
    return undefined;
  }
}

function resolvedLocale(locales) {
  if (locales === undefined) return 'en-US';
  let requested;
  if (typeof locales === 'string') requested = [locales];
  else {
    try {
      requested = locales !== null && locales !== undefined && typeof locales[Symbol.iterator] === 'function'
        ? Array.from(locales)
        : [locales];
    } catch {
      requested = [locales];
    }
  }
  for (const locale of requested) {
    if (typeof locale === 'string' && locale.trim().length > 0) return locale;
    if (locale !== null && locale !== undefined && typeof locale === 'object') {
      try {
        const text = String(locale);
        if (text.length > 0) return text;
      } catch { /* use the default */ }
    }
  }
  return 'en-US';
}

export class SafeSegmenter {
  constructor(locales = undefined, options = undefined) {
    if (options !== undefined && (options === null || typeof options !== 'object')) {
      throw new TypeError('Intl.Segmenter options must be an object');
    }
    const granularity = options?.granularity === undefined ? 'grapheme' : String(options.granularity);
    if (granularity !== 'grapheme' && granularity !== 'word' && granularity !== 'sentence') {
      throw new RangeError(`Value "${granularity}" is out of range for Intl.Segmenter granularity`);
    }
    this._locale = resolvedLocale(locales);
    this._granularity = granularity;
  }

  resolvedOptions() {
    return { locale: this._locale, granularity: this._granularity };
  }

  segment(input) {
    return new SafeSegments(String(input), this._granularity);
  }
}

Object.defineProperty(SafeSegmenter.prototype, Symbol.toStringTag, {
  value: 'Intl.Segmenter', configurable: true,
});

// Fish Pocket-style capability check: Node's build config reports small-icu
// explicitly as a boolean. Do not infer it from process.platform or a locale:
// full-ICU builds keep their native Intl.Segmenter untouched.
export function shouldInstallSafeIntlSegmenter(runtime = process) {
  return runtime?.config?.variables?.icu_small === true;
}

// Replace without reading the old property, so a broken native getter or
// constructor is never touched. `target` is injectable for isolated tests.
export function installSafeIntlSegmenter(target = Intl) {
  if (target === null || (typeof target !== 'object' && typeof target !== 'function')) {
    throw new TypeError('Intl.Segmenter fallback requires a target object');
  }
  Object.defineProperty(target, 'Segmenter', {
    value: SafeSegmenter,
    writable: true,
    enumerable: false,
    configurable: true,
  });
  return true;
}

export default installSafeIntlSegmenter;
