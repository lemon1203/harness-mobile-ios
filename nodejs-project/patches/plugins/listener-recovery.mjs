// Official web-profile plugin: restore the loopback HTTP listener after iOS
// reclaims it while the app is suspended. The DSH web server object owns every
// route and upgrade handler, so it is reused on the same host/port.
import fs from 'node:fs';
import path from 'node:path';
import { connect } from 'node:net';

export function watchListener(web, dataDir, options = {}) {
  const intervalMs = options.intervalMs ?? 500;
  if (!dataDir) return () => {};
  const marker = path.join(dataDir, 'listener-recovery.request');
  let probe = null;
  let stopped = false;

  function check() {
    if (stopped || probe || !fs.existsSync(marker)) return;
    try { fs.rmSync(marker, { force: true }); } catch { /* ignore */ }
    const { host, port, server } = web ?? {};
    if (host !== '127.0.0.1' || !port || !server?.listen) return;
    const socket = connect({ host, port });
    probe = socket;
    socket.setTimeout(1500, () => socket.destroy());
    socket.once('connect', () => {
      socket.destroy();
      console.log('[harness-mobile] loopback listener probe ok');
    });
    socket.once('close', () => { if (probe === socket) probe = null; });
    socket.once('error', (error) => {
      if (error.code !== 'ECONNREFUSED' || probe !== socket || web.server !== server) return;
      try { if (server.listening) server.close(); } catch { /* ignore */ }
      if (!stopped) {
        server.listen(port, host, () => console.log('[harness-mobile] loopback listener restored'));
      }
    });
  }

  const timer = setInterval(check, intervalMs);
  timer.unref?.();
  console.log('[harness-mobile] listener recovery armed');
  return () => {
    stopped = true;
    clearInterval(timer);
    probe?.destroy();
    probe = null;
  };
}

export default class ListenerRecovery {
  static inject = ['webServer'];

  constructor(ctx) {
    ctx.inject(['webServer'], (web) => {
      web.effect(
        () => watchListener(web.webServer, process.env.HARNESS_MOBILE_DATA),
        'harness-mobile loopback listener recovery',
      );
    });
  }
}
