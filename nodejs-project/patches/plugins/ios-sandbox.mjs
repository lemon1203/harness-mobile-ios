// ctx.sandbox provider for iOS. There is no kernel sandbox runner we can exec
// (no fork/exec in the app), so confinement is enforced by the in-process
// interpreter in ios-subprocess.mjs: confine() prefixes the argv with the
// writable roots from the official sandbox policy, and the runtime mounts
// exactly those roots read-write over a read-only view. Enforcement is
// therefore reported as "partial" (file effects fenced; network commands are
// simply not registered by the M1 command set).
import { loadOfficial } from './ios-runtime/official.mjs';

const { SandboxProvider, writableRoots } = await loadOfficial('@deepseek-ai/dsh-sandbox');

export const CONFINE = '/bin/dsh-ios-confine';

export class IosSandboxProvider extends SandboxProvider {
  async confine(argv, policy, signal) {
    signal?.throwIfAborted?.();
    if (!Array.isArray(argv) || argv.length === 0) throw new TypeError('ios-sandbox: argv must be a non-empty array');
    const roots = policy === undefined ? [] : writableRoots(policy);
    return {
      argv: [CONFINE, ...roots.flatMap((root) => ['--write', root]), '--', ...argv],
      enforcement: 'partial',
      denialSignatures: ['EROFS: read-only file system'],
      runnerFailureRules: [],
    };
  }
}

export default IosSandboxProvider;
