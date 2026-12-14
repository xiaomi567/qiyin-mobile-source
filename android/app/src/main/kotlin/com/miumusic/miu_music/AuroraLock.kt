package com.miumusic.miu_music

import android.content.Context
import android.graphics.BlurMaskFilter
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Shader
import android.media.audiofx.Visualizer
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Choreographer
import android.view.View
import io.flutter.plugin.common.EventChannel
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * 流光锁屏的数据总线。
 *
 * levels：8 段频段能量（0..1），由 [MiuVisualizer] 从系统 Visualizer 的 FFT 里算出来；
 * energy：整体律动强度，UI 用它驱动振幅 / 亮度 / 缩放；
 * live：原生频谱真的拿到了数据（部分 ROM 会关闭 Visualizer，返回全零），
 *       为 false 时 [AuroraView] 用呼吸曲线自己动，保证「流光一直在流」。
 */
object AuroraBus {
    @Volatile
    var levels = FloatArray(8)

    @Volatile
    var energy = 0f

    @Volatile
    var live = false

    /** 锁屏上滑进入 App 时回调（由 MainActivity 注入，用于「一镜到底」衔接）。 */
    @Volatile
    var onEnter: (() -> Unit)? = null

    /**
     * 锁屏页在显示时置 true：此刻 Flutter 侧在后台，频谱没必要再 30fps
     * 跨语言推过去（那是最费电的一段）。锁屏上的律动直接读 [energy] 字段，
     * 不经过 EventChannel，所以观感完全不受影响。
     */
    @Volatile
    var sinkMuted = false

    fun reset() {
        levels = FloatArray(8)
        energy = 0f
        live = false
    }
}

/**
 * 系统频谱采集（Visualizer）。
 *
 * 用 just_audio 的 audioSessionId 绑定自己这条音频流，不需要录音权限，
 * 也不会触发任何厂商的悬浮窗 / 后台弹窗管控，只声明 MODIFY_AUDIO_SETTINGS。
 */
class MiuVisualizer private constructor() {

    companion object {
        val instance = MiuVisualizer()

        @Volatile
        var sink: EventChannel.EventSink? = null
    }

    private val main = Handler(Looper.getMainLooper())
    private var viz: Visualizer? = null
    private var zeroFrames = 0
    private var lastPush = 0L
    private val out = FloatArray(8)

    @Synchronized
    fun attach(sessionId: Int) {
        release()
        if (sessionId <= 0) return
        try {
            val v = Visualizer(sessionId)
            val range = Visualizer.getCaptureSizeRange()
            v.captureSize = range[1].coerceAtMost(1024)
            v.setDataCaptureListener(
                object : Visualizer.OnDataCaptureListener {
                    override fun onWaveFormDataCapture(
                        visualizer: Visualizer?,
                        waveform: ByteArray?,
                        samplingRate: Int
                    ) {
                    }

                    override fun onFftDataCapture(
                        visualizer: Visualizer?,
                        fft: ByteArray?,
                        samplingRate: Int
                    ) {
                        if (fft != null) onFft(fft)
                    }
                },
                Visualizer.getMaxCaptureRate() / 2,
                false,
                true
            )
            v.enabled = true
            viz = v
        } catch (_: Throwable) {
            AuroraBus.live = false
        }
    }

    @Synchronized
    fun release() {
        try {
            viz?.enabled = false
            viz?.release()
        } catch (_: Throwable) {
        }
        viz = null
        zeroFrames = 0
        AuroraBus.live = false
    }

    private fun onFft(fft: ByteArray) {
        val n = fft.size / 2
        if (n < 8) return
        var sum = 0f
        var peak = 0f
        // 8 段对数分箱：低频窄、高频宽，视觉上更接近「鼓点在左下、镲片在右上」
        val edge = intArrayOf(1, 3, 6, 12, 22, 40, 70, n - 1)
        for (b in 0 until 8) {
            val from = edge[b]
            val to = (if (b + 1 < 8) edge[b + 1] else n).coerceAtLeast(from + 1)
            var m = 0f
            var k = from
            while (k < to && k + 1 < fft.size) {
                val re = fft[k * 2].toFloat()
                val im = fft[k * 2 + 1].toFloat()
                val mag = sqrt(re * re + im * im) / 110f
                if (mag > m) m = mag
                k++
            }
            // 高频天生能量低，补一点提升系数，不然右半边永远是平的
            val gain = 1.0f + b * 0.16f
            val v = (m * gain).coerceIn(0f, 1f)
            val cur = AuroraBus.levels
            // 快起慢落（打击感）：新值直接顶上，回落走 0.72 衰减
            cur[b] = if (v > cur[b]) v else cur[b] * 0.72f + v * 0.28f
            sum += cur[b]
            if (cur[b] > peak) peak = cur[b]
        }
        AuroraBus.energy = (sum / 8f).coerceIn(0f, 1f)
        if (peak < 0.01f) {
            // 连续 90 帧全零：这台机器的 Visualizer 被关了，交给呼吸曲线兜底
            if (++zeroFrames > 90) AuroraBus.live = false
        } else {
            zeroFrames = 0
            AuroraBus.live = true
        }

        // 30fps 推给 Flutter，避免每秒 60 次跨语言调用；锁屏显示时直接不推
        if (AuroraBus.sinkMuted) return
        val now = SystemClock.elapsedRealtime()
        if (now - lastPush >= 33) {
            lastPush = now
            val lv = AuroraBus.levels
            for (i in 0 until 8) out[i] = lv[i]
            val s = sink
            if (s != null) {
                main.post {
                    try {
                        s.success(out.toList())
                    } catch (_: Throwable) {
                    }
                }
            }
        }
    }
}

