// Read-only ripgrep-compatible search for the official `glob` and `grep`
// tools on iOS. The packaged @vscode/ripgrep binary does not exist for
// ios-arm64; main.mjs maps that import to shims/ripgrep-ios.mjs, whose rgPath
// is IOS_RG_PATH. ios-subprocess.mjs routes that one virtual executable here.
//
// This module interprets only the argv subset those tools emit (plus a few
// harmless common flags). It never spawns a process, never writes files,
// never reads ripgrep config/preprocessors, and never follows symlinks.
import fs from 'node:fs';
import path from 'node:path';

export const IOS_RG_PATH = '/bin/dsh-ios-rg';

export class RipgrepUsageError extends Error {
  constructor(message) { super(message); this.name = 'RipgrepUsageError'; }
}
export class RipgrepPatternError extends Error {
  constructor(message) { super(message); this.name = 'RipgrepPatternError'; }
}

const fsp = fs.promises;

// ---------------------------------------------------------------------------
// argv parsing
// ---------------------------------------------------------------------------

function numberOption(name, value) {
  if (!/^\d+$/.test(value)) throw new RipgrepUsageError(`invalid value '${value}' for '${name}'`);
  return Number(value);
}

export function parseRipgrepArgs(argv) {
  const options = {
    files: false,
    json: false,
    sort: null,
    hidden: false,
    noIgnore: false,
    ignoreCase: false,
    fixedStrings: false,
    invertMatch: false,
    wordRegexp: false,
    lineRegexp: false,
    maxCount: Infinity,
    globs: [],
    regexps: [],
    paths: [],
  };
  let endOfOptions = false;
  for (let index = 0; index < argv.length; index++) {
    const arg = String(argv[index]);
    if (endOfOptions) { options.paths.push(arg); continue; }
    if (arg === '--') { endOfOptions = true; continue; }
    if (arg === '--no-config') continue; // config is never read here
    if (arg === '--files') { options.files = true; continue; }
    if (arg === '--json') { options.json = true; continue; }
    if (arg === '--hidden') { options.hidden = true; continue; }
    if (arg === '--no-ignore' || arg === '--no-ignore-vcs' || arg === '--no-ignore-parent'
      || arg === '--no-ignore-global' || arg === '--no-ignore-dot') { options.noIgnore = true; continue; }
    if (arg === '--sort' || arg.startsWith('--sort=')) {
      const value = arg === '--sort' ? argv[++index] : arg.slice('--sort='.length);
      if (value === undefined || !['none', 'path', 'modified', 'accessed', 'created'].includes(value)) {
        throw new RipgrepUsageError(`invalid value '${value ?? ''}' for '--sort'`);
      }
      options.sort = value === 'none' ? null : value;
      continue;
    }
    if (arg.startsWith('--glob=')) { options.globs.push(arg.slice('--glob='.length)); continue; }
    if (arg === '--glob' || arg === '-g') {
      if (index + 1 >= argv.length) throw new RipgrepUsageError(`a value is required for '${arg}'`);
      options.globs.push(String(argv[++index]));
      continue;
    }
    if (arg.startsWith('--regexp=')) { options.regexps.push(arg.slice('--regexp='.length)); continue; }
    if (arg === '--regexp' || arg === '-e') {
      if (index + 1 >= argv.length) throw new RipgrepUsageError(`a value is required for '${arg}'`);
      options.regexps.push(String(argv[++index]));
      continue;
    }
    if (/^-e./.test(arg)) { options.regexps.push(arg.slice(2)); continue; }
    if (arg === '-i' || arg === '--ignore-case') { options.ignoreCase = true; continue; }
    if (arg === '--case-sensitive') { options.ignoreCase = false; continue; }
    if (arg === '-F' || arg === '--fixed-strings') { options.fixedStrings = true; continue; }
    if (arg === '-v' || arg === '--invert-match') { options.invertMatch = true; continue; }
    if (arg === '-w' || arg === '--word-regexp') { options.wordRegexp = true; continue; }
    if (arg === '-x' || arg === '--line-regexp') { options.lineRegexp = true; continue; }
    if (arg === '-n' || arg === '--line-number' || arg === '--no-line-number'
      || arg === '-H' || arg === '--with-filename' || arg === '--no-filename'
      || arg === '--color=never' || arg === '--no-heading' || arg === '--no-messages') {
      continue; // JSON/collect output is unaffected
    }
    if (arg === '-m' || arg === '--max-count') {
      if (index + 1 >= argv.length) throw new RipgrepUsageError(`a value is required for '${arg}'`);
      options.maxCount = numberOption('--max-count', String(argv[++index]));
      continue;
    }
    if (arg.startsWith('--max-count=')) { options.maxCount = numberOption('--max-count', arg.slice('--max-count='.length)); continue; }
    if (/^-m\d+$/.test(arg)) { options.maxCount = numberOption('-m', arg.slice(2)); continue; }
    if (arg === '-C' || arg === '--context' || arg === '-A' || arg === '--after-context' || arg === '-B' || arg === '--before-context') {
      if (index + 1 >= argv.length) throw new RipgrepUsageError(`a value is required for '${arg}'`);
      numberOption(arg, String(argv[++index]));
      continue; // context records are ignored by the glob/grep JSON consumer
    }
    if (/^--(?:context|after-context|before-context)=\d+$/.test(arg)) continue;
    if (/^-[ABC]\d+$/.test(arg)) continue;
    if (arg.startsWith('-') && arg !== '-') {
      throw new RipgrepUsageError(`unrecognized option '${arg}'`);
    }
    options.paths.push(arg);
  }
  return options;
}

