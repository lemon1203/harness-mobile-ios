#!/usr/bin/env node
// bark-bridge：本机 DSH 插件推送（POST /p/<prefix>/push/send）→ Bark（POST <barkApiBase>/push）转发桥。
// 只监听 127.0.0.1，只用 Node 18+ 内置模块；barkKey / sendKey 只从本机配置或环境变量读，绝不写进仓库、日志或 /health。
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';

const VERSION = '1.0.0';
/** 与 dsh-mobile-plugin lib/mobile/push-service.js 的 PUSH_PATH_PREFIX 一致：插件实际打的是 `${pushUrl}${prefix}/push/send`。 */
const PUSH_PATH = '/p/2eca4a79c023be23b50de52ebd01dcfc/push/send';
const DEFAULT_PORT = 18765;
const DEFAULT_BARK_API_BASE = 'https://api.day.app';
const MAX_BODY_BYTES = 64 * 1024;
const DEFAULT_BARK_TIMEOUT_MS = 8_000;
const DEFAULT_DEDUPE_TTL_MS = 60_000;
const RECENT_LIMIT = 20;
const TITLE_FALLBACK = 'Harness Mobile';
const GROUP = 'Harness Mobile';
const BODY_FALLBACK = { completed: '任务已完成', failed: '任务失败', pending: '需要你的处理' };
const BODY_FALLBACK_OTHER = '有新通知';

function trimmed(value) {
  return typeof value === 'string' ? value.trim() : '';
}

/** 日志 / 诊断里的短 token：只留字母数字与 . _ : - /（URL 要保留斜杠），杜绝换行/空格注入；绝不用于 key。 */
function safeToken(value, max = 32) {
  return String(value == null ? '' : value).replace(/[^A-Za-z0-9._:/-]/g, '').slice(0, max);
}

function fail(message) {
  try {
    fs.writeSync(2, `bark-bridge: ${message}\n`);
  } catch { /* 终端已关 */ }
  process.exit(1);
}

function logLine(event, fields = {}) {
  const parts = [new Date().toISOString(), safeToken(event, 24) || 'event'];
  for (const [key, value] of Object.entries(fields)) {
    if (value === undefined || value === null || value === '') continue;
    parts.push(`${key}=${safeToken(value, 64)}`);
  }
  // 同步写 fd 1：量很小，且进程退出/被杀时不会丢最后几行（pipe 上的异步 write 可能被 exit 截断）。
  try {
    fs.writeSync(1, `${parts.join(' ')}\n`);
  } catch { /* 父进程已关闭管道；日志失败不影响转发 */ }
}

// ---------------------------------------------------------------------------
// 配置：BARK_BRIDGE_CONFIG → ~/.dsh/bark-bridge.json；BARK_KEY / BARK_SEND_KEY / BARK_PORT 可覆盖文件值。
// 任何错误只报字段名与路径，不回显字段值（配置文件解析失败的 error.message 可能带原文片段，也不打印）。
// ---------------------------------------------------------------------------

function resolveConfigFile() {
  const explicit = trimmed(process.env.BARK_BRIDGE_CONFIG);
  if (explicit) return { file: path.resolve(explicit), explicit: true };
  return { file: path.join(os.homedir(), '.dsh', 'bark-bridge.json'), explicit: false };
}

function readConfigFile() {
  const { file, explicit } = resolveConfigFile();
  let raw;
  try {
    raw = fs.readFileSync(file, 'utf8');
  } catch (error) {
    if (!explicit && error && error.code === 'ENOENT') {
      fail(`找不到配置文件 ${file}（可用 BARK_BRIDGE_CONFIG 指定；字段说明见 tools/bark-bridge/README.md）`);
    }
    fail(`读取配置文件失败 ${file}: ${safeToken(error && error.code ? error.code : 'unknown')}`);
  }
  let parsed;
  try {
    parsed = JSON.parse(raw.replace(/^\uFEFF/, ''));
  } catch {
    fail(`配置文件不是合法 JSON: ${file}`);
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    fail(`配置文件顶层必须是 JSON 对象: ${file}`);
  }
  return parsed;
}

