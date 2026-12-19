// Loaded after main.js. The web build moves the save in and out of the WASM
// heap through HEAPU8; natively the core hands it over as a byte array in
// one call, so swap just those two helpers (both are plain global function
// declarations in main.js, looked up at call time).
"use strict";
exportStateBytes = function () { return __core.exportState(); };
importStateBytes = function (mod, bytes) { __core.importState(bytes); };
