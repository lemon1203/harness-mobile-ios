// Explicitly authorized `tea-room` custom command (task-45).
//
// Talks to a user-configured FileBrowser-compatible tea-room endpoint over the
// engine thread's global fetch (same fetch that main.mjs uses). Every request
// goes through network-policy.mjs first (default deny; host/private/HTTP/SSRF
// checks). Configuration lives outside the repo in
// $HARNESS_MOBILE_DATA/tea-room.json (or HARNESS_MOBILE_TEA_ROOM_CONFIG).
// Password and JWT are kept only in memory and never printed or persisted.
import fs from 'node:fs';
import path from 'node:path';
import { latin1FromBytes } from 'just-bash';
import { NetworkDeniedError, authorizeUrl, loadNetworkPolicy } from './network-policy.mjs';

const HELP = [
  'tea-room (FileBrowser-backed tea-room; requires explicit config + network policy)',
  '  tea-room status',
  '  tea-room list [dir] [--json]',
  '  tea-room read <relative-path>',
  '  tea-room write <relative-path> [--text <content>]   (stdin if --text omitted)',
  '  tea-room append <relative-path> [--text <content>]  (single writer only)',
  '  tea-room mkdir <relative-path>',
  'append adds a newline before appending when the existing file lacks a final LF.',
  'stdin uses just-bash latin1-packed UTF-8 ByteString; --text takes a normal Unicode string.',
  '',
  'Config: $HARNESS_MOBILE_DATA/tea-room.json (or HARNESS_MOBILE_TEA_ROOM_CONFIG)',
  '  { "version":1, "enabled":true, "url":"http://192.168.123.2:8080", "username":"agent", "password":"..." }',
  'Network policy: $HARNESS_MOBILE_DATA/network-policy.json must explicitly allow the URL host.',
  'Paths are relative to the tea-room root; absolute paths, "..", ".", empty segments,\\ and NUL are refused.',
  'Credentials/JWT are never printed. Redirects are never followed.',
].join('\n');

class TeaRoomError extends Error {
  constructor(message, exitCode = 1) { super(message); this.name = 'TeaRoomError'; this.exitCode = exitCode; }
}
function fail(message, exitCode = 1) { throw new TeaRoomError(message, exitCode); }

function configCandidates() {
  const list = [];
  if (process.env.HARNESS_MOBILE_TEA_ROOM_CONFIG) list.push(process.env.HARNESS_MOBILE_TEA_ROOM_CONFIG);
  const data = process.env.HARNESS_MOBILE_DATA;
  if (data) list.push(path.join(data, 'tea-room.json'));
  return list;
}

function loadTeaRoomConfig(options = {}) {
  let raw = options.config;
  if (raw === undefined && options.loadFile !== false) {
    for (const candidate of configCandidates()) {
      try { raw = JSON.parse(fs.readFileSync(candidate, 'utf8')); break; } catch { /* keep looking */ }
    }
  }
  if (raw === undefined || raw === null) {
    fail('茶话间未配置：请在 App 设置→茶话间配置中启用并填写地址/账号/密码（tea-room is not configured）', 78);
  }
  if (typeof raw !== 'object' || Array.isArray(raw)) fail('茶话间配置格式无效（config must be a JSON object）', 78);
  if (raw.version !== 1) fail('茶话间配置 version 必须为 1', 78);
  if (raw.enabled !== true) fail('茶话间未启用：请在 App 设置→茶话间配置中启用（tea-room is disabled）', 78);
  const url = String(raw.url ?? '').trim();
  const username = String(raw.username ?? '').trim();
  const password = typeof raw.password === 'string' ? raw.password : '';
  if (!url || !username || !password) fail('茶话间配置缺少 url/username/password，请到 App 设置→茶话间配置补齐', 78);
  let parsed;
  try { parsed = new URL(url); } catch { fail('茶话间 url 无效', 78); }
  if ((parsed.protocol !== 'http:' && parsed.protocol !== 'https:') || parsed.username || parsed.password || parsed.search || parsed.hash) {
    fail('茶话间 url 必须是无凭据/查询串的 http(s) 地址', 78);
  }
  return { origin: parsed.origin, baseUrl: parsed.origin + parsed.pathname.replace(/\/+$/, ''), username, password };
}

