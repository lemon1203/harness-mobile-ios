// Minimal, explicitly authorized `curl` custom command (task-44 Phase 1).
//
// Path chosen: engine-thread custom command calling global fetch (Node 24
// built-in), NOT just-bash's bundled curl (which calls fetch without any host
// policy) and NOT node-cli/worker (which blocks net/http/https and whose fetch
// availability on NodeMobile is unverified). main.mjs already proves global
// fetch works on the engine thread in iOS NodeMobile.
//
// Default: denied. See network-policy.mjs for the explicit grant schema.
// Only GET/HEAD, no custom headers, no credentials, no redirects unless
// explicitly allowed, bounded body size and timeout, no filesystem writes.
import { NetworkDeniedError, authorizeUrl, loadNetworkPolicy } from './network-policy.mjs';

const HELP = [
  'curl (offline by default; only GET/HEAD when an explicit network policy grants the host)',
  '  curl [-I|--head] [--max-time SECONDS] [--max-redirs N] <https://URL>',
  'HEAD (-I) depends on server support; -s/-S/-sS are accepted as no-op compatibility flags.',
  'Refused: POST/PUT/DELETE/patch, -H/--header, -d/--data, -o/--output, -u/--user,',
  '  -k/--insecure, -L/--location (unless policy.maxRedirects > 0), URLs with userinfo.',
  'Policy file: $HARNESS_MOBILE_DATA/network-policy.json or $HARNESS_MOBILE_NETWORK_POLICY.',
].join('\n');

function truncateText(text, maxBytes) {
  const buffer = Buffer.from(String(text ?? ''), 'utf8');
  if (buffer.length <= maxBytes) return buffer.toString('utf8');
  return buffer.subarray(0, maxBytes).toString('utf8');
}

async function readBounded(response, maxBytes, signal) {
  const reader = response.body?.getReader?.();
  if (!reader) {
    // Fallback for runtimes whose fetch Response has no stream reader.
    const text = await response.text();
    if (Buffer.byteLength(text, 'utf8') > maxBytes) throw new NetworkDeniedError('response exceeds maxResponseBytes', 'ERESPONSETOLARGE');
    return text;
  }
  const chunks = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    const chunk = value instanceof Uint8Array ? Buffer.from(value) : Buffer.from(String(value));
    size += chunk.length;
    if (size > maxBytes) {
      try { await reader.cancel(); } catch { /* ignore */ }
      throw new NetworkDeniedError('response exceeds maxResponseBytes', 'ERESPONSETOLARGE');
    }
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString('utf8');
}

