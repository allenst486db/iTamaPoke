// Native (Android NDK) stand-in for the two emscripten.h macros the browser
// glue uses. EMSCRIPTEN_KEEPALIVE just keeps the symbol; EM_JS becomes a
// plain declaration -- host.cpp supplies the native body (forwarding into
// the embedded JS engine instead of the browser page).
#pragma once
#define EMSCRIPTEN_KEEPALIVE __attribute__((used, visibility("default")))
#define EM_JS(ret, name, params, ...) ret name params
