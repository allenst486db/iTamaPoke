package io.tamapoke.wear

import android.app.Activity
import android.os.Bundle
import android.view.WindowManager

class MainActivity : Activity() {
    private lateinit var view: GameView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        GameThread.start(this)
        view = GameView(this)
        setContentView(view)
        view.requestFocus()
    }

    override fun onResume() {
        super.onResume()
        // Keep the screen on while a minigame/battle is being played; the
        // watch's own timeout still applies once the app is left.
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        view.resume()
    }

    override fun onPause() {
        view.pause()
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        super.onPause()
    }
}
