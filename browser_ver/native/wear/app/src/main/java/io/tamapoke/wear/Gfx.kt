package io.tamapoke.wear

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.PorterDuffColorFilter
import android.graphics.RectF
import android.graphics.Typeface
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import kotlin.math.PI

/**
 * The Android side of platform.js's canvas: every call here comes from
 * host.cpp on the game thread, while GameView has [canvas] locked for the
 * current frame (already scaled to the game's 466x466 space).
 */
object Gfx {
    @JvmStatic var canvas: Canvas? = null
    /** Game-to-device scale and offset of the current frame (see GameView). */
    var scale = 1f
    var offX = 0f
    var offY = 0f

    private lateinit var vibrator: Vibrator
    private val mainHandler = Handler(Looper.getMainLooper())

    fun init(context: Context) {
        vibrator = if (android.os.Build.VERSION.SDK_INT >= 31) {
            (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
        }
    }

    // ------------------------------------------------------------ paths

    private val path = Path()
    private val oval = RectF()
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.BUTT
        strokeJoin = Paint.Join.MITER
    }
    private val rectPaint = Paint().apply { style = Paint.Style.FILL }

    private const val TWO_PI = 2.0 * PI

    /** Canvas arc() sweep rules -> Android degrees. */
    private fun sweepDeg(a0: Float, a1: Float, ccw: Boolean): Float {
        val d = (a1 - a0).toDouble()
        val sweep = if (!ccw) {
            if (d >= TWO_PI) TWO_PI else ((d % TWO_PI) + TWO_PI) % TWO_PI
        } else {
            if (-d >= TWO_PI) -TWO_PI else -((((-d) % TWO_PI) + TWO_PI) % TWO_PI)
        }
        return Math.toDegrees(sweep).toFloat()
    }

    private fun addArc(cx: Float, cy: Float, rx: Float, ry: Float, a0: Float, a1: Float, ccw: Boolean) {
        oval.set(cx - rx, cy - ry, cx + rx, cy + ry)
        val start = Math.toDegrees(a0.toDouble()).toFloat()
        val sweep = sweepDeg(a0, a1, ccw)
        if (kotlin.math.abs(sweep) >= 359.9f) {
            // Android drops a 360-degree arcTo; split it in two halves.
            val half = sweep / 2f
            path.arcTo(oval, start, half, false)
            path.arcTo(oval, start + half, half, false)
        } else {
            path.arcTo(oval, start, sweep, false)
        }
    }

    private fun buildPath(c: FloatArray, n: Int) {
        path.reset()
        var i = 0
        while (i < n) {
            when (c[i].toInt()) {
                0 -> { path.moveTo(c[i + 1], c[i + 2]); i += 3 }
                1 -> { path.lineTo(c[i + 1], c[i + 2]); i += 3 }
                2 -> { addArc(c[i + 1], c[i + 2], c[i + 3], c[i + 3], c[i + 4], c[i + 5], c[i + 6] != 0f); i += 7 }
                3 -> { addArc(c[i + 1], c[i + 2], c[i + 3], c[i + 4], c[i + 6], c[i + 7], c[i + 8] != 0f); i += 9 }
                4 -> { path.close(); i += 1 }
                else -> return
            }
        }
    }

    @JvmStatic fun fillPath(cmds: FloatArray, n: Int, color: Int) {
        val cv = canvas ?: return
        buildPath(cmds, n)
        fillPaint.color = color
        cv.drawPath(path, fillPaint)
    }

    @JvmStatic fun strokePath(cmds: FloatArray, n: Int, color: Int, width: Float) {
        val cv = canvas ?: return
        buildPath(cmds, n)
        strokePaint.color = color
        strokePaint.strokeWidth = width
        cv.drawPath(path, strokePaint)
    }

    @JvmStatic fun fillRect(x: Float, y: Float, w: Float, h: Float, color: Int) {
        val cv = canvas ?: return
        rectPaint.color = color
        // Snap edges to the device pixel grid: the scene's sky is drawn as
        // many thin bands, and unsnapped they leave hairline seams once
        // 466 is scaled to the watch's real resolution.
        val s = scale
        cv.drawRect(
            (Math.round(x * s + offX) - offX) / s,
            (Math.round(y * s + offY) - offY) / s,
            (Math.round((x + w) * s + offX) - offX) / s,
            (Math.round((y + h) * s + offY) - offY) / s,
            rectPaint,
        )
    }

