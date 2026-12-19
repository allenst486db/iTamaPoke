// A minimal browser, just big enough for iTamaPoke's web build.
//
// Wear OS has no WebView, so the game's own JS (copied unmodified from
// vendor/itamapoke/browser_ver/web) runs inside QuickJS instead, and this
// file stands in for the handful of browser APIs it touches: a 2D canvas
// (forwarded to Android's Canvas through __n.*), timers and
// requestAnimationFrame, pointer events, localStorage, a key/value
// IndexedDB, Web Audio buffer playback, navigator.vibrate and the
// emscripten Module the game's cwrap() calls expect (backed by __core.*,
// the natively compiled C++ game logic).
"use strict";

globalThis.window = globalThis;
globalThis.self = globalThis;

// ------------------------------------------------------------- console

globalThis.console = {
  log: (...a) => __n.log(...a.map(String)),
  info: (...a) => __n.log(...a.map(String)),
  debug: () => {},
  warn: (...a) => __n.log("[warn]", ...a.map(String)),
  error: (...a) => __n.log("[error]", ...a.map((x) => (x && x.stack) ? x + "\n" + x.stack : String(x))),
};

// ------------------------------------------------------------- time

const __t0 = __n.now();
globalThis.performance = { now: () => __n.now() - __t0 };

let __timerSeq = 1;
const __timers = new Map(); // id -> { at, fn, args, every }
globalThis.setTimeout = (fn, ms = 0, ...args) => {
  const id = __timerSeq++;
  __timers.set(id, { at: performance.now() + Math.max(0, +ms || 0), fn, args, every: 0 });
  return id;
};
globalThis.setInterval = (fn, ms = 0, ...args) => {
  const id = __timerSeq++;
  const every = Math.max(1, +ms || 0);
  __timers.set(id, { at: performance.now() + every, fn, args, every });
  return id;
};
globalThis.clearTimeout = globalThis.clearInterval = (id) => { __timers.delete(id); };
globalThis.queueMicrotask = globalThis.queueMicrotask || ((fn) => Promise.resolve().then(fn));

let __rafSeq = 1;
let __rafs = new Map();
globalThis.requestAnimationFrame = (cb) => { const id = __rafSeq++; __rafs.set(id, cb); return id; };
globalThis.cancelAnimationFrame = (id) => { __rafs.delete(id); };

function __runTimers(now) {
  // Snapshot: a callback may add/remove timers.
  const due = [];
  for (const [id, t] of __timers) if (t.at <= now) due.push([id, t]);
  due.sort((a, b) => a[1].at - b[1].at);
  for (const [id, t] of due) {
    if (!__timers.has(id)) continue;
    if (t.every) t.at = now + t.every; else __timers.delete(id);
    try { t.fn(...t.args); } catch (e) { console.error(e); }
  }
}

// Called by the native render loop once per vsync.
globalThis.__frame = (nativeNow) => {
  const now = performance.now();
  __runTimers(now);
  const cbs = __rafs;
  __rafs = new Map();
  for (const cb of cbs.values()) {
    try { cb(now); } catch (e) { console.error(e); }
  }
};

// ------------------------------------------------------------- colours

const __colorCache = new Map();
const __NAMED = { white: 0xffffffff, black: 0xff000000, transparent: 0, red: 0xffff0000 };
function __color(s) {
  if (typeof s === "number") return s;
  let c = __colorCache.get(s);
  if (c !== undefined) return c;
  const str = String(s).trim().toLowerCase();
  c = 0xff000000;
  let m;
  if (str[0] === "#") {
    let h = str.slice(1);
    if (h.length === 3 || h.length === 4) h = h.split("").map((ch) => ch + ch).join("");
    const v = parseInt(h.slice(0, 6), 16) >>> 0;
    const a = h.length === 8 ? parseInt(h.slice(6, 8), 16) : 255;
    c = ((a << 24) >>> 0) + v;
  } else if ((m = /^rgba?\(([^)]+)\)$/.exec(str))) {
    const p = m[1].split(/[\s,\/]+/).filter(Boolean).map(Number);
    const a = p.length > 3 ? Math.round(Math.max(0, Math.min(1, p[3])) * 255) : 255;
    c = ((a << 24) >>> 0) + ((p[0] & 255) << 16) + ((p[1] & 255) << 8) + (p[2] & 255);
  } else if (str in __NAMED) {
    c = __NAMED[str];
  }
  c = c >>> 0;
  __colorCache.set(s, c);
  return c;
}