/** Validate and encode a relative path inside the tea-room root. */
function normalizeTeaPath(rawPath, options = {}) {
  const text = String(rawPath ?? '');
  if (!text) {
    if (options.allowRoot) return '';
    fail('路径不能为空（path must be relative to the tea-room root）');
  }
  if (text.includes('\0') || text.includes('\\') || text.startsWith('/') || /^[A-Za-z]:/.test(text)) {
    fail('非法路径：仅允许相对根路径，禁止绝对路径/反斜杠/NUL');
  }
  const segments = text.split('/');
  if (segments.some((seg) => seg === '' || seg === '.' || seg === '..')) {
    fail('非法路径：禁止空段、"." 或 ".."');
  }
  return segments.map((seg) => encodeURIComponent(seg)).join('/');
}

async function readBounded(response, maxBytes) {
  const reader = response.body?.getReader?.();
  if (!reader) {
    const buffer = Buffer.from(await response.arrayBuffer());
    if (buffer.length > maxBytes) fail(`响应超过策略上限（${maxBytes} bytes）`, 26);
    return buffer;
  }
  const chunks = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    const chunk = Buffer.from(value);
    size += chunk.length;
    if (size > maxBytes) {
      try { await reader.cancel(); } catch { /* ignore */ }
      fail(`响应超过策略上限（${maxBytes} bytes）`, 26);
    }
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

class TeaRoomClient {
  constructor(config, policy, options) {
    this.config = config;
    this.policy = policy;
    this.fetchImpl = options.fetchImpl || globalThis.fetch;
    this.token = options.token ?? null;
  }
  async request(urlText, init = {}, auth = true) {
    const { url } = authorizeUrl(urlText, this.policy);
    if (init.redirect && init.redirect !== 'manual') fail('redirects are not allowed', 77);
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.policy.timeoutMs);
    const headers = { ...(init.headers || {}) };
    if (auth) {
      if (!this.token) await this.login();
      headers['X-Auth'] = this.token;
    }
    try {
      const response = await this.fetchImpl(url.href, { ...init, headers, redirect: 'manual', signal: controller.signal });
      if (response.status >= 300 && response.status < 400) fail(`服务器返回重定向 ${response.status}，已拒绝（避免 X-Auth 外泄）`, 77);
      return response;
    } catch (error) {
      if (error instanceof TeaRoomError || error instanceof NetworkDeniedError) throw error;
      if (error?.name === 'AbortError') fail('请求超时（policy timeoutMs）', 28);
      fail(`网络请求失败：${String(error?.message ?? error).replace(/token=[^&\s]+/g, 'token=<redacted>')}`, 7);
    } finally {
      clearTimeout(timer);
    }
  }
  async login() {
    const loginUrl = `${this.config.baseUrl}/api/login`;
    authorizeUrl(loginUrl, this.policy);
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.policy.timeoutMs);
    try {
      const response = await this.fetchImpl(loginUrl, {
        method: 'POST',
        headers: { 'content-type': 'application/json', accept: 'text/plain' },
        body: JSON.stringify({ username: this.config.username, password: this.config.password }),
        redirect: 'manual',
        signal: controller.signal,
      });
      if (response.status >= 300 && response.status < 400) fail(`登录返回重定向 ${response.status}，已拒绝`, 77);
      if (response.status === 401 || response.status === 403) fail('茶话间登录失败（401/403）：请检查用户名/密码或配置是否失效', 77);
      if (response.status < 200 || response.status >= 300) fail(`茶话间登录失败（HTTP ${response.status}）`, 77);
      const body = await readBounded(response, 64 * 1024);
      const token = body.toString('utf8').trim();
      if (!token || /[\r\n]/.test(token)) fail('茶话间登录返回无效令牌', 77);
      this.token = token; // memory only, never logged
    } catch (error) {
      if (error instanceof TeaRoomError || error instanceof NetworkDeniedError) throw error;
      if (error?.name === 'AbortError') fail('登录超时（policy timeoutMs）', 28);
      fail(`登录请求失败：${String(error?.message ?? error)}`, 7);
    } finally {
      clearTimeout(timer);
    }
  }
  async apiJson(urlText, init) {
    const response = await this.request(urlText, init);
    if (response.status === 401 || response.status === 403) {
      this.token = null;
      fail('茶话间鉴权失败（401/403）：请检查账号密码或配置', 77);
    }
    if (response.status < 200 || response.status >= 300) fail(`茶话间请求失败（HTTP ${response.status}）`, 22);
    const body = await readBounded(response, this.policy.maxResponseBytes);
    try { return JSON.parse(body.toString('utf8')); } catch { fail('茶话间返回了无法解析的 JSON', 22); }
  }
  async rawGet(urlText) {
    const response = await this.request(urlText, { method: 'GET' });
    if (response.status === 401 || response.status === 403) { this.token = null; fail('茶话间鉴权失败（401/403）', 77); }
    if (response.status < 200 || response.status >= 300) fail(`茶话间读取失败（HTTP ${response.status}）`, 22);
    return readBounded(response, this.policy.maxResponseBytes);
  }
  async rawPost(urlText, buffer) {
    if (buffer.length > this.policy.maxResponseBytes) fail(`写入内容超过策略上限（${this.policy.maxResponseBytes} bytes）`, 26);
    const response = await this.request(urlText, {
      method: 'POST',
      headers: { 'content-type': 'application/octet-stream' },
      body: buffer,
    });
    if (response.status === 401 || response.status === 403) { this.token = null; fail('茶话间鉴权失败（401/403）', 77); }
    if (response.status < 200 || response.status >= 300) fail(`茶话间写入失败（HTTP ${response.status}）`, 22);
  }
}

