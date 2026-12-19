package io.tamapoke.wear

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Choreographer
import android.view.InputDevice
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.ViewConfiguration
import java.util.TimeZone
import kotlin.math.abs
import kotlin.math.min

/**
 * One process-wide game thread: owns the QuickJS runtime, the JNI env the
 * native host calls back through, and the per-vsync frame loop.
 */
object GameThread {
    private const val TAG = "iTamaPoke"
    const val SIZE = 466f

    lateinit var handler: Handler
        private set
    @Volatile var started = false
        private set
    @Volatile var initOk = false

    fun start(context: Context) {
        if (started) return
        started = true
        val app = context.applicationContext
        Gfx.init(app)
        val ready = Object()
        // QuickJS recursion + the game's draw code want more than the
        // default thread stack.
        val t = Thread(null, {
            Looper.prepare()
            handler = Handler(Looper.myLooper()!!)
            synchronized(ready) { (ready as Object).notifyAll() }
            initOk = Native.init(app.assets, app.filesDir.absolutePath, app.getExternalFilesDir(null)?.absolutePath ?: "", TimeZone.getDefault().id, Native.SCRIPTS)
            if (!initOk) Log.e(TAG, "script load failed -- see JS exception above")
            Looper.loop()
        }, "tamapoke-game", 16L * 1024 * 1024)
        synchronized(ready) {
            t.start()
            while (!::handler.isInitialized) (ready as Object).wait()
        }
    }
}

@SuppressLint("ViewConstructor")
class GameView(context: Context) : SurfaceView(context), SurfaceHolder.Callback {
    private var holderReady = false
    @Volatile private var running = false
    private var surfaceW = 0
    private var surfaceH = 0
    private var rotaryAcc = 0f
    private var lastFrameNs = 0L

    init {
        holder.addCallback(this)
        isFocusable = true
        isFocusableInTouchMode = true
    }

    // ------------------------------------------------------------ frame loop

    private val frameCallback = object : Choreographer.FrameCallback {
        override fun doFrame(frameTimeNanos: Long) {
            if (!running) return
            // 30 fps cap: plenty for pixel art, and roughly halves the CPU
            // (and battery) cost on the watch.
            if (frameTimeNanos - lastFrameNs >= 30_000_000L) {
                lastFrameNs = frameTimeNanos
                drawFrame()
            }
            Choreographer.getInstance().postFrameCallback(this)
        }
    }

    private fun drawFrame() {
        if (!holderReady || surfaceW == 0) return
        val cv = try { holder.lockHardwareCanvas() } catch (e: Exception) { null } ?: return
        try {
            Gfx.clear(cv)
            val s = min(surfaceW, surfaceH) / GameThread.SIZE
            cv.save()
            Gfx.scale = s
            Gfx.offX = (surfaceW - GameThread.SIZE * s) / 2f
            Gfx.offY = (surfaceH - GameThread.SIZE * s) / 2f
            cv.translate(Gfx.offX, Gfx.offY)
            cv.scale(s, s)
            Gfx.canvas = cv
            Native.frame(System.nanoTime() / 1e6)
            Gfx.canvas = null
            cv.restore()
        } finally {
            holder.unlockCanvasAndPost(cv)
        }
    }

    fun resume() {
        GameThread.handler.post {
            Native.event("visible", 0.0)
            if (!running) {
                running = true
                Choreographer.getInstance().postFrameCallback(frameCallback)
            }
        }
    }

    fun pause() {
        GameThread.handler.post {
            running = false
            Choreographer.getInstance().removeFrameCallback(frameCallback)
            // Saves the game (main.js listens for visibilitychange/pagehide).
            Native.event("hidden", 0.0)
        }
    }

    override fun surfaceCreated(h: SurfaceHolder) {}

    override fun surfaceChanged(h: SurfaceHolder, format: Int, width: Int, height: Int) {
        GameThread.handler.post {
            surfaceW = width
            surfaceH = height
            holderReady = true
        }
    }

    override fun surfaceDestroyed(h: SurfaceHolder) {
        // Block until the game thread lets go of the surface.
        val done = Object()
        var flag = false
        GameThread.handler.post {
            holderReady = false
            synchronized(done) { flag = true; done.notifyAll() }
        }
        synchronized(done) { while (!flag) done.wait(500) }
    }

    // ------------------------------------------------------------ input

    private fun toGame(v: Float, extent: Int): Float {
        val s = min(surfaceW, surfaceH) / GameThread.SIZE
        val off = (extent - GameThread.SIZE * s) / 2f
        return (v - off) / s
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        val type = when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> 0
            MotionEvent.ACTION_MOVE -> 1
            MotionEvent.ACTION_UP -> 2
            MotionEvent.ACTION_CANCEL -> 3
            else -> return true
        }
        val x = toGame(e.x, width)
        val y = toGame(e.y, height)
        GameThread.handler.post { Native.touch(type, x, y) }
        return true
    }

    /** Rotating bezel / crown turns pages, like a sideways swipe. */
    override fun onGenericMotionEvent(e: MotionEvent): Boolean {
        if (e.action == MotionEvent.ACTION_SCROLL && e.isFromSource(InputDevice.SOURCE_ROTARY_ENCODER)) {
            val delta = -e.getAxisValue(MotionEvent.AXIS_SCROLL) *
                ViewConfiguration.get(context).scaledVerticalScrollFactor
            rotaryAcc += delta
            if (abs(rotaryAcc) >= 60f) {
                val dir = if (rotaryAcc > 0) -1.0 else 1.0 // clockwise = next page (swipe left)
                rotaryAcc = 0f
                GameThread.handler.post { Native.event("rotary", dir) }
            }
            return true
        }
        return super.onGenericMotionEvent(e)
    }
}