// ------------------------------------------------------------- canvas

const __fontCache = new Map();
function __font(f) {
  let r = __fontCache.get(f);
  if (r) return r;
  const m = /(\d+(?:\.\d+)?)px/.exec(f);
  r = { size: m ? parseFloat(m[1]) : 10, bold: /\bbold\b|\b[6-9]00\b/.test(f) };
  __fontCache.set(f, r);
  return r;
}
const __ALIGN = { left: 0, start: 0, center: 1, right: 2, end: 2 };
const __BASE = { alphabetic: 0, middle: 1, top: 2, hanging: 2, bottom: 3, ideographic: 0 };

class ImageData {
  constructor(a, b, c) {
    if (typeof a === "number") { this.width = a; this.height = b; this.data = new Uint8ClampedArray(a * b * 4); }
    else { this.data = a; this.width = b; this.height = c !== undefined ? c : (a.length / 4 / b); }
    this._id = 0;
  }
}
globalThis.ImageData = ImageData;
let __imageSeq = 1;

class CanvasRenderingContext2D {
  constructor(canvas) {
    this.canvas = canvas;
    this._path = new Float32Array(256);
    this._len = 0;
    this._cx = 0; this._cy = 0; this._has = false;
    this._reset();
  }
  _reset() {
    this.fillStyle = "#000";
    this.strokeStyle = "#000";
    this.lineWidth = 1;
    this.font = "10px sans-serif";
    this.textAlign = "start";
    this.textBaseline = "alphabetic";
    this.imageSmoothingEnabled = true;
    this.globalCompositeOperation = "source-over";
    this.globalAlpha = 1;
  }
  _push(...v) {
    if (this._len + v.length > this._path.length) {
      const n = new Float32Array(this._path.length * 2 + v.length);
      n.set(this._path.subarray(0, this._len));
      this._path = n;
    }
    for (let i = 0; i < v.length; i++) this._path[this._len++] = v[i];
  }
  save() {} restore() {}
  beginPath() { this._len = 0; this._has = false; }
  moveTo(x, y) { this._push(0, x, y); this._cx = x; this._cy = y; this._has = true; }
  lineTo(x, y) {
    if (!this._has) return this.moveTo(x, y);
    this._push(1, x, y); this._cx = x; this._cy = y;
  }
  closePath() { this._push(4); }
  rect(x, y, w, h) { this.moveTo(x, y); this.lineTo(x + w, y); this.lineTo(x + w, y + h); this.lineTo(x, y + h); this.closePath(); }
  arc(x, y, r, a0, a1, ccw = false) {
    this._push(2, x, y, r, a0, a1, ccw ? 1 : 0);
    this._cx = x + r * Math.cos(a1); this._cy = y + r * Math.sin(a1); this._has = true;
  }
  ellipse(x, y, rx, ry, rot, a0, a1, ccw = false) {
    this._push(3, x, y, rx, ry, rot, a0, a1, ccw ? 1 : 0);
    this._cx = x + rx * Math.cos(a1); this._cy = y + ry * Math.sin(a1); this._has = true;
  }
  // Canvas arcTo (tangent arc between two lines) expressed as lineTo + arc,
  // since Android's Path.arcTo means something else.
  arcTo(x1, y1, x2, y2, r) {
    if (!this._has) this.moveTo(x1, y1);
    const x0 = this._cx, y0 = this._cy;
    let v1x = x0 - x1, v1y = y0 - y1, v2x = x2 - x1, v2y = y2 - y1;
    const l1 = Math.hypot(v1x, v1y), l2 = Math.hypot(v2x, v2y);
    if (r <= 0 || l1 < 1e-6 || l2 < 1e-6) return this.lineTo(x1, y1);
    v1x /= l1; v1y /= l1; v2x /= l2; v2y /= l2;
    const cross = v1x * v2y - v1y * v2x;
    if (Math.abs(cross) < 1e-6) return this.lineTo(x1, y1);
    const ang = Math.acos(Math.max(-1, Math.min(1, v1x * v2x + v1y * v2y)));
    const d = r / Math.tan(ang / 2);
    const t1x = x1 + v1x * d, t1y = y1 + v1y * d;
    const t2x = x1 + v2x * d, t2y = y1 + v2y * d;
    let bx = v1x + v2x, by = v1y + v2y;
    const bl = Math.hypot(bx, by); bx /= bl; by /= bl;
    const h = r / Math.sin(ang / 2);
    const cx = x1 + bx * h, cy = y1 + by * h;
    const s = Math.atan2(t1y - cy, t1x - cx), e = Math.atan2(t2y - cy, t2x - cx);
    let delta = e - s;
    while (delta > Math.PI) delta -= 2 * Math.PI;
    while (delta <= -Math.PI) delta += 2 * Math.PI;
    this.lineTo(t1x, t1y);
    this._push(2, cx, cy, r, s, e, delta < 0 ? 1 : 0);
    this._cx = t2x; this._cy = t2y;
  }
  _alpha(c) {
    if (this.globalAlpha >= 1) return c;
    const a = Math.round(((c >>> 24) & 255) * Math.max(0, this.globalAlpha));
    return (((a << 24) >>> 0) + (c & 0xffffff)) >>> 0;
  }
  fill() {
    if (!this.canvas._main || this._len === 0) return;
    __n.fillPath(this._path, this._len, this._alpha(__color(this.fillStyle)));
  }
  stroke() {
    if (!this.canvas._main || this._len === 0) return;
    __n.strokePath(this._path, this._len, this._alpha(__color(this.strokeStyle)), this.lineWidth);
  }
  fillRect(x, y, w, h) {
    if (!this.canvas._main) {
      // The only off-screen use: a solid "source-atop" fill over a sprite
      // frame to make its silhouette (ceremony.js drawSilhouette).
      if (this.globalCompositeOperation === "source-atop") this.canvas._tint = __color(this.fillStyle);
      return;
    }
    __n.fillRect(x, y, w, h, this._alpha(__color(this.fillStyle)));
  }
  strokeRect(x, y, w, h) { this.beginPath(); this.rect(x, y, w, h); this.stroke(); }
  clearRect() {}
  fillText(text, x, y) {
    if (!this.canvas._main) return;
    const f = __font(this.font);
    __n.fillText(String(text), x, y, this._alpha(__color(this.fillStyle)), f.size, f.bold,
      __ALIGN[this.textAlign] || 0, __BASE[this.textBaseline] || 0);
  }
  measureText(text) {
    const f = __font(this.font);
    return { width: __n.measureText(String(text), f.size, f.bold) };
  }
  putImageData(img, dx = 0, dy = 0) {
    this.canvas._img = img;
    this.canvas._tint = 0;
  }
  drawImage(src, dx, dy, dw, dh) {
    if (!this.canvas._main || !src) return;
    const img = src._img;
    if (!img) return;
    if (dw === undefined) { dw = img.width; dh = img.height; }
    const tint = src._tint || 0;
    if (img._id && __n.drawImage(img._id, dx, dy, dw, dh, tint, this.imageSmoothingEnabled)) return;
    if (!img._id) img._id = __imageSeq++;
    __n.uploadImage(img._id, img.width, img.height, img.data);
    __n.drawImage(img._id, dx, dy, dw, dh, tint, this.imageSmoothingEnabled);
  }
  createImageData(w, h) { return new ImageData(w, h); }
}

