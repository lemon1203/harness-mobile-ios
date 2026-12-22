'use strict';

// Same surface as the unrestricted prebuilt binding used by DSH's loader and
// app-boot: with --expose-internals Node's own require resolves internal/* ids,
// which is all that is needed on iOS where native addons cannot be loaded.
if (!process.execArgv.includes('--expose-internals')) {
  throw new Error('node-addon-require-builtin iOS shim needs Node started with --expose-internals');
}

function getBindingInfo() {
  return { mode: 'napi', product: 'require-builtin', backend: 'napi', abi: 'napi-v9' };
}

module.exports = {
  requireBuiltin(id) {
    return require(id);
  },
  isAllowedInternalId() {
    return true;
  },
  getBindingInfo,
  getNativeBindingInfo: getBindingInfo,
};
