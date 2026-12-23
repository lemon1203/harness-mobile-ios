// Resolve official DeepSeek Harness service modules for this plugin bundle.
//
// In the packaged app the engine lives in `nodejs-project/node_modules`, the
// same node_modules this plugins directory sits under. Local development can
// point HARNESS_MOBILE_ENGINE_ROOT at a desktop engine installation instead,
// so prefer that root when it provides the requested module and fall back to
// the bundled one.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const runtimeDirectory = path.dirname(fileURLToPath(import.meta.url));
const projectRoot = path.resolve(runtimeDirectory, '..', '..', '..');

export function officialModuleFile(specifier) {
  const roots = [];
  const configured = process.env.HARNESS_MOBILE_ENGINE_ROOT;
  if (configured) roots.push(configured);
  roots.push(path.join(projectRoot, 'node_modules'));
  for (const root of roots) {
    const candidate = path.join(root, ...specifier.split('/'), 'lib', 'index.js');
    if (fs.existsSync(candidate)) return candidate;
  }
  return null;
}

export async function loadOfficial(specifier) {
  const file = officialModuleFile(specifier);
  if (file === null) {
    throw new Error(
      `ios-runtime: cannot locate official module ${specifier} (engine root ${process.env.HARNESS_MOBILE_ENGINE_ROOT ?? '(bundled)'})`,
    );
  }
  return import(pathToFileURL(file).href);
}