class FakeElement {
  constructor(tag, id) {
    this.tagName = (tag || "div").toUpperCase();
    this.id = id || "";
    this.textContent = "";
    this.style = {};
    this.value = "";
    this.files = [];
    this.content = "";
    this._listeners = {};
  }
  addEventListener(type, fn) { (this._listeners[type] = this._listeners[type] || []).push(fn); }
  removeEventListener(type, fn) {
    const l = this._listeners[type];
    if (l) this._listeners[type] = l.filter((f) => f !== fn);
  }
  _dispatch(type, ev) {
    const l = this._listeners[type];
    if (!l) return;
    for (const fn of l.slice()) { try { fn(ev); } catch (e) { console.error(e); } }
  }
  click() {}
  remove() {}
  appendChild() {}
  setAttribute() {}
}

class FakeCanvas extends FakeElement {
  constructor(main, id) {
    super("canvas", id);
    this._main = main;
    this._w = 466; this._h = 466;
    this._img = null; this._tint = 0;
    this._ctx = null;
  }
  get width() { return this._w; }
  set width(v) { this._w = v | 0; this._img = null; this._tint = 0; if (this._ctx) this._ctx._reset(); }
  get height() { return this._h; }
  set height(v) { this._h = v | 0; this._img = null; this._tint = 0; if (this._ctx) this._ctx._reset(); }
  getContext() { return this._ctx || (this._ctx = new CanvasRenderingContext2D(this)); }
  getBoundingClientRect() { return { left: 0, top: 0, width: 466, height: 466, right: 466, bottom: 466 }; }
}

