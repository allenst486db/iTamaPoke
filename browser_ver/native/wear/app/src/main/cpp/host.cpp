// Native host for the iTamaPoke browser build on Wear OS.
//
// Wear OS ships no WebView, so instead of a browser this embeds QuickJS and
// runs the *unmodified* web game JS (vendor/itamapoke/browser_ver/web) on
// top of a tiny browser stand-in (assets/web/platform.js). The C++ game
// logic that the web build compiles to WASM is linked straight into this
// library instead, and exposed to JS under the same names cwrap() expects.
//
// Everything here runs on the app's single game thread (GameView's render
// thread): JNI env, QuickJS runtime and the Canvas all belong to it.

#include <jni.h>
#include <android/asset_manager.h>
#include <android/asset_manager_jni.h>
#include <android/log.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <string>
#include <vector>
#include <sys/stat.h>
#include <dirent.h>
#include <unistd.h>

#include "quickjs.h"

#define LOG_TAG "iTamaPoke"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

void tp_register_core(JSContext *ctx, JSValueConst obj);
extern "C" int tp_export_state();
extern "C" uint8_t *tp_export_ptr();
extern "C" void tp_import_state(const uint8_t *data, int len);

namespace {

JNIEnv *gEnv = nullptr;
jclass gGfx = nullptr;
jmethodID mFillPath, mStrokePath, mFillRect, mFillText, mMeasureText;
jmethodID mUploadImage, mDrawImage, mFreeImage, mVibrate, mPlayPcm;

AAssetManager *gAssets = nullptr;
std::string gFilesDir;
std::string gExternalDir;  // getExternalFilesDir(): where "adb push" can put sprites
std::string gTimezone = "UTC";

JSRuntime *gRt = nullptr;
JSContext *gCtx = nullptr;

// ---------------------------------------------------------------- helpers

void dumpException(JSContext *ctx) {
  JSValue ex = JS_GetException(ctx);
  const char *msg = JS_ToCString(ctx, ex);
  std::string text = msg ? msg : "(unknown)";
  if (msg) JS_FreeCString(ctx, msg);
  if (JS_IsObject(ex)) {
    JSValue stack = JS_GetPropertyStr(ctx, ex, "stack");
    if (!JS_IsUndefined(stack)) {
      const char *s = JS_ToCString(ctx, stack);
      if (s) { text += "\n"; text += s; JS_FreeCString(ctx, s); }
    }
    JS_FreeValue(ctx, stack);
  }
  JS_FreeValue(ctx, ex);
  LOGE("JS exception: %s", text.c_str());
}

void runJobs() {
  JSContext *c;
  for (int i = 0; i < 10000; i++) {
    int r = JS_ExecutePendingJob(gRt, &c);
    if (r <= 0) {
      if (r < 0) dumpException(c);
      break;
    }
  }
}

bool bytesOf(JSContext *ctx, JSValueConst v, const uint8_t **p, size_t *n) {
  size_t len = 0;
  uint8_t *buf = JS_GetArrayBuffer(ctx, &len, v);
  if (buf) { *p = buf; *n = len; return true; }
  JS_FreeValue(ctx, JS_GetException(ctx));
  size_t off = 0, blen = 0, bpe = 0;
  JSValue ab = JS_GetTypedArrayBuffer(ctx, v, &off, &blen, &bpe);
  if (JS_IsException(ab)) { JS_FreeValue(ctx, JS_GetException(ctx)); return false; }
  buf = JS_GetArrayBuffer(ctx, &len, ab);
  JS_FreeValue(ctx, ab);  // the typed array keeps it alive
  if (!buf) return false;
  *p = buf + off;
  *n = blen;
  return true;
}

double num(JSContext *ctx, JSValueConst v) {
  double d = 0;
  JS_ToFloat64(ctx, &d, v);
  return d;
}

jstring jstr(JSContext *ctx, JSValueConst v) {
  const char *s = JS_ToCString(ctx, v);
  jstring out = gEnv->NewStringUTF(s ? s : "");
  if (s) JS_FreeCString(ctx, s);
  return out;
}

// Only plain names under filesDir -- the JS side builds them, but keep the
// sandbox tight anyway.
std::string safePath(const char *name) {
  std::string n = name ? name : "";
  for (char &ch : n) {
    bool ok = (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') ||
              ch == '.' || ch == '_' || ch == '-';
    if (!ok) ch = '_';
  }
  return gFilesDir + "/js_" + n;
}

// ---------------------------------------------------------------- gfx

JSValue n_fillPath(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  const uint8_t *p; size_t n;
  if (argc < 3 || !bytesOf(ctx, argv[0], &p, &n)) return JS_UNDEFINED;
  int count = (int)num(ctx, argv[1]);
  if (count * 4 > (int)n) count = (int)(n / 4);
  jfloatArray arr = gEnv->NewFloatArray(count);
  gEnv->SetFloatArrayRegion(arr, 0, count, reinterpret_cast<const jfloat *>(p));
  gEnv->CallStaticVoidMethod(gGfx, mFillPath, arr, count, (jint)(int64_t)num(ctx, argv[2]));
  gEnv->DeleteLocalRef(arr);
  return JS_UNDEFINED;
}

JSValue n_strokePath(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  const uint8_t *p; size_t n;
  if (argc < 4 || !bytesOf(ctx, argv[0], &p, &n)) return JS_UNDEFINED;
  int count = (int)num(ctx, argv[1]);
  if (count * 4 > (int)n) count = (int)(n / 4);
  jfloatArray arr = gEnv->NewFloatArray(count);
  gEnv->SetFloatArrayRegion(arr, 0, count, reinterpret_cast<const jfloat *>(p));
  gEnv->CallStaticVoidMethod(gGfx, mStrokePath, arr, count, (jint)(int64_t)num(ctx, argv[2]),
                             (jfloat)num(ctx, argv[3]));
  gEnv->DeleteLocalRef(arr);
  return JS_UNDEFINED;
}

JSValue n_fillRect(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  if (argc < 5) return JS_UNDEFINED;
  gEnv->CallStaticVoidMethod(gGfx, mFillRect, (jfloat)num(ctx, argv[0]), (jfloat)num(ctx, argv[1]),
                             (jfloat)num(ctx, argv[2]), (jfloat)num(ctx, argv[3]),
                             (jint)(int64_t)num(ctx, argv[4]));
  return JS_UNDEFINED;
}

// fillText(str, x, y, color, size, bold, align, baseline)
JSValue n_fillText(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  if (argc < 8) return JS_UNDEFINED;
  jstring s = jstr(ctx, argv[0]);
  gEnv->CallStaticVoidMethod(gGfx, mFillText, s, (jfloat)num(ctx, argv[1]), (jfloat)num(ctx, argv[2]),
                             (jint)(int64_t)num(ctx, argv[3]), (jfloat)num(ctx, argv[4]),
                             (jboolean)JS_ToBool(ctx, argv[5]), (jint)num(ctx, argv[6]),
                             (jint)num(ctx, argv[7]));
  gEnv->DeleteLocalRef(s);
  return JS_UNDEFINED;
}

JSValue n_measureText(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  if (argc < 3) return JS_NewFloat64(ctx, 0);
  jstring s = jstr(ctx, argv[0]);
  jfloat w = gEnv->CallStaticFloatMethod(gGfx, mMeasureText, s, (jfloat)num(ctx, argv[1]),
                                         (jboolean)JS_ToBool(ctx, argv[2]));
  gEnv->DeleteLocalRef(s);
  return JS_NewFloat64(ctx, w);
}

// uploadImage(id, w, h, rgbaBytes)
JSValue n_uploadImage(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  const uint8_t *p; size_t n;
  if (argc < 4 || !bytesOf(ctx, argv[3], &p, &n)) return JS_UNDEFINED;
  int w = (int)num(ctx, argv[1]), h = (int)num(ctx, argv[2]);
  if (w <= 0 || h <= 0 || (size_t)w * h * 4 > n) return JS_UNDEFINED;
  jbyteArray arr = gEnv->NewByteArray(w * h * 4);
  gEnv->SetByteArrayRegion(arr, 0, w * h * 4, reinterpret_cast<const jbyte *>(p));
  gEnv->CallStaticVoidMethod(gGfx, mUploadImage, (jint)num(ctx, argv[0]), w, h, arr);
  gEnv->DeleteLocalRef(arr);
  return JS_UNDEFINED;
}

// drawImage(id, dx, dy, dw, dh, tint, smooth)
JSValue n_drawImage(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  if (argc < 7) return JS_FALSE;
  jboolean had = gEnv->CallStaticBooleanMethod(gGfx, mDrawImage, (jint)num(ctx, argv[0]), (jfloat)num(ctx, argv[1]),
                             (jfloat)num(ctx, argv[2]), (jfloat)num(ctx, argv[3]),
                             (jfloat)num(ctx, argv[4]), (jint)(int64_t)num(ctx, argv[5]),
                             (jboolean)JS_ToBool(ctx, argv[6]));
  return JS_NewBool(ctx, had);
}

JSValue n_freeImage(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  if (argc < 1) return JS_UNDEFINED;
  gEnv->CallStaticVoidMethod(gGfx, mFreeImage, (jint)num(ctx, argv[0]));
  return JS_UNDEFINED;
}

// ---------------------------------------------------------------- audio/haptics

JSValue n_vibrate(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  gEnv->CallStaticVoidMethod(gGfx, mVibrate, (jint)(argc > 0 ? num(ctx, argv[0]) : 15));
  return JS_UNDEFINED;
}

// playPcm(float32Samples, sampleRate)
JSValue n_playPcm(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  const uint8_t *p; size_t n;
  if (argc < 2 || !bytesOf(ctx, argv[0], &p, &n)) return JS_UNDEFINED;
  int count = (int)(n / 4);
  jfloatArray arr = gEnv->NewFloatArray(count);
  gEnv->SetFloatArrayRegion(arr, 0, count, reinterpret_cast<const jfloat *>(p));
  gEnv->CallStaticVoidMethod(gGfx, mPlayPcm, arr, (jint)num(ctx, argv[1]));
  gEnv->DeleteLocalRef(arr);
  return JS_UNDEFINED;
}

// ---------------------------------------------------------------- storage

bool readWhole(const std::string &path, std::vector<uint8_t> &out);

JSValue n_readAsset(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  if (argc < 1 || !gAssets) return JS_NULL;
  const char *path = JS_ToCString(ctx, argv[0]);
  if (!path) return JS_NULL;
  std::string rel = path;
  JS_FreeCString(ctx, path);
  AAsset *a = AAssetManager_open(gAssets, rel.c_str(), AASSET_MODE_BUFFER);
  if (!a) {
    // Not bundled: fall back to <external files>/<path>, so an APK built
    // without art (CI) can still be given your own sprites with
    //   adb push mons /sdcard/Android/data/io.tamapoke.wear/files/
    if (gExternalDir.empty() || rel.find("..") != std::string::npos) return JS_NULL;
    std::vector<uint8_t> data;
    if (!readWhole(gExternalDir + "/" + rel, data)) return JS_NULL;
    return JS_NewArrayBufferCopy(ctx, data.data(), data.size());
  }
  const void *buf = AAsset_getBuffer(a);
  off_t len = AAsset_getLength(a);
  JSValue out = buf ? JS_NewArrayBufferCopy(ctx, static_cast<const uint8_t *>(buf), (size_t)len) : JS_NULL;
  AAsset_close(a);
  return out;
}

bool readWhole(const std::string &path, std::vector<uint8_t> &out) {
  FILE *f = fopen(path.c_str(), "rb");
  if (!f) return false;
  fseek(f, 0, SEEK_END);
  long len = ftell(f);
  fseek(f, 0, SEEK_SET);
  out.resize(len > 0 ? (size_t)len : 0);
  size_t got = len > 0 ? fread(out.data(), 1, (size_t)len, f) : 0;
  fclose(f);
  out.resize(got);
  return true;
}

// Atomic replace: a save cut off mid-write (watch dies, app killed) must
// leave the previous one intact.
bool writeWhole(const std::string &path, const uint8_t *p, size_t n) {
  std::string tmp = path + ".tmp";
  FILE *f = fopen(tmp.c_str(), "wb");
  if (!f) return false;
  bool ok = fwrite(p, 1, n, f) == n;
  ok = fflush(f) == 0 && ok;
  fsync(fileno(f));
  fclose(f);
  if (!ok) { unlink(tmp.c_str()); return false; }
  return rename(tmp.c_str(), path.c_str()) == 0;
}

JSValue n_readFile(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  if (argc < 1) return JS_NULL;
  const char *name = JS_ToCString(ctx, argv[0]);
  std::string path = safePath(name);
  if (name) JS_FreeCString(ctx, name);
  std::vector<uint8_t> data;
  if (!readWhole(path, data)) return JS_NULL;
  return JS_NewArrayBufferCopy(ctx, data.data(), data.size());
}

JSValue n_readText(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  if (argc < 1) return JS_NULL;
  const char *name = JS_ToCString(ctx, argv[0]);
  std::string path = safePath(name);
  if (name) JS_FreeCString(ctx, name);
  std::vector<uint8_t> data;
  if (!readWhole(path, data)) return JS_NULL;
  return JS_NewStringLen(ctx, reinterpret_cast<const char *>(data.data()), data.size());
}

JSValue n_writeFile(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  if (argc < 2) return JS_FALSE;
  const char *name = JS_ToCString(ctx, argv[0]);
  std::string path = safePath(name);
  if (name) JS_FreeCString(ctx, name);
  bool ok = false;
  if (JS_IsString(argv[1])) {
    size_t len = 0;
    const char *s = JS_ToCStringLen(ctx, &len, argv[1]);
    if (s) { ok = writeWhole(path, reinterpret_cast<const uint8_t *>(s), len); JS_FreeCString(ctx, s); }
  } else {
    const uint8_t *p; size_t n;
    if (bytesOf(ctx, argv[1], &p, &n)) ok = writeWhole(path, p, n);
  }
  return JS_NewBool(ctx, ok);
}

JSValue n_deleteFile(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  if (argc < 1) return JS_UNDEFINED;
  const char *name = JS_ToCString(ctx, argv[0]);
  std::string path = safePath(name);
  if (name) JS_FreeCString(ctx, name);
  unlink(path.c_str());
  return JS_UNDEFINED;
}

// listFiles(prefix) -> "\n"-joined names (without the js_ prefix)
JSValue n_listFiles(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  std::string prefix;
  if (argc > 0) {
    const char *s = JS_ToCString(ctx, argv[0]);
    if (s) { prefix = s; JS_FreeCString(ctx, s); }
  }
  std::string out;
  DIR *d = opendir(gFilesDir.c_str());
  if (d) {
    while (dirent *e = readdir(d)) {
      std::string n = e->d_name;
      if (n.rfind("js_", 0) != 0) continue;
      n = n.substr(3);
      if (n.size() > 4 && n.compare(n.size() - 4, 4, ".tmp") == 0) continue;
      if (n.rfind(prefix, 0) != 0) continue;
      if (!out.empty()) out += "\n";
      out += n;
    }
    closedir(d);
  }
  return JS_NewString(ctx, out.c_str());
}

// ---------------------------------------------------------------- misc

JSValue n_log(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  std::string line;
  for (int i = 0; i < argc; i++) {
    const char *s = JS_ToCString(ctx, argv[i]);
    if (i) line += " ";
    line += s ? s : "?";
    if (s) JS_FreeCString(ctx, s);
  }
  LOGI("%s", line.c_str());
  return JS_UNDEFINED;
}

JSValue n_now(JSContext *ctx, JSValueConst, int, JSValueConst *) {
  timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return JS_NewFloat64(ctx, ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6);
}

JSValue n_timezone(JSContext *ctx, JSValueConst, int, JSValueConst *) {
  return JS_NewString(ctx, gTimezone.c_str());
}

// ---------------------------------------------------------------- core extras

// The WASM build hands the save out as a pointer into its heap; natively
// that pointer is just this library's memory, so copy it into an
// ArrayBuffer in one call instead of emulating HEAPU8.
JSValue c_exportState(JSContext *ctx, JSValueConst, int, JSValueConst *) {
  int len = tp_export_state();
  return JS_NewUint8ArrayCopy(ctx, tp_export_ptr(), (size_t)(len > 0 ? len : 0));
}

JSValue c_importState(JSContext *ctx, JSValueConst, int argc, JSValueConst *argv) {
  const uint8_t *p; size_t n;
  if (argc < 1 || !bytesOf(ctx, argv[0], &p, &n)) return JS_UNDEFINED;
  tp_import_state(p, (int)n);
  return JS_UNDEFINED;
}

const JSCFunctionListEntry kHostFuncs[] = {
    JS_CFUNC_DEF("fillPath", 3, n_fillPath),
    JS_CFUNC_DEF("strokePath", 4, n_strokePath),
    JS_CFUNC_DEF("fillRect", 5, n_fillRect),
    JS_CFUNC_DEF("fillText", 8, n_fillText),
    JS_CFUNC_DEF("measureText", 3, n_measureText),
    JS_CFUNC_DEF("uploadImage", 4, n_uploadImage),
    JS_CFUNC_DEF("drawImage", 7, n_drawImage),
    JS_CFUNC_DEF("freeImage", 1, n_freeImage),
    JS_CFUNC_DEF("vibrate", 1, n_vibrate),
    JS_CFUNC_DEF("playPcm", 2, n_playPcm),
    JS_CFUNC_DEF("readAsset", 1, n_readAsset),
    JS_CFUNC_DEF("readFile", 1, n_readFile),
    JS_CFUNC_DEF("readText", 1, n_readText),
    JS_CFUNC_DEF("writeFile", 2, n_writeFile),
    JS_CFUNC_DEF("deleteFile", 1, n_deleteFile),
    JS_CFUNC_DEF("listFiles", 1, n_listFiles),
    JS_CFUNC_DEF("log", 1, n_log),
    JS_CFUNC_DEF("now", 0, n_now),
    JS_CFUNC_DEF("timezone", 0, n_timezone),
};

const JSCFunctionListEntry kCoreExtras[] = {
    JS_CFUNC_DEF("exportState", 0, c_exportState),
    JS_CFUNC_DEF("importState", 1, c_importState),
};

bool evalAsset(const char *path) {
  AAsset *a = AAssetManager_open(gAssets, path, AASSET_MODE_BUFFER);
  if (!a) { LOGE("missing script asset %s", path); return false; }
  std::string src(static_cast<const char *>(AAsset_getBuffer(a)), (size_t)AAsset_getLength(a));
  AAsset_close(a);
  JSValue r = JS_Eval(gCtx, src.c_str(), src.size(), path, JS_EVAL_TYPE_GLOBAL);
  bool ok = !JS_IsException(r);
  if (!ok) dumpException(gCtx);
  JS_FreeValue(gCtx, r);
  return ok;
}

// Calls globalThis[name](args...) if it exists.
void callGlobal(const char *name, int argc, JSValue *argv) {
  JSValue global = JS_GetGlobalObject(gCtx);
  JSValue fn = JS_GetPropertyStr(gCtx, global, name);
  if (JS_IsFunction(gCtx, fn)) {
    JSValue r = JS_Call(gCtx, fn, global, argc, argv);
    if (JS_IsException(r)) dumpException(gCtx);
    JS_FreeValue(gCtx, r);
  }
  JS_FreeValue(gCtx, fn);
  JS_FreeValue(gCtx, global);
}

} // namespace

// pet.cpp / battle.cpp raise sound effects through browser_glue.cpp's
// sfxPlay -> tp_js_on_sfx; on the web that is an EM_JS body calling
// Module.onSfx, here it is this.
void tp_js_on_sfx(int id) {
  if (!gCtx) return;
  JSValue arg = JS_NewInt32(gCtx, id);
  callGlobal("__onSfx", 1, &arg);
}

extern "C" {

JNIEXPORT jboolean JNICALL
Java_io_tamapoke_wear_Native_init(JNIEnv *env, jclass, jobject assetMgr, jstring filesDir,
                                  jstring externalDir, jstring tz, jobjectArray scripts) {
  gEnv = env;
  if (!gGfx) {
    jclass c = env->FindClass("io/tamapoke/wear/Gfx");
    gGfx = (jclass)env->NewGlobalRef(c);
    mFillPath = env->GetStaticMethodID(gGfx, "fillPath", "([FII)V");
    mStrokePath = env->GetStaticMethodID(gGfx, "strokePath", "([FIIF)V");
    mFillRect = env->GetStaticMethodID(gGfx, "fillRect", "(FFFFI)V");
    mFillText = env->GetStaticMethodID(gGfx, "fillText", "(Ljava/lang/String;FFIFZII)V");
    mMeasureText = env->GetStaticMethodID(gGfx, "measureText", "(Ljava/lang/String;FZ)F");
    mUploadImage = env->GetStaticMethodID(gGfx, "uploadImage", "(III[B)V");
    mDrawImage = env->GetStaticMethodID(gGfx, "drawImage", "(IFFFFIZ)Z");
    mFreeImage = env->GetStaticMethodID(gGfx, "freeImage", "(I)V");
    mVibrate = env->GetStaticMethodID(gGfx, "vibrate", "(I)V");
    mPlayPcm = env->GetStaticMethodID(gGfx, "playPcm", "([FI)V");
  }
  gAssets = AAssetManager_fromJava(env, assetMgr);
  {
    const char *s = env->GetStringUTFChars(filesDir, nullptr);
    gFilesDir = s;
    env->ReleaseStringUTFChars(filesDir, s);
    s = env->GetStringUTFChars(externalDir, nullptr);
    gExternalDir = s;
    env->ReleaseStringUTFChars(externalDir, s);
    s = env->GetStringUTFChars(tz, nullptr);
    gTimezone = s;
    env->ReleaseStringUTFChars(tz, s);
  }
  if (gCtx) return JNI_TRUE;  // already running (activity recreated)

  gRt = JS_NewRuntime();
  JS_SetMaxStackSize(gRt, 2 * 1024 * 1024);
  JS_SetMemoryLimit(gRt, 256 * 1024 * 1024);
  gCtx = JS_NewContext(gRt);

  JSValue global = JS_GetGlobalObject(gCtx);
  JSValue host = JS_NewObject(gCtx);
  JS_SetPropertyFunctionList(gCtx, host, kHostFuncs, sizeof(kHostFuncs) / sizeof(kHostFuncs[0]));
  JS_SetPropertyStr(gCtx, global, "__n", host);
  JSValue core = JS_NewObject(gCtx);
  tp_register_core(gCtx, core);
  JS_SetPropertyFunctionList(gCtx, core, kCoreExtras, sizeof(kCoreExtras) / sizeof(kCoreExtras[0]));
  JS_SetPropertyStr(gCtx, global, "__core", core);
  JS_FreeValue(gCtx, global);

  bool ok = true;
  int n = env->GetArrayLength(scripts);
  for (int i = 0; i < n && ok; i++) {
    jstring js = (jstring)env->GetObjectArrayElement(scripts, i);
    const char *p = env->GetStringUTFChars(js, nullptr);
    ok = evalAsset(p);
    env->ReleaseStringUTFChars(js, p);
    env->DeleteLocalRef(js);
  }
  runJobs();
  return ok ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT void JNICALL
Java_io_tamapoke_wear_Native_frame(JNIEnv *env, jclass, jdouble nowMs) {
  if (!gCtx) return;
  gEnv = env;
  JSValue arg = JS_NewFloat64(gCtx, nowMs);
  callGlobal("__frame", 1, &arg);
  runJobs();
}

// type: 0 down, 1 move, 2 up, 3 cancel -- coordinates in game space (466x466)
JNIEXPORT void JNICALL
Java_io_tamapoke_wear_Native_touch(JNIEnv *env, jclass, jint type, jfloat x, jfloat y) {
  if (!gCtx) return;
  gEnv = env;
  JSValue args[3] = {JS_NewInt32(gCtx, type), JS_NewFloat64(gCtx, x), JS_NewFloat64(gCtx, y)};
  callGlobal("__touch", 3, args);
  runJobs();
}

// Lifecycle / hardware events: "hidden", "visible", "rotary:<delta>" ...
JNIEXPORT void JNICALL
Java_io_tamapoke_wear_Native_event(JNIEnv *env, jclass, jstring name, jdouble value) {
  if (!gCtx) return;
  gEnv = env;
  const char *s = env->GetStringUTFChars(name, nullptr);
  JSValue args[2] = {JS_NewString(gCtx, s), JS_NewFloat64(gCtx, value)};
  env->ReleaseStringUTFChars(name, s);
  callGlobal("__event", 2, args);
  JS_FreeValue(gCtx, args[0]);
  runJobs();
}

} // extern "C"