function loadConfig() {
  const fileConfig = readConfigFile();
  const barkKey = trimmed(process.env.BARK_KEY) || trimmed(fileConfig.barkKey);
  const sendKey = trimmed(process.env.BARK_SEND_KEY) || trimmed(fileConfig.sendKey);
  if (!barkKey) fail('缺少 barkKey（在配置文件中设置 barkKey，或环境变量 BARK_KEY）');
  if (!sendKey) fail('缺少 sendKey（在配置文件中设置 sendKey，或环境变量 BARK_SEND_KEY）');

  let port = DEFAULT_PORT;
  const rawPort = trimmed(process.env.BARK_PORT)
    || (fileConfig.port === undefined || fileConfig.port === null ? '' : String(fileConfig.port).trim());
  if (rawPort !== '') {
    if (!/^\d+$/.test(rawPort) || Number(rawPort) > 65535) {
      fail('port 必须是 0–65535 的整数（0 = 让系统分配临时端口，测试用；默认 18765）');
    }
    port = Number(rawPort);
  }

  const rawApiBase = trimmed(fileConfig.barkApiBase) || DEFAULT_BARK_API_BASE;
  const barkApiBase = rawApiBase.replace(/\/+$/, '');
  let parsedBase = null;
  try {
    parsedBase = new URL(barkApiBase);
  } catch {
    parsedBase = null;
  }
  if (!parsedBase || (parsedBase.protocol !== 'http:' && parsedBase.protocol !== 'https:')
    || parsedBase.search || parsedBase.hash) {
    fail('barkApiBase 必须是 http(s) 入口（不含查询串/片段），默认 https://api.day.app');
  }

  let dedupeTtlMs = DEFAULT_DEDUPE_TTL_MS;
  if (fileConfig.dedupeTtlMs !== undefined && fileConfig.dedupeTtlMs !== null) {
    const value = Number(fileConfig.dedupeTtlMs);
    if (!Number.isFinite(value) || value < 0) fail('dedupeTtlMs 必须是 ≥ 0 的数字（0 = 关闭去重）');
    dedupeTtlMs = Math.floor(value);
  }

  let barkTimeoutMs = DEFAULT_BARK_TIMEOUT_MS;
  if (fileConfig.barkTimeoutMs !== undefined && fileConfig.barkTimeoutMs !== null) {
    const value = Number(fileConfig.barkTimeoutMs);
    if (!Number.isFinite(value) || value <= 0) fail('barkTimeoutMs 必须是正数');
    barkTimeoutMs = Math.floor(value);
  }

  // build 134 复核 P1 修正：默认**不跳过**任何通知。
  // 插件的 excludeDeviceIds 只说明「手机还挂着 SSE 长连接」，不等于「前台正在看这个会话且能弹本地通知」
  // （App 挂起/锁屏、或开着会话 A 时会话 B 完成，都会让本地通知弹不出来）。默认照发 Bark，宁可前台多一条也不漏。
  // 只有显式 skipWhenOnline=true 时才恢复旧的「有在线连接就跳过」行为（仅适合确认不会漏通知的场景）。
  let skipWhenOnline = false;
  const rawSkip = trimmed(process.env.BARK_SKIP_WHEN_ONLINE);
  if (rawSkip !== '') {
    if (rawSkip !== 'true' && rawSkip !== 'false') fail('BARK_SKIP_WHEN_ONLINE 只能为 true/false');
    skipWhenOnline = rawSkip === 'true';
  } else if (fileConfig.skipWhenOnline !== undefined && fileConfig.skipWhenOnline !== null) {
    if (typeof fileConfig.skipWhenOnline !== 'boolean') fail('skipWhenOnline 必须是布尔值（默认 false）');
    skipWhenOnline = fileConfig.skipWhenOnline;
  }

  return {
    barkKey,
    sendKey,
    port,
    instanceId: trimmed(fileConfig.instanceId),
    barkApiBase,
    dedupeTtlMs,
    barkTimeoutMs,
    skipWhenOnline,
  };
}

// ---------------------------------------------------------------------------
// 鉴权：Authorization: Bearer <sendKey>。先各自 SHA-256 再 timingSafeEqual，长度不同也不提前返回。
// ---------------------------------------------------------------------------

function safeEqual(a, b) {
  const ha = crypto.createHash('sha256').update(String(a), 'utf8').digest();
  const hb = crypto.createHash('sha256').update(String(b), 'utf8').digest();
  return crypto.timingSafeEqual(ha, hb);
}

function authorized(req, sendKey) {
  const raw = req.headers.authorization;
  if (typeof raw !== 'string') return false;
  const match = /^Bearer\s+(.+)$/i.exec(raw.trim());
  if (!match) return false;
  return safeEqual(match[1].trim(), sendKey);
}