/**
 * 流光背景：5 条正弦波带 + 发光曲线，随频谱律动。
 *
 * 波形本身是「一镜到底」的：从上到下贯穿整屏连续流动，锁屏页和 App 内
 * 播放页（Flutter 侧同款 AuroraFlow）用的是同一套参数，所以解锁那一刻
 * 画面不会断。
 */
class AuroraView(context: Context) : View(context) {

    private val bands = 5
    private val phase = FloatArray(bands)
    private val speed = floatArrayOf(0.15f, 0.21f, 0.12f, 0.26f, 0.18f)
    private val freq = floatArrayOf(1.05f, 1.55f, 0.8f, 2.05f, 1.3f)
    private val base = floatArrayOf(0.26f, 0.40f, 0.54f, 0.68f, 0.82f)
    private val c0 = intArrayOf(
        Color.parseColor("#2E6BFF"),
        Color.parseColor("#7B4DFF"),
        Color.parseColor("#00C48C"),
        Color.parseColor("#FF6A3D"),
        Color.parseColor("#00A3FF")
    )
    private val c1 = intArrayOf(
        Color.parseColor("#00E5FF"),
        Color.parseColor("#FF4FD8"),
        Color.parseColor("#8BFF5A"),
        Color.parseColor("#FFD166"),
        Color.parseColor("#B388FF")
    )

    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        xfermode = PorterDuffXfermode(PorterDuff.Mode.SCREEN)
    }
    private val glow = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        xfermode = PorterDuffXfermode(PorterDuff.Mode.SCREEN)
    }
    private val dim = Paint(Paint.ANTI_ALIAS_FLAG)
    private val path = Path()
    private val line = Path()
    private var last = 0L
    private var t = 0f
    private var frame = 0

    init {
        val d = context.resources.displayMetrics.density
        glow.strokeWidth = 2.4f * d
        glow.maskFilter = BlurMaskFilter(16f * d, BlurMaskFilter.Blur.NORMAL)
        val rnd = java.util.Random(11)
        for (i in 0 until bands) phase[i] = rnd.nextFloat() * 6.28f
    }

    private fun beat(i: Int): Float {
        return if (AuroraBus.live) AuroraBus.levels[i % 8] else 0f
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        last = SystemClock.elapsedRealtime()
        Choreographer.getInstance().postFrameCallback(loop)
    }

    override fun onDetachedFromWindow() {
        Choreographer.getInstance().removeFrameCallback(loop)
        super.onDetachedFromWindow()
    }

    private val loop = object : Choreographer.FrameCallback {
        override fun doFrame(frameTimeNanos: Long) {
            // 30fps：锁屏常驻动画，掉一半帧几乎看不出来，省电明显
            if (++frame and 1 == 0) invalidate()
            Choreographer.getInstance().postFrameCallback(this)
        }
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val now = SystemClock.elapsedRealtime()
        val dt = ((now - last).toInt().coerceIn(0, 100)) / 1000f
        last = now
        t += dt

        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return

        val breath = 0.42f + 0.28f * sin(t * 1.1f) + 0.12f * sin(t * 2.7f)
        val e = if (AuroraBus.live) AuroraBus.energy else breath.coerceIn(0f, 1f)

        canvas.drawColor(Color.parseColor("#06060B"))

        for (i in 0 until bands) {
            val lv = beat(i)
            phase[i] += dt * speed[i] * (0.55f + 1.9f * e + 0.5f * lv)
            val amp = (0.030f + 0.085f * lv + 0.030f * e) * h
            val y0 = base[i] * h
            val f = freq[i]
            val ph = phase[i]

            path.rewind()
            line.rewind()
            val steps = 26
            var s = 0
            while (s <= steps) {
                val x = w * s / steps
                val u = s.toFloat() / steps
                val y = y0 +
                    amp * sin(2f * PI.toFloat() * (f * u) + ph) +
                    amp * 0.42f * sin(2f * PI.toFloat() * (f * 1.9f * u) + ph * 1.7f) +
                    amp * 0.18f * sin(2f * PI.toFloat() * (f * 3.3f * u) + ph * 0.6f)
                if (s == 0) {
                    path.moveTo(0f, y)
                    line.moveTo(0f, y)
                } else {
                    path.lineTo(x, y)
                    line.lineTo(x, y)
                }
                s++
            }
            path.lineTo(w, h)
            path.lineTo(0f, h)
            path.close()

            fill.shader = LinearGradient(
                0f, y0 - amp * 2.2f, 0f, h,
                c0[i], c1[i], Shader.TileMode.CLAMP
            )
            fill.alpha = ((0.16f + 0.34f * lv + 0.12f * e) * 255)
                .toInt().coerceIn(26, 200)
            canvas.drawPath(path, fill)

            glow.color = c1[i]
            glow.alpha = ((0.30f + 0.62f * lv + 0.18f * e) * 255)
                .toInt().coerceIn(40, 235)
            canvas.drawPath(line, glow)
        }

        // 上下压暗：时钟在上、控件在下，两端需要可读的底
        dim.shader = null
        dim.alpha = 255
        dim.shader = LinearGradient(
            0f, 0f, 0f, h * 0.26f,
            Color.parseColor("#CC06060B"), Color.parseColor("#0006060B"),
            Shader.TileMode.CLAMP
        )
        canvas.drawRect(0f, 0f, w, h * 0.26f, dim)
        dim.shader = LinearGradient(
            0f, h * 0.62f, 0f, h,
            Color.parseColor("#0006060B"), Color.parseColor("#E606060B"),
            Shader.TileMode.CLAMP
        )
        canvas.drawRect(0f, h * 0.62f, w, h, dim)
    }

    /** 给 Java/Kotlin 侧查：当前是否真的在跟着音乐动。 */
    fun isLive(): Boolean = AuroraBus.live
}
