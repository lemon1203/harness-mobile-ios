// iOS stand-in for `@deepseek-ai/node-addon-system/flock`.
//
// DSH's JSONL persistence uses tryLockExclusive(fd) to stop a second *process*
// from writing the same session lease file. A packaged iOS app cannot load the
// native addon, and all engine code here runs in this one Node process, so the
// cross-process guard is not needed; report immediate success for a valid open
// descriptor, matching the async contract the caller expects.
export async function tryLockExclusive(fd) {
  if (!Number.isInteger(fd) || fd < 0) {
    throw Object.assign(new Error('EBADF: flock failed'), { code: 'EBADF', syscall: 'flock' });
  }
}