    // ------------------------------------------------------------ text

    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val mono = Typeface.MONOSPACE
    private val monoBold = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)

    private fun setFont(size: Float, bold: Boolean) {
        textPaint.textSize = size
        textPaint.typeface = if (bold) monoBold else mono
        // Android's mono fallback has no real bold for every glyph; fake it.
        textPaint.isFakeBoldText = false
    }

    @JvmStatic fun fillText(s: String, x: Float, y: Float, color: Int, size: Float, bold: Boolean, align: Int, baseline: Int) {
        val cv = canvas ?: return
        setFont(size, bold)
        textPaint.color = color
        textPaint.textAlign = when (align) {
            1 -> Paint.Align.CENTER
            2 -> Paint.Align.RIGHT
            else -> Paint.Align.LEFT
        }
        val fm = textPaint.fontMetrics
        val by = when (baseline) {
            1 -> y - (fm.ascent + fm.descent) / 2f // middle
            2 -> y - fm.ascent                      // top
            3 -> y - fm.descent                     // bottom
            else -> y                               // alphabetic
        }
        cv.drawText(s, x, by, textPaint)
    }

    @JvmStatic fun measureText(s: String, size: Float, bold: Boolean): Float {
        setFont(size, bold)
        return textPaint.measureText(s)
    }

    // ------------------------------------------------------------ images

    private const val MAX_IMAGES = 700
    private val images = object : LinkedHashMap<Int, Bitmap>(256, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Int, Bitmap>): Boolean {
            if (size > MAX_IMAGES) { eldest.value.recycle(); return true }
            return false
        }
    }
    private val imgPaint = Paint()
    private val dst = RectF()
    private val tintCache = HashMap<Int, PorterDuffColorFilter>()

    @JvmStatic fun uploadImage(id: Int, w: Int, h: Int, rgba: ByteArray) {
        val px = IntArray(w * h)
        var j = 0
        for (i in 0 until w * h) {
            val r = rgba[j].toInt() and 255
            val g = rgba[j + 1].toInt() and 255
            val b = rgba[j + 2].toInt() and 255
            val a = rgba[j + 3].toInt() and 255
            px[i] = (a shl 24) or (r shl 16) or (g shl 8) or b
            j += 4
        }
        val bmp = Bitmap.createBitmap(px, w, h, Bitmap.Config.ARGB_8888)
        images.remove(id)?.recycle()
        images[id] = bmp
    }

    @JvmStatic fun drawImage(id: Int, dx: Float, dy: Float, dw: Float, dh: Float, tint: Int, smooth: Boolean): Boolean {
        val bmp = images[id] ?: return false
        val cv = canvas ?: return true
        imgPaint.isFilterBitmap = smooth
        imgPaint.colorFilter = if (tint != 0) {
            tintCache.getOrPut(tint) { PorterDuffColorFilter(tint, PorterDuff.Mode.SRC_IN) }
        } else null
        dst.set(dx, dy, dx + dw, dy + dh)
        cv.drawBitmap(bmp, null, dst, imgPaint)
        return true
    }

    @JvmStatic fun freeImage(id: Int) {
        images.remove(id)?.recycle()
    }

    // ------------------------------------------------------------ haptics / sound

    @JvmStatic fun vibrate(ms: Int) {
        if (!::vibrator.isInitialized || !vibrator.hasVibrator()) return
        vibrator.vibrate(VibrationEffect.createOneShot(ms.coerceIn(5, 500).toLong(), VibrationEffect.DEFAULT_AMPLITUDE))
    }

    private var liveTracks = 0

    @JvmStatic fun playPcm(samples: FloatArray, rate: Int) {
        if (samples.isEmpty() || liveTracks >= 4) return
        try {
            val bytes = samples.size * 4
            val track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_GAME)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
                        .setSampleRate(rate)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build()
                )
                .setTransferMode(AudioTrack.MODE_STATIC)
                .setBufferSizeInBytes(bytes)
                .build()
            track.write(samples, 0, samples.size, AudioTrack.WRITE_BLOCKING)
            track.play()
            liveTracks++
            val ms = samples.size * 1000L / rate + 150
            mainHandler.postDelayed({
                try { track.stop() } catch (_: Exception) {}
                track.release()
                liveTracks--
            }, ms)
        } catch (_: Exception) {
            // No speaker / audio policy refused: sound is optional.
        }
    }

    fun clear(cv: Canvas) = cv.drawColor(Color.BLACK)
}