function itemsForDisplay(json) {
  if (!json || !Array.isArray(json.items)) fail('茶话间清单格式无效（缺少 items）', 22);
  return json.items;
}

function formatSize(size) {
  const n = Number(size);
  return Number.isFinite(n) ? `${n} B` : '? B';
}

/**
 * just-bash pipes carry UTF-8 bytes packed into a latin1 ByteString. Decode it
 * back to the original bytes before uploading, otherwise multibyte UTF-8 gets
 * re-encoded a second time (silent mojibake). At runtime a ByteString is a
 * primitive latin1-packed string (the TS brand is compile-time only), so a
 * string stdin must be read as latin1 bytes. Direct tests therefore pass a
 * ByteString (e.g. encodeUtf8ToBytes); ASCII plain strings are byte-identical.
 */
function stdinBytes(ctx) {
  const raw = ctx?.stdin;
  if (raw === undefined || raw === null) return Buffer.alloc(0);
  if (typeof raw === 'string') return Buffer.from(raw, 'latin1');
  try {
    return Buffer.from(latin1FromBytes(raw), 'latin1');
  } catch {
    return Buffer.from(String(raw), 'utf8');
  }
}

function splitCommandArgs(argv) {
  let command = argv[0];
  let i = 1;
  if (command === '-h' || command === '--help' || command === 'help') return { help: true };
  const positional = [];
  let textArg = null;
  let jsonOut = false;
  for (; i < argv.length; i += 1) {
    const arg = String(argv[i]);
    if (arg === '--text') {
      i += 1;
      if (i >= argv.length) fail('选项 --text 需要一个值');
      textArg = String(argv[i]);
    } else if (arg === '--json') jsonOut = true;
    else if (arg.startsWith('-')) fail(`未知选项 '${arg}'`);
    else positional.push(arg);
  }
  return { command, positional, textArg, jsonOut };
}

