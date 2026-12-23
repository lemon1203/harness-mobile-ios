// iOS stand-in for the optional native @vscode/ripgrep package.
//
// The official glob/grep tools resolve their search executable from
// `import('@vscode/ripgrep').rgPath`. No ios-arm64 binary is published, so
// main.mjs maps that import here and ios-subprocess.mjs runs the virtual
// executable in-process with our read-only implementation (ios-runtime/rg-tools.mjs).
import { IOS_RG_PATH } from '../patches/plugins/ios-runtime/rg-tools.mjs';

export const rgPath = IOS_RG_PATH;

export default { rgPath };
