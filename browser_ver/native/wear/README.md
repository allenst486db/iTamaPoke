# Wear OS: `wear/`

The game on a Wear OS watch (built and tested on a Galaxy Watch7, Wear OS 6,
and the Wear OS 5 emulator). For **your own watch only** -- see the root
`LICENSE`.

## Why this is not a WebView shell

Wear OS ships no WebView, so the `android/` shell cannot run on a watch
(it installs, then has nothing to render with). Instead this app runs the
**same, unmodified** `browser_ver/web/*.js` inside an embedded
[QuickJS-ng](https://github.com/quickjs-ng/quickjs) interpreter:

| Browser build | Watch build |
|---|---|
| `upstream-expanded/` + `browser_ver/core/` → WASM (`build.sh`) | the same files → `libtamapoke.so` (NDK) |
| `Module.cwrap("tp_x")` → WASM export | → `__core.tp_x`, generated from every `EMSCRIPTEN_KEEPALIVE` by `tools/gen_bindings.py` at build time |
| `<canvas>` 2D | `assets/web/platform.js` → `Gfx.kt` (Android `Canvas`) |
| IndexedDB (save, sprites), localStorage | files in the app's private storage |
| Web Audio buffers (`audio.js`'s chip-tune synth) | `AudioTrack` |
| `navigator.vibrate` | `Vibrator` |
| pointer events | the watch touchscreen, scaled to 466x466 |

`platform.js` is the only "port" of the UI: a small browser stand-in, so a
fix in `web/` reaches the watch with no change here. `post.js` swaps the two
helpers in `main.js` that move the save through `HEAPU8` for a direct
byte-array call. The game draws in its own 466x466 space -- the original
round AMOLED board -- which a round watch shows as-is, just scaled.

On the watch: the rotating bezel/crown turns pages like a sideways swipe.
Swipe-to-dismiss is turned off because the game itself uses sideways swipes
(Pokédex, stat card), so leave the app with the watch's buttons. Rendering is
capped at 30 fps to save battery.

## Sprites

Like the other builds, nothing here contains creature art, and CI refuses to
publish an APK that does. Two ways to give the watch your own `mons/` files:

- **Local build**: whatever `p###.bin` / `ps###.bin` / `thumbs.bin` you have in
  `Resources/mons/` (the same folder the iOS build uses, filled by
  `Scripts/fetch_sprites.sh` and the pack scripts) is bundled into the APK
  you build yourself.
- **CI-built APK**: push the folder onto the watch after installing:

  ```bash
  adb push mons /sdcard/Android/data/io.tamapoke.wear/files/
  ```

  Bundled files win; anything missing is looked up there.

Cries and dex-entry text are not wired up on the watch yet (no
`decodeAudioData`; no file picker).

## Building

Needs the Android SDK + NDK, CMake, JDK 17 and Python 3 (for the bindings
generator). QuickJS-ng is downloaded by CMake at configure time (pinned
tag + SHA-256), not vendored.

```bash
cd browser_ver/native/wear
gradle assembleDebug        # Gradle 8.13+; or open the folder in Android Studio
```

Your local SDK may carry a different NDK/CMake than AGP's defaults:
`-Ptp.ndkVersion=<installed version>` / `-Ptp.cmakeVersion=<version>` pick
yours.

## Installing on the watch

1. Watch: Settings → About watch → Software → tap *Software version* 5 times.
2. Settings → Developer options → **Wireless debugging** on → *Pair new device*.
3. On the computer, with the code and pairing address the watch shows:

   ```bash
   adb pair <ip>:<pairing-port> <code>
   adb connect <ip>:<port>          # the address on the Wireless debugging screen
   adb install -r app/build/outputs/apk/debug/app-debug.apk
   ```

If the computer and the watch are on different subnets, `adb` can't find the
watch by mDNS -- use the addresses shown on the watch, as above.