export async function runTeaRoomCli(args, ctx = {}, options = {}) {
  try {
    const argv = Array.isArray(args) ? args.map(String) : [];
    if (argv.length === 0) return { stdout: '', stderr: HELP, exitCode: 2 };
    const parsed = splitCommandArgs(argv);
    if (parsed.help) return { stdout: HELP, stderr: '', exitCode: 0 };
    const { command, positional, textArg, jsonOut } = parsed;
    const config = loadTeaRoomConfig(options);
    // Always go through the explicit network policy; never bypass it.
    const basePolicy = loadNetworkPolicy(options);
    if (!basePolicy.enabled) fail('网络策略未启用：请先在 App 设置→网络授权中允许茶话间地址（ENOTALLOWED）', 77);
    authorizeUrl(`${config.baseUrl}/api/login`, basePolicy);
    authorizeUrl(`${config.baseUrl}/api/resources/`, basePolicy);
    const client = new TeaRoomClient(config, basePolicy, {
      ...options,
      token: options.token ?? (options.session?.token ?? null),
    });
    const baseResource = `${config.baseUrl}/api/resources`;

    if (command === 'status') {
      if (positional.length) fail('status 不接受参数');
      const json = await client.apiJson(`${baseResource}/`);
      const items = itemsForDisplay(json);
      if (options.session) options.session.token = client.token;
      return { stdout: `已连接 ${config.origin}（用户 ${config.username}，根目录 ${items.length} 项）\n`, stderr: '', exitCode: 0 };
    }
    if (command === 'list') {
      if (positional.length > 1) fail('list 最多接受一个目录参数');
      const encoded = normalizeTeaPath(positional[0] ?? '', { allowRoot: true });
      const url = encoded ? `${baseResource}/${encoded}/` : `${baseResource}/`;
      const items = itemsForDisplay(await client.apiJson(url));
      if (jsonOut) {
        const compact = items.map((item) => ({ name: item.name, isDir: Boolean(item.isDir), size: Number(item.size ?? 0) }));
        return { stdout: `${JSON.stringify(compact)}\n`, stderr: '', exitCode: 0 };
      }
      const lines = items.map((item) => `${item.isDir ? 'd' : 'f'} ${item.name}${item.isDir ? '/' : ` (${formatSize(item.size)})`}`);
      if (options.session) options.session.token = client.token;
      return { stdout: lines.length ? `${lines.join('\n')}\n` : '', stderr: '', exitCode: 0 };
    }
    if (command === 'read') {
      if (positional.length !== 1) fail('read 需要一个相对路径参数');
      const encoded = normalizeTeaPath(positional[0]);
      const buffer = await client.rawGet(`${config.baseUrl}/api/raw/${encoded}`);
      if (buffer.includes(0)) fail('文件含 NUL 字节（疑似二进制），拒绝输出到 stdout', 22);
      if (options.session) options.session.token = client.token;
      return { stdout: buffer.toString('utf8'), stderr: '', exitCode: 0 };
    }
    if (command === 'write') {
      if (positional.length !== 1) fail('write 需要一个相对路径参数');
      const encoded = normalizeTeaPath(positional[0]);
      const buffer = textArg !== null ? Buffer.from(textArg, 'utf8') : stdinBytes(ctx);
      if (buffer.includes(0)) fail('写入内容含 NUL 字节，拒绝', 22);
      await client.rawPost(`${baseResource}/${encoded}?override=true`, buffer);
      if (options.session) options.session.token = client.token;
      return { stdout: `已写入 ${positional[0]}（${buffer.length} B）\n`, stderr: '', exitCode: 0 };
    }
    if (command === 'append') {
      if (positional.length !== 1) fail('append 需要一个相对路径参数');
      const encoded = normalizeTeaPath(positional[0]);
      const add = textArg !== null ? Buffer.from(textArg, 'utf8') : stdinBytes(ctx);
      if (add.includes(0)) fail('追加内容含 NUL 字节，拒绝', 22);
      let old = Buffer.alloc(0);
      try { old = await client.rawGet(`${config.baseUrl}/api/raw/${encoded}`); }
      catch (error) { if (!(error instanceof TeaRoomError && /HTTP 404/.test(error.message))) throw error; }
      if (old.includes(0)) fail('目标文件含 NUL 字节（疑似二进制），拒绝追加', 22);
      // Keep appended text on a new line when the existing file has no final LF.
      const separator = old.length > 0 && add.length > 0 && old[old.length - 1] !== 0x0a
        ? Buffer.from('\n', 'utf8') : Buffer.alloc(0);
      await client.rawPost(`${baseResource}/${encoded}?override=true`, Buffer.concat([old, separator, add]));
      if (options.session) options.session.token = client.token;
      return { stdout: `已追加 ${positional[0]}（+${add.length} B）\n`, stderr: '', exitCode: 0 };
    }
    if (command === 'mkdir') {
      if (positional.length !== 1) fail('mkdir 需要一个相对目录参数');
      const encoded = normalizeTeaPath(positional[0]);
      const url = `${baseResource}/${encoded}/`;
      const response = await client.request(url, { method: 'POST', headers: { 'content-type': 'application/octet-stream' }, body: Buffer.alloc(0) });
      if (response.status === 401 || response.status === 403) { client.token = null; fail('茶话间鉴权失败（401/403）', 77); }
      if (response.status < 200 || response.status >= 300) fail(`创建目录失败（HTTP ${response.status}）`, 22);
      if (options.session) options.session.token = client.token;
      return { stdout: `已创建目录 ${positional[0]}\n`, stderr: '', exitCode: 0 };
    }
    if (options.session) options.session.token = client.token;
    fail(`未知 tea-room 子命令 '${command}'（见 tea-room --help）`, 1);
  } catch (error) {
    if (options.session) options.session.token = null;
    if (error instanceof TeaRoomError) return { stdout: '', stderr: `${error.message}\n`, exitCode: error.exitCode };
    if (error instanceof NetworkDeniedError) return { stdout: '', stderr: `tea-room: ${error.message}\n`, exitCode: 77 };
    return { stdout: '', stderr: `tea-room: ${String(error?.message ?? error).replace(/token=[^&\s]+/g, 'token=<redacted>')}\n`, exitCode: 1 };
  }
}