// ---------------------------------------------------------------------------
// 插件 payload → Bark payload。字段映射与回退见 README；sound / level 一律不传（Bark 默认响铃、active 级别）。
// ---------------------------------------------------------------------------

function buildBarkPayload(payload, cfg) {
  const kind = trimmed(payload.kind);
  const title = trimmed(payload.title) || TITLE_FALLBACK;
  const body = trimmed(payload.body) || BODY_FALLBACK[kind] || BODY_FALLBACK_OTHER;
  const out = { device_key: cfg.barkKey, title, body, group: GROUP };
  const sessionId = trimmed(payload.sessionId);
  if (sessionId) {
    try {
      out.url = `harnessmobile://session?id=${encodeURIComponent(sessionId)}`;
    } catch {
      // 含孤立代理项等非法 sessionId：不阻断通知，只是不带深链 url（App 仍会被打开/通知仍可见）。
    }
  }
  return out;
}

/**
 * 去重键：优先用插件给的稳定 eventId（轮次 = `sessionId:turn:N:status`，卡 = `sessionId:card:rpcId:approvalId`，
 * 所以同一会话连续两轮、同一张卡的「占位 → 真 id」升级都不会被误合并）。
 * 没有 eventId 的旧/第三方帧退回内容哈希（含 endedAt/turn/rpcId/approvalId，尽量区分连续轮次）。
 */
function dedupeKeyOf(payload) {
  const eventId = trimmed(payload.eventId);
  if (eventId) return `evt:${eventId}`;
  const interaction = payload.interaction && typeof payload.interaction === 'object' ? payload.interaction : {};
  const parts = [
    trimmed(payload.sessionId),
    trimmed(payload.kind),
    trimmed(payload.title),
    trimmed(payload.body),
    trimmed(payload.category),
    trimmed(interaction.rpcId),
    trimmed(interaction.approvalId),
    payload.endedAt === undefined || payload.endedAt === null ? '' : String(payload.endedAt),
    payload.turn === undefined || payload.turn === null ? '' : String(payload.turn),
  ];
  const digest = crypto.createHash('sha256').update(parts.join('\u0000'), 'utf8').digest('hex').slice(0, 32);
  return `derived:${digest}`;
}

/** 转发到 Bark：仅当 HTTP 200 且响应 JSON 的 code === 200 才算成功；超时/网络/非 200/其它 code 都算失败。 */
async function forwardToBark(barkPayload, cfg) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), cfg.barkTimeoutMs);
  timer.unref?.();
  try {
    const response = await fetch(`${cfg.barkApiBase}/push`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(barkPayload),
      signal: controller.signal,
    });
    const text = await response.text().catch(() => '');
    if (response.status !== 200) return { ok: false, reason: `bark-http-${response.status}` };
    let data = null;
    try {
      data = JSON.parse(text);
    } catch {
      data = null;
    }
    if (!data || typeof data !== 'object' || data.code !== 200) {
      const code = data && typeof data === 'object' && data.code !== undefined ? safeToken(data.code, 16) : 'invalid-json';
      return { ok: false, reason: `bark-code-${code || 'empty'}` };
    }
    return { ok: true };
  } catch (error) {
    if (controller.signal.aborted) return { ok: false, reason: 'timeout' };
    const cause = error && error.cause && error.cause.code ? safeToken(error.cause.code, 24) : '';
    return { ok: false, reason: cause ? `network-${cause}` : 'network-error' };
  } finally {
    clearTimeout(timer);
  }
}

// ---------------------------------------------------------------------------
// HTTP 服务
// ---------------------------------------------------------------------------

function sendJson(res, status, payload, extraHeaders = {}) {
  if (res.writableEnded || res.destroyed) return;
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(body),
    'cache-control': 'no-store',
    ...extraHeaders,
  });
  res.end(body);
}

/** 读请求体，超过 limit 立即拒绝（继续排空剩余字节，保证 413 能送达客户端）。 */
function readBody(req, limit) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    let settled = false;
    const finish = (fn, value) => {
      if (settled) return;
      settled = true;
      fn(value);
    };
    const tooLarge = () => Object.assign(new Error('payload too large'), { code: 'TOO_LARGE' });
    const declared = Number(req.headers['content-length']);
    if (Number.isFinite(declared) && declared > limit) {
      req.resume();
      finish(reject, tooLarge());
      return;
    }
    req.on('data', (chunk) => {
      if (settled) return;
      size += chunk.length;
      if (size > limit) {
        chunks.length = 0;
        finish(reject, tooLarge());
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => finish(resolve, Buffer.concat(chunks)));
    req.on('error', (error) => finish(reject, error));
    req.on('aborted', () => finish(reject, Object.assign(new Error('request aborted'), { code: 'ABORTED' })));
  });
}