export async function runCurlCli(args, ctx = {}, options = {}) {
  const argv = Array.isArray(args) ? args.map(String) : [];
  try {
    if (argv.length === 0) return { stdout: '', stderr: HELP, exitCode: 2 };
    let method = 'GET';
    let headOnly = false;
    let maxTime = null;
    let maxRedirs = null;
    let urlText = null;
    for (let i = 0; i < argv.length; i += 1) {
      const arg = argv[i];
      if (arg === '--help' || arg === '-h') return { stdout: HELP, stderr: '', exitCode: 0 };
      // Common no-op output-control switches: the command always returns only
      // the body on stdout and errors on stderr, so -s/-S are accepted for
      // script compatibility without changing policy or output semantics.
      if (arg === '-s' || arg === '--silent' || arg === '-S' || arg === '--show-error' || /^-[sS]+$/.test(arg)) continue;
      if (arg === '-I' || arg === '--head') { headOnly = true; method = 'HEAD'; continue; }
      if (arg === '--max-time' || arg === '-m') {
        i += 1;
        if (i >= argv.length || !/^\d+(\.\d+)?$/.test(String(argv[i]))) return { stdout: '', stderr: 'curl: --max-time requires a positive number\n', exitCode: 2 };
        maxTime = Number(argv[i]);
        if (maxTime <= 0 || maxTime > 60) return { stdout: '', stderr: 'curl: --max-time must be between 0 and 60 seconds\n', exitCode: 2 };
        continue;
      }
      if (arg === '--max-redirs') {
        i += 1;
        if (i >= argv.length || !/^\d+$/.test(String(argv[i]))) return { stdout: '', stderr: 'curl: --max-redirs requires a non-negative integer\n', exitCode: 2 };
        maxRedirs = Number(argv[i]);
        if (maxRedirs > 3) return { stdout: '', stderr: 'curl: --max-redirs is capped at 3\n', exitCode: 2 };
        continue;
      }
      if (arg === '-L' || arg === '--location') {
        if (maxRedirs === null) maxRedirs = 1; // still subject to policy maxRedirects
        continue;
      }
      if (arg === '-X' || arg === '--request' || arg.startsWith('-X') || arg.startsWith('--request=')) {
        return { stdout: '', stderr: 'curl: custom HTTP methods are not allowed; only GET/HEAD are supported\n', exitCode: 2 };
      }
      if (arg === '-H' || arg === '--header' || arg.startsWith('-H') || arg.startsWith('--header=')
        || arg === '-d' || arg === '--data' || arg.startsWith('-d') || arg.startsWith('--data')
        || arg === '-o' || arg === '--output' || arg.startsWith('-o') || arg.startsWith('--output=')
        || arg === '-u' || arg === '--user' || arg === '-k' || arg === '--insecure'
        || arg === '-F' || arg === '--form' || arg === '-T' || arg === '--upload-file'
        || arg === '--resolve' || arg === '--proxy' || arg === '-x') {
        return { stdout: '', stderr: `curl: option '${arg}' is refused by the offline network policy\n`, exitCode: 2 };
      }
      if (arg.startsWith('-')) return { stdout: '', stderr: `curl: unsupported option '${arg}'\n`, exitCode: 2 };
      if (urlText !== null) return { stdout: '', stderr: 'curl: only one URL is supported\n', exitCode: 2 };
      urlText = arg;
    }
    if (urlText === null) return { stdout: '', stderr: 'curl: missing URL\n', exitCode: 2 };
    const policy = loadNetworkPolicy(options);
    const allowedRedirects = maxRedirs === null ? policy.maxRedirects : Math.min(maxRedirs, policy.maxRedirects);
    const timeoutMs = Math.min(policy.timeoutMs, maxTime === null ? policy.timeoutMs : Math.round(maxTime * 1000));
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
      let currentUrl = urlText;
      for (let hop = 0; hop <= allowedRedirects; hop += 1) {
        const { url } = authorizeUrl(currentUrl, policy);
        const response = await fetch(url, {
          method,
          redirect: 'manual',
          signal: controller.signal,
          headers: { accept: '*/*' },
        });
        if ([301, 302, 303, 307, 308].includes(response.status) && response.headers.get('location')) {
          await response.body?.cancel?.();
          if (hop === allowedRedirects) throw new NetworkDeniedError('redirect limit exceeded (policy maxRedirects)', 'EREDIRECT');
          const next = new URL(response.headers.get('location'), url);
          // Re-authorize every redirect target (scheme/host/SSRF) before following.
          currentUrl = next.href;
          continue;
        }
        const text = headOnly ? '' : await readBounded(response, policy.maxResponseBytes, controller.signal);
        if (response.status < 200 || response.status >= 400) {
          return { stdout: '', stderr: `curl: HTTP ${response.status} from ${url.host}\n`, exitCode: 22 };
        }
        return { stdout: text, stderr: '', exitCode: 0 };
      }
      throw new NetworkDeniedError('redirect limit exceeded', 'EREDIRECT');
    } finally {
      clearTimeout(timer);
    }
  } catch (error) {
    if (error instanceof NetworkDeniedError) {
      return { stdout: '', stderr: `curl: ${error.message}\n`, exitCode: error.code === 'ERESPONSETOLARGE' ? 26 : (error.code === 'EREDIRECT' ? 47 : 77) };
    }
    const message = String(error?.message ?? error).replace(/token=[^&\s]+/g, 'token=<redacted>');
    return { stdout: '', stderr: `curl: ${message}\n`, exitCode: error?.name === 'AbortError' ? 28 : 7 };
  }
}