const __mainCanvas = new FakeCanvas(true, "tp");
const __elements = new Map([["tp", __mainCanvas]]);

globalThis.document = new FakeElement("document");
Object.assign(document, {
  visibilityState: "visible",
  hidden: false,
  body: new FakeElement("body"),
  getElementById(id) {
    let e = __elements.get(id);
    if (!e) { e = new FakeElement("div", id); __elements.set(id, e); }
    return e;
  },
  querySelector() { return null; },
  createElement(tag) { return tag === "canvas" ? new FakeCanvas(false) : new FakeElement(tag); },
});
const __windowListeners = new FakeElement("window");
globalThis.addEventListener = (t, fn) => __windowListeners.addEventListener(t, fn);
globalThis.removeEventListener = (t, fn) => __windowListeners.removeEventListener(t, fn);
globalThis.location = { reload() { __n.log("[platform] reload requested (ignored)"); }, href: "app://itamapoke/" };
globalThis.alert = (m) => __n.log("[alert]", String(m));
globalThis.confirm = () => false;

// Native input: 0 down, 1 move, 2 up, 3 cancel, in 466x466 game space.
const __TOUCH = ["pointerdown", "pointermove", "pointerup", "pointercancel"];
globalThis.__touch = (type, x, y) => {
  const ev = { clientX: x, clientY: y, pointerId: 1, isPrimary: true, preventDefault() {}, stopPropagation() {} };
  __mainCanvas._dispatch(__TOUCH[type], ev);
};

globalThis.__event = (name, value) => {
  if (name === "hidden" || name === "visible") {
    document.visibilityState = name;
    document.hidden = name === "hidden";
    document._dispatch("visibilitychange", {});
    if (name === "hidden") __windowListeners._dispatch("pagehide", {});
  } else if (name === "rotary") {
    // Bezel/crown: page sideways like a swipe, but only where a swipe would
    // be accepted (never mid-minigame or over an open dialog).
    try {
      if (typeof swipeAllowed === "function" && swipeAllowed() && typeof onSwipe === "function") onSwipe(value > 0 ? 1 : -1);
    } catch (e) { console.error(e); }
  }
};

// ------------------------------------------------------------- navigator

globalThis.navigator = {
  userAgent: "iTamaPoke-WearOS",
  language: "es",
  vibrate(ms) { __n.vibrate(Array.isArray(ms) ? (ms[0] || 15) : (ms || 15)); return true; },
};

globalThis.Intl = globalThis.Intl || {
  DateTimeFormat() { return { resolvedOptions: () => ({ timeZone: __n.timezone() }) }; },
};

// ------------------------------------------------------------- storage

globalThis.localStorage = {
  getItem(k) { const v = __n.readText("ls_" + k); return v === null ? null : v; },
  setItem(k, v) { __n.writeFile("ls_" + k, String(v)); },
  removeItem(k) { __n.deleteFile("ls_" + k); },
};

// Key/value IndexedDB over plain files. Sprite lookups in the asset store
// are answered from the APK's own assets/mons/ first -- that is the watch
// equivalent of the web build's "Load sprites…" picker.
function __idbFile(db, store, key, kind) {
  return `idb_${db}_${store}_${String(key)}.${kind}`;
}
function __idbGet(db, store, key) {
  if (db === "itamapoke-assets") {
    const a = __n.readAsset("mons/" + key);
    if (a) return a;
  }
  const b = __n.readFile(__idbFile(db, store, key, "b"));
  if (b !== null) return b;
  return __n.readText(__idbFile(db, store, key, "s"));
}
function __idbKeys(db, store) {
  const prefix = `idb_${db}_${store}_`;
  const raw = __n.listFiles(prefix);
  if (!raw) return [];
  return raw.split("\n").map((n) => n.slice(prefix.length).replace(/\.[bs]$/, ""));
}

class FakeRequest { constructor() { this.result = undefined; this.error = null; this.onsuccess = null; this.onerror = null; } }

