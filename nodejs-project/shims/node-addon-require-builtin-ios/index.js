'use strict';

// Stand-in for the native `node-addon-require-builtin` binding on iOS.
// DSH only asks this package for `requireBuiltin()`; with Node started using
// `--expose-internals`, the ordinary require() can resolve those ids itself.
var REQUIRED_FLAG = '--expose-internals';
if (process.execArgv.indexOf(REQUIRED_FLAG) === -1) {
  throw new Error('[harness-mobile] launch Node with ' + REQUIRED_FLAG + ' to use the require-builtin stand-in');
}

var BINDING_INFO = Object.freeze({
  mode: 'napi',
  product: 'require-builtin',
  backend: 'napi',
  abi: 'napi-v9',
});

function requireBuiltin(moduleId) {
  return require(moduleId);
}

function isAllowedInternalId() {
  return true;
}

function getBindingInfo() {
  return Object.assign({}, BINDING_INFO);
}

module.exports = {
  requireBuiltin: requireBuiltin,
  isAllowedInternalId: isAllowedInternalId,
  getBindingInfo: getBindingInfo,
  getNativeBindingInfo: getBindingInfo,
};
