// iOS compatibility patch for @deepseek-ai/dsh-attachment-local 0.3.0-rc.4.
//
// The official store fsyncs every ancestor directory up to the filesystem root
// after publishing an attachment. Inside an iOS app sandbox, open(2) on the
// container ancestor (for example /var/mobile/Containers/Data/Application)
// returns EPERM, so the first image prompt fails with "prompt rejected".
// Windows already skips directory fsync there because NTFS journals directory
// metadata; APFS likewise journals metadata, while file handles are still
// fsynced by the official store. Keep this patch narrow and verify its source
// marker against the pinned dependency when upgrading DSH.

const TARGET_SUFFIX = '/@deepseek-ai/dsh-attachment-local/lib/index.js';
const ORIGINAL = 'if (process.platform === "win32") return;';
const PATCHED = 'if (process.platform === "win32" || process.platform === "ios") return;';

export function isAttachmentLocalModuleURL(url) {
  if (typeof url !== 'string') return false;
  const normalized = url.replace(/\\/g, '/').split('?')[0];
  return normalized.endsWith(TARGET_SUFFIX);
}

/**
 * Return patched module source, or null when the pinned source marker is absent.
 * The caller can then report a version mismatch instead of silently assuming
 * the iOS durability workaround is active.
 */
export function patchAttachmentLocalSource(source) {
  let text;
  if (typeof source === 'string') {
    text = source;
  } else if (source instanceof Uint8Array) {
    text = Buffer.from(source.buffer, source.byteOffset, source.byteLength).toString('utf8');
  } else {
    return null;
  }
  if (text.includes(PATCHED)) return text;
  if (!text.includes(ORIGINAL)) return null;
  return text.replace(ORIGINAL, PATCHED);
}