class FakeStore {
  constructor(tx, name) { this._tx = tx; this._name = name; }
  _op(fn) {
    const req = new FakeRequest();
    this._tx._pending++;
    Promise.resolve().then(() => {
      try { req.result = fn(); if (req.onsuccess) req.onsuccess({ target: req }); }
      catch (e) { req.error = e; if (req.onerror) req.onerror({ target: req }); }
      this._tx._done();
    });
    return req;
  }
  get(key) { return this._op(() => { const v = __idbGet(this._tx._db, this._name, key); return v === null ? undefined : v; }); }
  put(value, key) {
    return this._op(() => {
      const db = this._tx._db, st = this._name;
      if (typeof value === "string") {
        __n.deleteFile(__idbFile(db, st, key, "b"));
        __n.writeFile(__idbFile(db, st, key, "s"), value);
      } else {
        __n.deleteFile(__idbFile(db, st, key, "s"));
        __n.writeFile(__idbFile(db, st, key, "b"), value);
      }
      return key;
    });
  }
  delete(key) {
    return this._op(() => {
      __n.deleteFile(__idbFile(this._tx._db, this._name, key, "b"));
      __n.deleteFile(__idbFile(this._tx._db, this._name, key, "s"));
    });
  }
  count() { return this._op(() => __idbKeys(this._tx._db, this._name).length); }
  getAllKeys() { return this._op(() => __idbKeys(this._tx._db, this._name)); }
}

class FakeTx {
  constructor(db) {
    this._db = db; this._pending = 0; this._finished = false;
    this.oncomplete = null; this.onerror = null; this.error = null;
    // A transaction that never gets a request still completes.
    Promise.resolve().then(() => Promise.resolve()).then(() => { if (this._pending === 0) this._finish(); });
  }
  objectStore(name) { return new FakeStore(this, name); }
  _done() { if (--this._pending === 0) Promise.resolve().then(() => { if (this._pending === 0) this._finish(); }); }
  _finish() { if (this._finished) return; this._finished = true; if (this.oncomplete) this.oncomplete({ target: this }); }
}

class FakeDb {
  constructor(name) { this.name = name; }
  createObjectStore() { return {}; }
  transaction(store, mode) { return new FakeTx(this.name); }
  close() {}
}

globalThis.indexedDB = {
  open(name) {
    const req = new FakeRequest();
    Promise.resolve().then(() => {
      req.result = new FakeDb(name);
      if (req.onsuccess) req.onsuccess({ target: req });
    });
    return req;
  },
};

// ------------------------------------------------------------- audio

class FakeAudioBuffer {
  constructor(ch, len, rate) { this.numberOfChannels = ch; this.length = len; this.sampleRate = rate; this.duration = len / rate; this._data = new Float32Array(len); }
  copyToChannel(src, ch) { if (ch === 0) this._data.set(src.subarray ? src.subarray(0, this.length) : src); }
  getChannelData() { return this._data; }
}
class FakeAudioContext {
  constructor() { this.state = "running"; this.destination = {}; this.sampleRate = 16000; }
  get currentTime() { return performance.now() / 1000; }
  resume() { this.state = "running"; return Promise.resolve(); }
  createBuffer(ch, len, rate) { return new FakeAudioBuffer(ch, len, rate); }
  createBufferSource() {
    return {
      buffer: null, onended: null,
      connect() {},
      start() {
        if (!this.buffer) return;
        __n.playPcm(this.buffer._data, this.buffer.sampleRate);
        const done = this.onended;
        if (done) setTimeout(() => done(), this.buffer.duration * 1000);
      },
      stop() {},
    };
  }
  decodeAudioData() { return Promise.reject(new Error("decodeAudioData unsupported")); }
}
globalThis.AudioContext = FakeAudioContext;

// ------------------------------------------------------------- emscripten module

globalThis.createTPCore = (opts = {}) => {
  const mod = {
    onSfx: opts.onSfx,
    HEAPU8: null,
    _malloc() { return 0; },
    _free() {},
    cwrap(name) {
      const f = __core[name];
      if (!f) throw new Error("no core export " + name);
      return f;
    },
    ccall(name, ret, types, args) {
      const f = __core[name];
      if (!f) throw new Error("no core export " + name);
      return f(...(args || []));
    },
  };
  for (const k of Object.getOwnPropertyNames(__core)) mod["_" + k] = __core[k];
  globalThis.__onSfx = (id) => { if (mod.onSfx) mod.onSfx(id); };
  return Promise.resolve(mod);
};
