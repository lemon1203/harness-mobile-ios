// Explicit network authorization policy for the iOS runtime (task-44 Phase 1).
//
// Default: DENY ALL. Nothing in the shell/node/git/sqlite world may open an
// outbound connection unless a policy file under HARNESS_MOBILE_DATA explicitly
// enables it. This module is pure JS and never performs network I/O itself;
// `curl-tools.mjs` (and later phases) consult it before calling global fetch.
//
// Policy file location (checked in order):
//  1. process.env.HARNESS_MOBILE_NETWORK_POLICY (explicit path, recommended)
//  2. <HARNESS_MOBILE_DATA>/network-policy.json
//  3. <HARNESS_MOBILE_DATA>/home/.dsh/network-policy.json
//
// Example (minimal, explicit HTTPS allowlist):
// {
//   "version": 1,
//   "enabled": true,
//   "allowedHosts": ["example.com", "api.github.com"],
//   "allowHttp": false,
//   "allowLoopback": false,
//   "allowPrivate": false,
//   "allowMetadata": false,
//   "maxRedirects": 0,
//   "timeoutMs": 10000,
//   "maxResponseBytes": 1048576
// }
import fs from 'node:fs';
import path from 'node:path';

export const NETWORK_POLICY_VERSION = 1;
export const DEFAULT_TIMEOUT_MS = 10_000;
export const DEFAULT_MAX_RESPONSE_BYTES = 1024 * 1024;
export const MAX_ALLOWED_RESPONSE_BYTES = 8 * 1024 * 1024;
export const DEFAULT_MAX_REDIRECTS = 0;

export class NetworkDeniedError extends Error {
  constructor(message, code = 'ENOTALLOWED') {
    super(message);
    this.name = 'NetworkDeniedError';
    this.code = code;
  }
}

function comparableHost(host) {
  return String(host ?? '').toLowerCase().replace(/\.$/, '');
}

function ipv4ToInt(ip) {
  const parts = String(ip).split('.');
  if (parts.length !== 4 || parts.some((p) => !/^\d{1,3}$/.test(p))) return null;
  const nums = parts.map(Number);
  if (nums.some((n) => n > 255)) return null;
  return ((nums[0] << 24) >>> 0) + (nums[1] << 16) + (nums[2] << 8) + nums[3];
}

function inCidr4(ipInt, base, prefix) {
  const baseInt = ipv4ToInt(base);
  if (baseInt === null || ipInt === null || prefix < 0 || prefix > 32) return false;
  const mask = prefix === 0 ? 0 : (0xffffffff << (32 - prefix)) >>> 0;
  return ((ipInt & mask) >>> 0) === ((baseInt & mask) >>> 0);
}

function isIPv6Literal(host) {
  return host.includes(':') && !host.startsWith('[');
}

/** SSRF guards: cloud metadata, loopback, link-local, and RFC1918/CGNAT ranges. */
export function isBlockedAddress(host, policy) {
  const h = comparableHost(host);
  if (h === 'localhost' || h.endsWith('.localhost') || h.endsWith('.local')) return 'loopback/private host';
  const v4 = ipv4ToInt(h);
  if (v4 !== null) {
    if (h === '169.254.169.254' || h === 'metadata.google.internal') {
      if (!policy.allowMetadata) return 'metadata host';
      return null;
    }
    if (!policy.allowMetadata && (inCidr4(v4, '169.254.0.0', 16) || inCidr4(v4, '100.64.0.0', 10))) return 'metadata/link-local';
    if (!policy.allowLoopback && inCidr4(v4, '127.0.0.0', 8)) return 'loopback';
    if (!policy.allowPrivate && (inCidr4(v4, '10.0.0.0', 8) || inCidr4(v4, '172.16.0.0', 12)
      || inCidr4(v4, '192.168.0.0', 16) || inCidr4(v4, '0.0.0.0', 8))) return 'private network';
    return null;
  }
  if (isIPv6Literal(h)) {
    const bare = h.replace(/^\[|\]$/g, '');
    const lower = bare.toLowerCase();
    if (lower === '::1' || lower === '::') {
      if (!policy.allowLoopback) return 'loopback';
      return null;
    }
    if (lower.startsWith('fe80:') || lower.startsWith('fc') || lower.startsWith('fd') || lower.startsWith('::ffff:')) {
      if (!policy.allowPrivate) return 'private/link-local IPv6';
      return null;
    }
    return null;
  }
  return null;
}

function hostsFrom(value) {
  return Array.isArray(value) ? value.map((v) => comparableHost(v)).filter(Boolean) : [];
}