// ---------------------------------------------------------------------------
// regex compilation (common ripgrep / Rust-regex subset)
// ---------------------------------------------------------------------------

function escapeRegexCharacter(character) {
  return /[.*+?^${}()|[\]\\]/.test(character) ? `\\${character}` : character;
}

export function compileSearchRegex(pattern, options = {}) {
  let source = String(pattern);
  let flags = '';
  if (options.fixedStrings) {
    source = [...source].map(escapeRegexCharacter).join('');
  } else {
    // Rust regex crate allows leading inline flags such as (?i) or (?im).
    const inline = /^\(\?([a-z]+)\)/.exec(source);
    if (inline !== null && /^[imsx]+$/.test(inline[1])) {
      for (const flag of inline[1]) {
        if (flag === 'i' || flag === 'm' || flag === 's') flags += flag;
      }
      source = source.slice(inline[0].length);
    }
  }
  if (options.ignoreCase && !flags.includes('i')) flags += 'i';
  if (options.wordRegexp) source = `\\b(?:${source})\\b`;
  if (options.lineRegexp) source = `^(?:${source})$`;
  try {
    return new RegExp(source, flags);
  } catch (firstError) {
    if (/\\[pP]\{/.test(source) && !flags.includes('u')) {
      try { return new RegExp(source, `${flags}u`); } catch { /* report the first error below */ }
    }
    throw new RipgrepPatternError(
      `regex parse error:\n    ${pattern}\n    ^\nerror: ${firstError?.message ?? String(firstError)}`,
    );
  }
}

// ---------------------------------------------------------------------------
// glob compilation and ordered override-rule evaluation
// ---------------------------------------------------------------------------

function braceAlternatives(pattern) {
  // Expand {a,b} (including nested braces) into separate patterns.
  const results = [];
  const walk = (source) => {
    let index = 0;
    while (index < source.length) {
      const character = source[index];
      if (character === '\\') { index += 2; continue; }
      if (character === '[') {
        const close = source.indexOf(']', index + 1);
        index = close === -1 ? source.length : close + 1;
        continue;
      }
      if (character === '{') {
        let depth = 0;
        const commas = [];
        let close = -1;
        for (let at = index; at < source.length; at++) {
          if (source[at] === '\\') { at++; continue; }
          if (source[at] === '{') depth++;
          else if (source[at] === '}') { depth--; if (depth === 0) { close = at; break; } }
          else if (source[at] === ',' && depth === 1) commas.push(at);
        }
        if (close !== -1 && commas.length > 0) {
          const boundaries = [index, ...commas, close];
          for (let part = 0; part < boundaries.length - 1; part++) {
            const alternative = source.slice(boundaries[part] + 1, boundaries[part + 1]);
            walk(source.slice(0, index) + alternative + source.slice(close + 1));
            if (results.length > 256) throw new RipgrepPatternError('error parsing glob: too many brace alternatives');
          }
          return;
        }
      }
      index++;
    }
    results.push(source);
  };
  walk(pattern);
  return results;
}

function globBodyToRegexSource(glob) {
  let out = '^';
  for (let index = 0; index < glob.length; index++) {
    const character = glob[index];
    if (character === '\\') {
      if (index + 1 < glob.length) out += escapeRegexCharacter(glob[++index]);
      else out += '\\\\';
      continue;
    }
    if (character === '*') {
      if (glob[index + 1] === '*') {
        index++;
        if (glob[index + 1] === '/') { index++; out += '(?:.*/)?'; } else out += '.*';
      } else out += '[^/]*';
      continue;
    }
    if (character === '?') { out += '[^/]'; continue; }
    if (character === '[') {
      let close = index + 1;
      if (glob[close] === '!' || glob[close] === '^') close++;
      if (glob[close] === ']') close++;
      while (close < glob.length && glob[close] !== ']') {
        if (glob[close] === '\\') close++;
        close++;
      }
      if (close >= glob.length) throw new RipgrepPatternError(`error parsing glob '${glob}': unclosed character class`);
      let content = glob.slice(index + 1, close);
      if (content.startsWith('!')) content = `^${content.slice(1)}`;
      // Inside a POSIX class-like listing, escape regex-significant backslashes only.
      out += `[${content.replace(/\\\\/g, '\\')}]`;
      index = close;
      continue;
    }
    out += escapeRegexCharacter(character);
  }
  return `${out}$`;
}

export function compileGlobRules(patterns) {
  return patterns.map((input) => {
    let raw = String(input);
    let negated = false;
    if (raw.startsWith('!') && raw.length > 1) { negated = true; raw = raw.slice(1); }
    const directoryOnly = raw.endsWith('/');
    let body = raw;
    while (body.endsWith('/')) body = body.slice(0, -1);
    if (body.startsWith('/')) body = body.slice(1);
    const hasSlash = body.includes('/');
    let regex;
    try {
      const alternatives = braceAlternatives(body);
      const sources = [...new Set(alternatives)].map(globBodyToRegexSource);
      regex = new RegExp(sources.length === 1 ? sources[0] : `^(?:${sources.map((item) => item.slice(1, -1)).join('|')})$`);
    } catch (error) {
      if (error instanceof RipgrepPatternError) throw error;
      throw new RipgrepPatternError(`error parsing glob '${input}': ${error?.message ?? String(error)}`);
    }
    return { raw: String(input), negated, directoryOnly, hasSlash, regex };
  });
}

function evaluateRules(rules, relativePosix, basename) {
  if (rules.length === 0) return true;
  let anyPositive = false;
  for (const rule of rules) if (!rule.negated) { anyPositive = true; break; }
  let lastMatch = null;
  for (const rule of rules) {
    if (rule.directoryOnly) continue;
    const candidate = rule.hasSlash ? relativePosix : basename;
    if (rule.regex.test(candidate)) lastMatch = rule;
  }
  if (lastMatch === null) return !anyPositive;
  return !lastMatch.negated;
}

// ---------------------------------------------------------------------------
// path display and traversal
// ---------------------------------------------------------------------------

function toPosix(value) {
  return value.split(path.sep).join('/');
}

function displayPathFor(realFile, context) {
  if (context.pathArg === undefined) return path.relative(context.cwd, realFile);
  if (path.isAbsolute(context.pathArg)) return realFile;
  const relative = path.relative(context.searchRootReal, realFile);
  let prefix = context.pathArg;
  while (prefix.length > 1 && (prefix.endsWith('/') || prefix.endsWith('\\'))) prefix = prefix.slice(0, -1);
  if (prefix === '') prefix = '.';
  if (relative === '') return prefix;
  return `${prefix}${path.sep}${relative}`;
}

function matchPathFor(realFile, context) {
  let relative = toPosix(path.relative(context.cwd, realFile));
  if (relative === '..' || relative.startsWith('../')) {
    relative = toPosix(path.relative(context.searchRootReal, realFile));
  }
  return relative;
}

function isAbortError(signal, error) {
  return signal.aborted || error?.name === 'AbortError';
}

async function walkFiles(rootReal, rootStat, context) {
  const files = [];
  if (rootStat.isFile()) return [rootReal];
  if (!rootStat.isDirectory()) return files;
  const stack = [rootReal];
  while (stack.length > 0) {
    if (context.signal.aborted) throw Object.assign(new Error('aborted'), { name: 'AbortError' });
    const directory = stack.pop();
    let entries;
    try {
      entries = await fsp.readdir(directory, { withFileTypes: true });
    } catch (error) {
      context.onError(directory, error);
      continue;
    }
    entries.sort((left, right) => (left.name < right.name ? -1 : left.name > right.name ? 1 : 0));
    for (let index = entries.length - 1; index >= 0; index--) {
      const entry = entries[index];
      if (entry.isSymbolicLink()) continue; // ripgrep does not follow symlinks without --follow
      const real = path.join(directory, entry.name);
      if (entry.isDirectory()) {
        if (!context.hidden && entry.name.startsWith('.')) continue;
        if (context.shouldSkipDirectory(real, entry.name)) continue;
        stack.push(real);
      } else if (entry.isFile()) {
        if (!context.hidden && entry.name.startsWith('.')) continue;
        files.push(real);
      }
    }
  }
  return files;
}

async function statOrNull(target) {
  try { return await fsp.stat(target); } catch (error) { return { error }; }
}

function formatRootError(argument, error) {
  const detail = error?.code ? `${error.code}: ${error.message}` : String(error?.message ?? error);
  return `rg: ${argument}: IO error for operation on ${argument}: ${detail}\n`;
}

// ---------------------------------------------------------------------------
// glob mode (rg --files ...)
// ---------------------------------------------------------------------------

async function runFilesSearch(options, io, cwd, signal) {
  const rules = compileGlobRules(options.globs);
  const requestedPaths = options.paths.length > 0 ? options.paths : [undefined];
  const results = [];
  let hadError = false;
  let emitted = 0;

  for (const pathArg of requestedPaths) {
    if (signal.aborted) throw Object.assign(new Error('aborted'), { name: 'AbortError' });
    const searchRootReal = pathArg === undefined ? cwd : path.resolve(cwd, pathArg);
    const rootStat = await statOrNull(searchRootReal);
    if (rootStat.error) {
      hadError = true;
      io.stderr(formatRootError(pathArg ?? searchRootReal, rootStat.error));
      continue;
    }
    const context = {
      cwd,
      searchRootReal,
      pathArg,
      signal,
      hidden: options.hidden,
      onError(realPath, error) {
        hadError = true;
        io.stderr(formatRootError(path.relative(cwd, realPath) || realPath, error));
      },
      shouldSkipDirectory(realPath, name) {
        if (rules.length === 0) return false;
        // VCS metadata exclusions are the final negative rules the glob tool appends.
        const relative = matchPathFor(realPath, context);
        return rules.some((rule) => rule.negated && (
          rule.raw === `!**/${name}/**` || rule.raw === `!**/${name}`
        ) && (rule.raw.endsWith('/**') ? true : relative === name || relative.endsWith(`/${name}`)));
      },
    };
    const files = await walkFiles(searchRootReal, rootStat, context);
    for (const realFile of files) {
      if (signal.aborted) throw Object.assign(new Error('aborted'), { name: 'AbortError' });
      const relative = matchPathFor(realFile, context);
      const basename = path.basename(realFile);
      if (!evaluateRules(rules, relative, basename)) continue;
      let modifiedMs = 0;
      let accessedMs = 0;
      let createdMs = 0;
      if (options.sort === 'modified' || options.sort === 'accessed' || options.sort === 'created') {
        const fileStat = await statOrNull(realFile);
        if (fileStat.error) { context.onError(realFile, fileStat.error); continue; }
        modifiedMs = fileStat.mtimeMs;
        accessedMs = fileStat.atimeMs;
        createdMs = fileStat.birthtimeMs;
      }
      results.push({
        display: displayPathFor(realFile, context),
        relative,
        modifiedMs,
        accessedMs,
        createdMs,
      });
    }
  }

  const compareText = (left, right) => (left < right ? -1 : left > right ? 1 : 0);
  if (options.sort === 'modified') results.sort((a, b) => a.modifiedMs - b.modifiedMs || compareText(a.display, b.display));
  else if (options.sort === 'accessed') results.sort((a, b) => a.accessedMs - b.accessedMs || compareText(a.display, b.display));
  else if (options.sort === 'created') results.sort((a, b) => a.createdMs - b.createdMs || compareText(a.display, b.display));
  else if (options.sort === 'path' || options.sort === null) results.sort((a, b) => compareText(a.display, b.display));

  for (const item of results) {
    if (signal.aborted) throw Object.assign(new Error('aborted'), { name: 'AbortError' });
    io.stdout(`${item.display}\n`);
    emitted++;
  }
  if (hadError) return { exitCode: 2 };
  return { exitCode: emitted > 0 ? 0 : 1 };
}

// ---------------------------------------------------------------------------
// grep mode (rg --json --regexp=...)
// ---------------------------------------------------------------------------

function* iterateLines(text) {
  let offset = 0;
  let lineNumber = 1;
  while (offset < text.length) {
    const newline = text.indexOf('\n', offset);
    let lineText;
    let eol;
    if (newline === -1) {
      lineText = text.slice(offset);
      const carriage = lineText.endsWith('\r') ? '\r' : '';
      if (carriage) lineText = lineText.slice(0, -1);
      eol = carriage;
      offset = text.length;
    } else {
      lineText = text.slice(offset, newline);
      const carriage = lineText.endsWith('\r') ? '\r' : '';
      if (carriage) lineText = lineText.slice(0, -1);
      eol = `${carriage}\n`;
      offset = newline + 1;
    }
    yield { lineNumber, lineText, eol };
    lineNumber++;
  }
}

async function runGrepSearch(options, io, cwd, signal) {
  if (options.regexps.length === 0) throw new RipgrepUsageError('the following required arguments were not provided: --regexp');
  const regexes = options.regexps.map((pattern) => compileSearchRegex(pattern, options));
  const rules = compileGlobRules(options.globs);
  const requestedPaths = options.paths.length > 0 ? options.paths : [undefined];
  let hadError = false;
  let matchedLines = 0;

  const matchesLine = (line) => {
    let found = false;
    for (const regex of regexes) {
      if (regex.test(line)) { found = true; break; }
    }
    return options.invertMatch ? !found : found;
  };

  for (const pathArg of requestedPaths) {
    if (signal.aborted) throw Object.assign(new Error('aborted'), { name: 'AbortError' });
    const searchRootReal = pathArg === undefined ? cwd : path.resolve(cwd, pathArg);
    const rootStat = await statOrNull(searchRootReal);
    if (rootStat.error) {
      hadError = true;
      io.stderr(formatRootError(pathArg ?? searchRootReal, rootStat.error));
      continue;
    }
    const context = {
      cwd,
      searchRootReal,
      pathArg,
      signal,
      hidden: options.hidden,
      onError(realPath, error) {
        hadError = true;
        io.stderr(formatRootError(path.relative(cwd, realPath) || realPath, error));
      },
      shouldSkipDirectory() { return false; },
    };
    const files = await walkFiles(searchRootReal, rootStat, context);
    const searched = new Map();
    for (const realFile of files) {
      if (signal.aborted) throw Object.assign(new Error('aborted'), { name: 'AbortError' });
      const relative = matchPathFor(realFile, context);
      const basename = path.basename(realFile);
      if (!evaluateRules(rules, relative, basename)) continue;
      if (searched.has(realFile)) continue;
      searched.set(realFile, true);
      let buffer;
      try {
        buffer = await fsp.readFile(realFile);
      } catch (error) {
        context.onError(realFile, error);
        continue;
      }
      if (buffer.includes(0)) continue; // binary file (ripgrep default does not search binary content)
      const text = buffer.toString('utf8');
      const display = displayPathFor(realFile, context);
      let perFileMatches = 0;
      let byteOffset = 0;
      for (const { lineNumber, lineText, eol } of iterateLines(text)) {
        if (signal.aborted) throw Object.assign(new Error('aborted'), { name: 'AbortError' });
        const lineStart = byteOffset;
        byteOffset += Buffer.byteLength(lineText + eol, 'utf8');
        if (!matchesLine(lineText)) continue;
        matchedLines++;
        perFileMatches++;
        const record = {
          type: 'match',
          data: {
            path: { text: display },
            lines: { text: `${lineText}${eol}` },
            line_number: lineNumber,
            absolute_offset: lineStart,
            submatches: [],
          },
        };
        io.stdout(`${JSON.stringify(record)}\n`);
        if (perFileMatches >= options.maxCount) break;
      }
    }
  }
  if (hadError) return { exitCode: 2 };
  return { exitCode: matchedLines > 0 ? 0 : 1 };
}

/**
 * Run one virtual ripgrep invocation. `io.stdout`/`io.stderr` receive UTF-8
 * strings; `signal` is checked between entries and lines.
 * @returns {{exitCode: number}} exit status following ripgrep conventions
 *   (0 = results found, 1 = no results, 2 = error).
 */
export async function runRipgrepSearch(argv, io, options = {}) {
  const cwd = options.cwd ?? process.cwd();
  const signal = options.signal ?? new AbortController().signal;
  const parsed = parseRipgrepArgs(argv);
  if (parsed.files) return runFilesSearch(parsed, io, cwd, signal);
  if (parsed.json || parsed.regexps.length > 0) return runGrepSearch(parsed, io, cwd, signal);
  throw new RipgrepUsageError('either --files or --regexp must be provided');
}
