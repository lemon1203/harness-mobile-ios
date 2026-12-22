// Entry script for the embedded Node.js runtime (NodeMobile.xcframework).
// Runs on Node 24 for iOS. For M1a it only proves the runtime starts and can
// serve HTTP inside the app sandbox; the DSH engine will be started here later.
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';

const data = process.env.HARNESS_MOBILE_DATA;
if (!data) throw new Error('HARNESS_MOBILE_DATA is not set');
fs.mkdirSync(data, { recursive: true });

const startedAt = Date.now();
const statusFile = path.join(data, 'node-host.json');

const server = http.createServer((req, res) => {
  const pathname = new URL(req.url ?? '/', 'http://127.0.0.1').pathname;
  if (req.method === 'GET' && pathname === '/health') {
    const body = JSON.stringify({
      ok: true,
      node: process.version,
      v8: process.versions.v8,
      platform: process.platform,
      arch: process.arch,
      pid: process.pid,
      uptime: Number(((Date.now() - startedAt) / 1000).toFixed(3)),
    });
    res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
    res.end(body);
    return;
  }
  res.writeHead(404, { 'content-type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify({ ok: false, error: 'not_found' }));
});

server.on('error', (error) => {
  console.error('[harness-mobile] http server error', error);
});

// Port 0: let the OS pick a free loopback port, then publish it for the app.
server.listen(0, '127.0.0.1', () => {
  const address = server.address();
  const port = typeof address === 'object' && address ? address.port : 0;
  const status = {
    state: 'running',
    url: `http://127.0.0.1:${port}`,
    node: process.version,
    v8: process.versions.v8,
    platform: process.platform,
    arch: process.arch,
    pid: process.pid,
  };
  fs.writeFileSync(`${statusFile}.tmp`, JSON.stringify(status));
  fs.renameSync(`${statusFile}.tmp`, statusFile);
  console.log(`[harness-mobile] node ${process.version} v8=${process.versions.v8} ${process.platform}/${process.arch} listening on ${status.url}`);
});