function hostMatches(host, allowedHosts) {
  const h = comparableHost(host);
  return allowedHosts.some((entry) => {
    if (entry === h) return true;
    // Wildcard only for explicit suffix rules like ".example.com" (never bare "*").
    return entry.startsWith('.') && h.endsWith(entry) && h !== entry.slice(1);
  });
}

export function policyCandidates() {
  const list = [];
  if (process.env.HARNESS_MOBILE_NETWORK_POLICY) list.push(process.env.HARNESS_MOBILE_NETWORK_POLICY);
  const data = process.env.HARNESS_MOBILE_DATA;
  if (data) {
    list.push(path.join(data, 'network-policy.json'));
    list.push(path.join(data, 'home', '.dsh', 'network-policy.json'));
  }
  return list;
}

export function loadNetworkPolicy(options = {}) {
  const explicit = options.policy !== undefined ? options.policy : undefined;
  let raw = explicit;
  if (raw === undefined && options.loadFile !== false) {
    for (const candidate of policyCandidates()) {
      try {
        raw = JSON.parse(fs.readFileSync(candidate, 'utf8'));
        break;
      } catch { /* missing or unreadable: keep looking */ }
    }
  }
  if (raw === undefined || raw === null) {
    return { enabled: false, version: NETWORK_POLICY_VERSION, source: 'none', allowedHosts: [], allowHttp: false, allowLoopback: false,
      allowPrivate: false, allowMetadata: false, maxRedirects: DEFAULT_MAX_REDIRECTS,
      timeoutMs: DEFAULT_TIMEOUT_MS, maxResponseBytes: DEFAULT_MAX_RESPONSE_BYTES };
  }
  if (typeof raw !== 'object' || Array.isArray(raw)) throw new NetworkDeniedError('network policy must be a JSON object', 'ENOTALLOWED');
  if (raw.version !== NETWORK_POLICY_VERSION) throw new NetworkDeniedError(`unsupported network policy version: ${String(raw.version)}`, 'ENOTALLOWED');
  const enabled = raw.enabled === true;
  const timeoutMs = Number.isFinite(Number(raw.timeoutMs)) ? Math.min(60_000, Math.max(100, Math.floor(Number(raw.timeoutMs)))) : DEFAULT_TIMEOUT_MS;
  const maxResponseBytes = Number.isFinite(Number(raw.maxResponseBytes))
    ? Math.min(MAX_ALLOWED_RESPONSE_BYTES, Math.max(1, Math.floor(Number(raw.maxResponseBytes))))
    : DEFAULT_MAX_RESPONSE_BYTES;
  const maxRedirects = Number.isFinite(Number(raw.maxRedirects))
    ? Math.min(3, Math.max(0, Math.floor(Number(raw.maxRedirects))))
    : DEFAULT_MAX_REDIRECTS;
  return {
    enabled,
    source: options.policy !== undefined ? 'explicit' : 'file',
    allowedHosts: hostsFrom(raw.allowedHosts),
    allowHttp: raw.allowHttp === true,
    allowLoopback: raw.allowLoopback === true,
    allowPrivate: raw.allowPrivate === true,
    allowMetadata: raw.allowMetadata === true,
    maxRedirects,
    timeoutMs,
    maxResponseBytes,
  };
}

/**
 * Validate one URL against the active policy before any socket is opened.
 * Returns { url, policy } or throws NetworkDeniedError.
 */
export function authorizeUrl(rawUrl, policy) {
  if (!policy.enabled) throw new NetworkDeniedError('network is disabled by policy (ENOTALLOWED)', 'ENOTALLOWED');
  let url;
  try { url = new URL(String(rawUrl)); } catch { throw new NetworkDeniedError('invalid URL', 'EINVAL'); }
  if (url.protocol !== 'https:' && url.protocol !== 'http:') {
    throw new NetworkDeniedError(`scheme '${url.protocol}' is not allowed`, 'ENOTALLOWED');
  }
  if (url.protocol === 'http:' && !policy.allowHttp) {
    throw new NetworkDeniedError('HTTP is disabled by policy (HTTPS only)', 'ENOTALLOWED');
  }
  if (url.username || url.password) {
    throw new NetworkDeniedError('credentials in URL are not allowed', 'ENOTALLOWED');
  }
  const host = comparableHost(url.hostname);
  if (!policy.allowedHosts.length || !hostMatches(host, policy.allowedHosts)) {
    throw new NetworkDeniedError(`host '${host}' is not in allowedHosts`, 'ENOTALLOWED');
  }
  const blocked = isBlockedAddress(host, policy);
  if (blocked) throw new NetworkDeniedError(`host '${host}' refused (${blocked})`, 'ENOTALLOWED');
  return { url, policy };
}