function startBridge(cfg) {
  const startedAt = Date.now();
  const recent = [];
  const counters = {
    pushRequests: 0,
    sent: 0,
    deduped: 0,
    skippedOnline: 0,
    failed: 0,
    unauthorized: 0,
    badRequests: 0,
  };
  /** 去重表：key → { expiresAt, promise }。只记成功；失败立刻删；同 key 并发共享同一发 Bark 结果。 */
  const dedupe = new Map();

  function remember(entry) {
    recent.push(entry);
    if (recent.length > RECENT_LIMIT) recent.splice(0, recent.length - RECENT_LIMIT);
  }

  function pruneDedupe() {
    if (dedupe.size <= 256) return;
    const now = Date.now();
    for (const [key, entry] of dedupe) {
      if (entry.expiresAt <= now) dedupe.delete(key);
    }
    while (dedupe.size > 512) {
      const oldest = dedupe.keys().next().value;
      if (oldest === undefined) break;
      dedupe.delete(oldest);
    }
  }

  function healthPayload() {
    return {
      ok: true,
      configured: true,
      uptime: Math.round((Date.now() - startedAt) / 1000),
      version: VERSION,
      counters: { ...counters },
      recent: recent.slice(),
    };
  }

  async function handlePush(req, res) {
    counters.pushRequests += 1;
    if (!authorized(req, cfg.sendKey)) {
      counters.unauthorized += 1;
      logLine('push', { result: 'unauthorized' });
      sendJson(res, 401, { ok: false, error: 'unauthorized' }, { 'www-authenticate': 'Bearer' });
      req.resume();
      return;
    }

    let raw;
    try {
      raw = await readBody(req, MAX_BODY_BYTES);
    } catch (error) {
      if (error && error.code === 'TOO_LARGE') {
        counters.badRequests += 1;
        logLine('push', { result: 'rejected', reason: 'payload-too-large' });
        sendJson(res, 413, { ok: false, error: 'payload_too_large' }, { connection: 'close' });
        return;
      }
      logLine('push', { result: 'rejected', reason: 'body-read-failed' });
      sendJson(res, 400, { ok: false, error: 'bad_request' }, { connection: 'close' });
      return;
    }

    let payload;
    try {
      payload = JSON.parse(raw.toString('utf8'));
    } catch {
      counters.badRequests += 1;
      logLine('push', { result: 'rejected', reason: 'invalid-json' });
      sendJson(res, 400, { ok: false, error: 'invalid_json' });
      return;
    }
    if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
      counters.badRequests += 1;
      logLine('push', { result: 'rejected', reason: 'invalid-payload' });
      sendJson(res, 400, { ok: false, error: 'invalid_payload' });
      return;
    }

    const kind = safeToken(trimmed(payload.kind) || 'unknown', 24);
    const sessionId = trimmed(payload.sessionId);
    const sessionPrefix = safeToken(sessionId.slice(0, 8), 8);
    const instanceMismatch = Boolean(cfg.instanceId) && trimmed(req.headers['x-dsh-instance']) !== cfg.instanceId;
    const logFields = { kind, session: sessionPrefix, ...(instanceMismatch ? { instance: 'mismatch' } : {}) };

    // 默认照发（见 loadConfig 的 skipWhenOnline 说明：excludeDeviceIds 非空 ≠ 前台能弹本地通知）。
    // 只有显式开启 skipWhenOnline 时才跳过。
    if (cfg.skipWhenOnline && Array.isArray(payload.excludeDeviceIds) && payload.excludeDeviceIds.length > 0) {
      counters.skippedOnline += 1;
      remember({ at: new Date().toISOString(), kind, session: sessionPrefix, result: 'skipped-online' });
      logLine('push', { ...logFields, result: 'skipped-online' });
      sendJson(res, 200, { ok: true, skipped: 'online' });
      return;
    }

    const key = cfg.dedupeTtlMs > 0 ? dedupeKeyOf(payload) : null;
    if (key) {
      const existing = dedupe.get(key);
      if (existing && existing.expiresAt > Date.now()) {
        // 同一事件正在发 / 刚发成功：等它出结果。成功 → 直接 200 deduped；失败 → 原样 502 让这次重试自己再发。
        const shared = await existing.promise;
        if (shared.ok) {
          counters.deduped += 1;
          remember({ at: new Date().toISOString(), kind, session: sessionPrefix, result: 'deduped' });
          logLine('push', { ...logFields, result: 'deduped' });
          sendJson(res, 200, { ok: true, deduped: true });
        } else {
          counters.failed += 1;
          remember({ at: new Date().toISOString(), kind, session: sessionPrefix, result: 'failed', reason: shared.reason });
          logLine('push', { ...logFields, result: 'failed', reason: shared.reason, shared: 'inflight' });
          sendJson(res, 502, { ok: false, error: 'bark_failed', reason: shared.reason });
        }
        return;
      }
      if (existing) dedupe.delete(key);
    }

    const barkPayload = buildBarkPayload(payload, cfg);
    const promise = forwardToBark(barkPayload, cfg);
    const entry = { expiresAt: Date.now() + cfg.dedupeTtlMs, promise };
    if (key) {
      dedupe.set(key, entry);
      pruneDedupe();
    }
    const outcome = await promise;
    if (outcome.ok) {
      entry.expiresAt = Date.now() + cfg.dedupeTtlMs;
      counters.sent += 1;
      remember({ at: new Date().toISOString(), kind, session: sessionPrefix, result: 'sent' });
      logLine('push', { ...logFields, result: 'sent' });
      sendJson(res, 200, { ok: true });
      return;
    }
    if (key && dedupe.get(key) === entry) dedupe.delete(key);
    counters.failed += 1;
    remember({ at: new Date().toISOString(), kind, session: sessionPrefix, result: 'failed', reason: outcome.reason });
    logLine('push', { ...logFields, result: 'failed', reason: outcome.reason });
    sendJson(res, 502, { ok: false, error: 'bark_failed', reason: outcome.reason });
  }

  async function handle(req, res) {
    let pathname;
    try {
      pathname = new URL(req.url || '/', 'http://127.0.0.1').pathname;
    } catch {
      sendJson(res, 400, { ok: false, error: 'bad_request' });
      return;
    }
    if (pathname === '/health') {
      if (req.method !== 'GET') {
        sendJson(res, 405, { ok: false, error: 'method_not_allowed' }, { allow: 'GET' });
        req.resume();
        return;
      }
      sendJson(res, 200, healthPayload());
      return;
    }
    if (pathname !== PUSH_PATH) {
      sendJson(res, 404, { ok: false, error: 'not_found' });
      req.resume();
      return;
    }
    if (req.method !== 'POST') {
      sendJson(res, 405, { ok: false, error: 'method_not_allowed' }, { allow: 'POST' });
      req.resume();
      return;
    }
    await handlePush(req, res);
  }

  const server = http.createServer((req, res) => {
    handle(req, res).catch((error) => {
      logLine('error', { event: 'handler', reason: error && error.code ? error.code : 'internal' });
      try {
        sendJson(res, 500, { ok: false, error: 'internal_error' });
      } catch {
        try { res.destroy(); } catch { /* 已断开 */ }
      }
    });
  });

  server.on('clientError', (_error, socket) => {
    try { socket.end('HTTP/1.1 400 Bad Request\r\nconnection: close\r\n\r\n'); } catch { /* 已断开 */ }
  });

  server.on('error', (error) => {
    logLine('error', { event: 'listen', reason: error && error.code ? error.code : 'unknown' });
    process.exit(1);
  });

  server.listen(cfg.port, '127.0.0.1', () => {
    const address = server.address();
    const actualPort = address && typeof address === 'object' ? address.port : cfg.port;
    logLine('listening', {
      url: `http://127.0.0.1:${actualPort}`,
      version: VERSION,
      dedupe: `${cfg.dedupeTtlMs}ms`,
      timeout: `${cfg.barkTimeoutMs}ms`,
      skipOnline: String(cfg.skipWhenOnline),
    });
  });

  let closing = false;
  const shutdown = (signal) => {
    if (closing) return;
    closing = true;
    logLine('shutdown', { signal });
    server.close(() => process.exit(0));
    const timer = setTimeout(() => process.exit(0), 1500);
    timer.unref?.();
  };
  process.on('SIGINT', () => shutdown('SIGINT'));
  process.on('SIGTERM', () => shutdown('SIGTERM'));
}

startBridge(loadConfig());
