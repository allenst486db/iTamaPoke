package io.tamapoke.wear

import android.content.res.AssetManager

/** JNI surface of libtamapoke.so (app/src/main/cpp/host.cpp). Game thread only. */
object Native {
    init { System.loadLibrary("tamapoke") }

    @JvmStatic external fun init(assets: AssetManager, filesDir: String, externalDir: String, timezone: String, scripts: Array<String>): Boolean
    @JvmStatic external fun frame(nowMs: Double)
    /** type: 0 down, 1 move, 2 up, 3 cancel; x/y in 466x466 game space. */
    @JvmStatic external fun touch(type: Int, x: Float, y: Float)
    @JvmStatic external fun event(name: String, value: Double)

    /** Load order mirrors browser_ver/web/index.html, with the platform shim first. */
    val SCRIPTS = arrayOf(
        "web/platform.js",
        "game/sprites.js",
        "game/thumbs.js",
        "game/icons.js",
        "game/scene.js",
        "game/behaviour.js",
        "game/audio.js",
        "game/minigames.js",
        "game/dexentry.js",
        "game/cry.js",
        "game/dex.js",
        "game/battle.js",
        "game/card.js",
        "game/expedition.js",
        "game/ceremony.js",
        "game/main.js",
        "web/post.js",
    )
}
