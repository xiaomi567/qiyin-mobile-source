package com.miumusic.miu_music

import android.app.KeyguardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BlurMaskFilter
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.view.GestureDetector
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.ImageView
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import kotlin.math.max
import kotlin.math.min

/** 锁屏播放页要显示的一帧数据（由 Dart 侧在播放状态变化时下发）。 */
data class LockData(
    val title: String = "",
    val artist: String = "",
    val cover: String = "",
    val position: Long = 0,
    val duration: Long = 0,
    val playing: Boolean = false,
    val liked: Boolean = false,
    val repeat: Int = 0,
)

/**
 * 锁屏播放页（原生悬浮窗版）。
 *
 * 为什么不是 Activity / 系统媒体卡片：
 *  - 系统锁屏媒体卡片只能显示系统样式（小封面 + 两个按钮），做不出「大封面 + 玻璃条」；
 *  - 锁屏 Activity 在 Android 10+ 受后台启动限制，且会盖住系统时钟。
 * 这里用两个悬浮窗：一层不可触摸的暗色渐变做氛围，一层只覆盖「封面 + 播放条」的
 * 可触摸区域 —— 系统时钟、锁屏手势完全不受影响，视觉上就像锁屏自带的音乐页。
 */
class LockScreenOverlay(
    private val context: Context,
    private val onAction: (String, Long) -> Unit,
) {
    private val main = Handler(Looper.getMainLooper())
    private var wm: WindowManager? = null

    private var maskView: View? = null
    private var contentView: FrameLayout? = null
    private var coverView: CoverView? = null
    private var cardView: LockCardView? = null
    private var arrowView: View? = null

    private var data = LockData()
    private var basePos: Long = 0
    private var baseAt: Long = 0L
    private var ticker: Runnable? = null

    /** 是否已获得「显示在其他应用上层」权限。
     *  沉浸式锁屏是系统允许的锁屏 Activity，已不依赖该权限，
     *  这里保留仅供旧调用方 / 诊断使用。 */
    fun canDraw(): Boolean = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            android.provider.Settings.canDrawOverlays(context)
        } else {
            true
        }
    } catch (_: Throwable) {
        false
    }

    /** 打开本应用的权限详情页（悬浮窗 / 后台弹出界面都在这里）。 */
    fun requestPermission() {
        try {
            context.startActivity(
                android.content.Intent(
                    android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    android.net.Uri.parse("package:${context.packageName}")
                ).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        } catch (_: Throwable) {
        }
    }

    var isShowing: Boolean = false
        private set

    private val dp: Float
        get() = context.resources.displayMetrics.density

    fun show(d: LockData) {
        data = d
        main.post {
            try {
                if (contentView == null) build()
                syncData()
                isShowing = true
            } catch (_: Throwable) {
            }
        }
    }

    fun update(d: LockData) {
        data = d
        main.post {
            try {
                if (contentView == null) {
                    if (isShowing) build()
                }
                if (contentView != null) syncData()
            } catch (_: Throwable) {
            }
        }
    }

    fun hide() {
        main.post {
            stopTicker()
            try {
                maskView?.let { wm?.removeView(it) }
            } catch (_: Throwable) {
            }
            try {
                contentView?.let { wm?.removeView(it) }
            } catch (_: Throwable) {
            }
            maskView = null
            contentView = null
            coverView = null
            cardView = null
            arrowView = null
            isShowing = false
        }
    }

    // ---------------------------------------------------------------- 构建

    private fun build() {
        val w = context.getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: return
        wm = w
        val dm = context.resources.displayMetrics
        val sw = dm.widthPixels
        val sh = dm.heightPixels

        val coverSize = (sw * 0.72f).toInt()
        val cardH = (168 * dp).toInt()
        val cardW = (sw * 0.84f).toInt()
        val gap = (22 * dp).toInt()
        val blockH = coverSize + gap + cardH + (18 * dp).toInt()
        val topY = (sh * 0.17f).toInt()

        // 1) 氛围层：全屏暗色渐变，不可触摸，锁屏时钟仍清晰可见
        val mask = View(context).apply {
            background = GradientDrawable(
                GradientDrawable.Orientation.TOP_BOTTOM,
                intArrayOf(
                    Color.parseColor("#00000000"),
                    Color.parseColor("#2A000000"),
                    Color.parseColor("#66000000"),
                    Color.parseColor("#66000000"),
                    Color.parseColor("#33000000"),
                )
            )
        }
        val maskLp = WindowManager.LayoutParams(
            sw, sh,
            overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
                or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
                or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
                or showOnLockFlags(),
            PixelFormat.TRANSLUCENT
        ).apply { gravity = Gravity.TOP or Gravity.START; x = 0; y = 0 }
        try {
            w.addView(mask, maskLp)
            maskView = mask
        } catch (_: Throwable) {
        }

        // 2) 内容层：只覆盖封面 + 播放条，区域外完全不拦截触摸
        val root = FrameLayout(context)
        val rootLp = WindowManager.LayoutParams(
            sw, blockH,
            overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
                or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
                or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
                or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
                or showOnLockFlags(),
            PixelFormat.TRANSLUCENT
        ).apply { gravity = Gravity.TOP or Gravity.START; x = 0; y = topY }

        val cover = CoverView(context)
        val coverLp = FrameLayout.LayoutParams(coverSize, coverSize).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
        }
        root.addView(cover, coverLp)

        val card = LockCardView(context) { action, value -> onAction(action, value) }
        val cardLp = FrameLayout.LayoutParams(cardW, cardH).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            topMargin = coverSize + gap
        }
        root.addView(card, cardLp)

        // 收起箭头（点它退出锁屏页，回到系统锁屏）
        val arrow = ArrowView(context) { onAction("close", 0) }
        val arrowLp = FrameLayout.LayoutParams(
            (44 * dp).toInt(), (28 * dp).toInt()
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            topMargin = coverSize + gap + cardH - (2 * dp).toInt()
        }
        root.addView(arrow, arrowLp)

        try {
            // 根布局本身不吞事件：只有子 View 命中才消费
            root.isClickable = false
            root.isFocusable = false
            w.addView(root, rootLp)
            contentView = root
            coverView = cover
            cardView = card
            arrowView = arrow
            loadCover(data.cover)
            applyData()
            startTicker()
        } catch (_: Throwable) {
            try {
                w.removeView(mask)
            } catch (_: Throwable) {
            }
            maskView = null
        }
    }

    private fun overlayType(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else
            @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE

    private fun showOnLockFlags(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) 0
        else @Suppress("DEPRECATION") WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED

    // ---------------------------------------------------------------- 数据

    private fun syncData() {
        coverView?.let { cv ->
            if (cv.tag != data.cover) loadCover(data.cover)
        }
        basePos = max(0L, data.position)
        baseAt = System.currentTimeMillis()
        applyData()
    }

    private fun applyData() {
        cardView?.let { c ->
            c.setData(
                title = data.title,
                artist = data.artist,
                playing = data.playing,
                liked = data.liked,
                repeat = data.repeat,
                position = currentPos(),
                duration = data.duration,
            )
        }
    }

    private fun currentPos(): Long {
        if (!data.playing || data.duration <= 0) return basePos
        val p = basePos + (System.currentTimeMillis() - baseAt)
        return min(p, data.duration)
    }

    private fun startTicker() {
        stopTicker()
        val r = object : Runnable {
            override fun run() {
                if (!isShowing) return
                val pos = currentPos()
                cardView?.updateProgress(pos, data.duration)
                main.postDelayed(this, 500)
            }
        }
        ticker = r
        main.postDelayed(r, 500)
    }

    private fun stopTicker() {
        ticker?.let { main.removeCallbacks(it) }
        ticker = null
    }

    // ---------------------------------------------------------------- 封面

    private fun loadCover(src: String) {
        val cv = coverView ?: return
        cv.tag = src
        if (src.isBlank()) {
            cv.setBitmap(null)
            return
        }
        Thread {
            var bmp: Bitmap? = null
            try {
                bmp = if (src.startsWith("http")) {
                    val conn = (URL(src).openConnection() as HttpURLConnection).apply {
                        connectTimeout = 8000
                        readTimeout = 8000
                        setRequestProperty("User-Agent", "Mozilla/5.0")
                    }
                    conn.inputStream.use { BitmapFactory.decodeStream(it) }
                } else {
                    val p = src.removePrefix("file://")
                    BitmapFactory.decodeFile(p)
                }
            } catch (_: Throwable) {
            }
            val b = bmp
            main.post {
                if (coverView?.tag == src) coverView?.setBitmap(b)
            }
        }.start()
    }
}

/** 大封面：圆角 + 描边 + 投影，和播放页的封面观感一致。 */
private class CoverView(context: Context) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private var bmp: Bitmap? = null
    private val rect = RectF()
    private val clip = Path()
    private val border = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1f * resources.displayMetrics.density
        color = Color.parseColor("#33FFFFFF")
    }
    private val shadow = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#66000000")
        maskFilter = android.graphics.BlurMaskFilter(18f * resources.displayMetrics.density, android.graphics.BlurMaskFilter.Blur.NORMAL)
    }

    fun setBitmap(b: Bitmap?) {
        bmp = b
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val r = 16f * resources.displayMetrics.density
        rect.set(0f, 0f, width.toFloat(), height.toFloat())
        clip.reset()
        clip.addRoundRect(rect, r, r, Path.Direction.CW)

        canvas.save()
        canvas.clipPath(clip)
        val b = bmp
        if (b != null) {
            // centerCrop
            val scale = max(width.toFloat() / b.width, height.toFloat() / b.height)
            val dw = b.width * scale
            val dh = b.height * scale
            val left = (width - dw) / 2f
            val top = (height - dh) / 2f
            canvas.drawBitmap(b, null, RectF(left, top, left + dw, top + dh), paint)
        } else {
            paint.color = Color.parseColor("#22FFFFFF")
            canvas.drawRect(rect, paint)
        }
        canvas.restore()
        canvas.drawRoundRect(rect, r, r, border)
    }
}

/** 玻璃播放条：歌名 / 歌手 / 进度 / 五个按钮，全部自绘，不依赖 drawable 资源。 */
private class LockCardView(
    context: Context,
    private val onAction: (String, Long) -> Unit,
) : View(context) {

    private val density = resources.displayMetrics.density
    private fun dp(v: Float) = v * density

    private val bg = GradientDrawable().apply {
        cornerRadius = dp(26f)
        setColor(Color.parseColor("#38FFFFFF"))
        setStroke(dp(1f).toInt(), Color.parseColor("#40FFFFFF"))
    }
    private val titlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#F2FFFFFF")
        textSize = dp(19f)
        textAlign = Paint.Align.CENTER
        typeface = android.graphics.Typeface.DEFAULT_BOLD
    }
    private val artistPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#B3FFFFFF")
        textSize = dp(13f)
        textAlign = Paint.Align.CENTER
    }
    private val timePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#99FFFFFF")
        textSize = dp(11f)
    }
    private val trackPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        strokeCap = Paint.Cap.ROUND
        strokeWidth = dp(3f)
    }
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#F2FFFFFF")
        style = Paint.Style.FILL
    }
    private val iconStroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#F2FFFFFF")
        style = Paint.Style.STROKE
        strokeWidth = dp(1.6f)
        strokeCap = Paint.Cap.ROUND
    }

    private var title = ""
    private var artist = ""
    private var playing = false
    private var liked = false
    private var repeat = 0
    private var position = 0L
    private var duration = 0L
    private var dragging = false
    private var dragFrac = 0f

    // 进度条的横向范围（onSizeChanged 里算）
    private var trackLeft = 0f
    private var trackRight = 0f
    private var trackY = 0f

    fun setData(
        title: String, artist: String, playing: Boolean, liked: Boolean,
        repeat: Int, position: Long, duration: Long,
    ) {
        this.title = title
        this.artist = artist
        this.playing = playing
        this.liked = liked
        this.repeat = repeat
        this.duration = duration
        if (!dragging) this.position = position
        invalidate()
    }

    fun updateProgress(pos: Long, dur: Long) {
        if (dragging) return
        position = pos
        duration = dur
        invalidate()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        trackLeft = dp(20f)
        trackRight = w - dp(20f)
        trackY = dp(96f)
    }

    override fun onDraw(canvas: Canvas) {
        val w = width.toFloat()
        val h = height.toFloat()
        bg.setBounds(0, 0, width, height)
        bg.draw(canvas)

        // 标题 / 歌手
        canvas.drawText(ellipsize(title, w - dp(40f), titlePaint), w / 2f, dp(46f), titlePaint)
        canvas.drawText(ellipsize(artist, w - dp(40f), artistPaint), w / 2f, dp(68f), artistPaint)

        // 时间
        val total = if (duration > 0) duration else 0
        val pos = if (dragging) (total * dragFrac).toLong() else position.coerceAtMost(max(total, 1))
        canvas.drawText(fmt(pos), dp(20f), dp(118f), timePaint)
        val durText = if (total > 0) fmt(total) else "--:--"
        val tw = timePaint.measureText(durText)
        canvas.drawText(durText, w - dp(20f) - tw, dp(118f), timePaint)

        // 进度（左右让开时间文字）
        val l = trackLeft + timePaint.measureText("00:00") + dp(10f)
        val r = trackRight - tw - dp(10f)
        trackPaint.color = Color.parseColor("#33FFFFFF")
        canvas.drawLine(l, trackY, r, trackY, trackPaint)
        val frac = if (total > 0) (pos.toFloat() / total).coerceIn(0f, 1f) else 0f
        val px = l + (r - l) * frac
        trackPaint.color = Color.parseColor("#F2FFFFFF")
        canvas.drawLine(l, trackY, max(l, px), trackY, trackPaint)
        canvas.drawCircle(px, trackY, dp(5f), iconPaint)

        // 五个按钮
        val cy = dp(140f)
        val cx = floatArrayOf(w * 0.10f, w * 0.30f, w * 0.50f, w * 0.70f, w * 0.90f)
        drawRepeat(canvas, cx[0], cy)
        drawSkip(canvas, cx[1], cy, next = false)
        drawPlay(canvas, cx[2], cy)
        drawSkip(canvas, cx[3], cy, next = true)
        drawHeart(canvas, cx[4], cy)
    }

    private fun drawPlay(canvas: Canvas, cx: Float, cy: Float) {
        if (playing) {
            val hw = dp(4.6f)
            val hh = dp(11f)
            val rr = dp(2f)
            canvas.drawRoundRect(RectF(cx - hw * 2.1f, cy - hh, cx - hw * 0.5f, cy + hh), rr, rr, iconPaint)
            canvas.drawRoundRect(RectF(cx + hw * 0.5f, cy - hh, cx + hw * 2.1f, cy + hh), rr, rr, iconPaint)
        } else {
            val p = Path()
            p.moveTo(cx - dp(6f), cy - dp(11f))
            p.lineTo(cx + dp(10f), cy)
            p.lineTo(cx - dp(6f), cy + dp(11f))
            p.close()
            canvas.drawPath(p, iconPaint)
        }
    }

    private fun drawSkip(canvas: Canvas, cx: Float, cy: Float, next: Boolean) {
        val s = if (next) 1f else -1f
        val p = Path()
        p.moveTo(cx - s * dp(2f), cy - dp(9f))
        p.lineTo(cx - s * dp(13f), cy)
        p.lineTo(cx - s * dp(2f), cy + dp(9f))
        p.close()
        canvas.drawPath(p, iconPaint)
        canvas.drawRoundRect(
            RectF(
                if (next) cx + dp(2f) else cx - dp(4f), cy - dp(9f),
                if (next) cx + dp(4f) else cx - dp(2f), cy + dp(9f)
            ), dp(1f), dp(1f), iconPaint
        )
    }

    private fun drawRepeat(canvas: Canvas, cx: Float, cy: Float) {
        val r = dp(9f)
        val rect = RectF(cx - r, cy - r, cx + r, cy + r)
        iconStroke.alpha = if (repeat == 2) 255 else 200
        canvas.drawArc(rect, -60f, 300f, false, iconStroke)
        // 箭头
        val p = Path()
        p.moveTo(cx + r * 0.55f, cy - r)
        p.lineTo(cx + r * 1.05f, cy - r * 0.72f)
        p.lineTo(cx + r * 0.55f, cy - r * 0.42f)
        p.close()
        canvas.drawPath(p, iconPaint)
        if (repeat != 0) {
            iconStroke.alpha = 255
            canvas.drawCircle(cx, cy, dp(1.6f), iconPaint)
        }
    }

    private fun drawHeart(canvas: Canvas, cx: Float, cy: Float) {
        val p = Path()
        val w = dp(11f)
        val h = dp(10f)
        p.moveTo(cx, cy + h * 0.85f)
        p.cubicTo(cx - w * 1.35f, cy - h * 0.25f, cx - w * 0.55f, cy - h * 1.2f, cx, cy - h * 0.35f)
        p.cubicTo(cx + w * 0.55f, cy - h * 1.2f, cx + w * 1.35f, cy - h * 0.25f, cx, cy + h * 0.85f)
        p.close()
        if (liked) {
            canvas.drawPath(p, iconPaint)
        } else {
            iconStroke.strokeWidth = dp(1.7f)
            canvas.drawPath(p, iconStroke)
        }
    }

    override fun onTouchEvent(e: MotionEvent): Boolean {
        val w = width.toFloat()
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                // 进度区域：按下即开始拖动
                if (e.y in (trackY - dp(18f))..(trackY + dp(18f))) {
                    dragging = true
                    dragFrac = ((e.x - trackLeft) / (trackRight - trackLeft)).coerceIn(0f, 1f)
                    invalidate()
                    return true
                }
                return true
            }
            MotionEvent.ACTION_MOVE -> {
                if (dragging) {
                    dragFrac = ((e.x - trackLeft) / (trackRight - trackLeft)).coerceIn(0f, 1f)
                    invalidate()
                    return true
                }
            }
            MotionEvent.ACTION_UP -> {
                if (dragging) {
                    dragging = false
                    position = (duration * dragFrac).toLong()
                    invalidate()
                    onAction("seek", position)
                    return true
                }
                handleTap(e.x, e.y, w)
                return true
            }
        }
        return true
    }

    private fun handleTap(x: Float, y: Float, w: Float) {
        val cy = dp(140f)
        if (y < dp(122f) || y > dp(162f)) return
        val hit = when {
            x < w * 0.20f -> "repeat"
            x < w * 0.40f -> "prev"
            x < w * 0.60f -> "toggle"
            x < w * 0.80f -> "next"
            else -> "like"
        }
        // 更精确：只在图标附近响应
        val centers = floatArrayOf(w * 0.10f, w * 0.30f, w * 0.50f, w * 0.70f, w * 0.90f)
        val nearest = centers.minByOrNull { kotlin.math.abs(it - x) } ?: centers[2]
        if (kotlin.math.abs(nearest - x) > dp(30f)) return
        onAction(hit, 0)
    }

    private fun fmt(ms: Long): String {
        val s = max(0, ms / 1000)
        return "%d:%02d".format(s / 60, s % 60)
    }

    private fun ellipsize(text: String, maxWidth: Float, p: Paint): String {
        if (p.measureText(text) <= maxWidth) return text
        var t = text
        while (t.length > 1 && p.measureText("$t…") > maxWidth) t = t.dropLast(1)
        return "$t…"
    }
}

/** 底部小箭头：明确的「收起」入口。 */
private class ArrowView(context: Context, private val onTap: () -> Unit) : View(context) {
    private val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#66FFFFFF")
        style = Paint.Style.STROKE
        strokeWidth = 1.6f * resources.displayMetrics.density
        strokeCap = Paint.Cap.ROUND
    }

    override fun onDraw(canvas: Canvas) {
        val cx = width / 2f
        val cy = height / 2f
        val r = 5f * resources.displayMetrics.density
        val path = Path()
        path.moveTo(cx - r, cy - r * 0.5f)
        path.lineTo(cx, cy + r * 0.5f)
        path.lineTo(cx + r, cy - r * 0.5f)
        canvas.drawPath(path, p)
    }

    override fun onTouchEvent(e: MotionEvent): Boolean {
        if (e.actionMasked == MotionEvent.ACTION_UP) onTap()
        return true
    }
}

/**
 * 锁屏播放页（浮动 Activity 版）。
 *
 * 为什么从悬浮窗改成 Activity：vivo OriginOS / 高版本 Android 会把
 * `TYPE_APPLICATION_OVERLAY` 挡在锁屏之下 —— 窗口加得进、也报成功，
 * 但锁屏上就是不出现（这就是「锁屏播放页不显示」的根因）。
 * `setShowWhenLocked(true)` 的 Activity 则被系统明确允许压在锁屏上。
 *
 * 为了让系统时钟 / 上滑解锁 / 通知下拉照常可用，窗口用「浮动 + 贴底」：
 * 只占封面 + 播放条那一块，窗口以外的触摸全部穿透给系统锁屏。
 */

/**
 * 流光音乐锁屏（全屏 Activity 版）。
 *
 * 为什么还是 Activity（而不是悬浮窗）：vivo / OriginOS 会把
 * `TYPE_APPLICATION_OVERLAY` 挡在锁屏之下，窗口加得进、也报成功，
 * 但锁屏上就是不显示；`setShowWhenLocked(true)` 的 Activity 是系统明确
 * 允许压在锁屏之上的形式，全程不申请「显示在其他应用上层」，
 * 因此不会触发 vivo 的悬浮窗管控提示。
 *
 * 一镜到底：整屏是一条从上到下连续流动的流光（AuroraView），
 * 上滑 → requestDismissKeyguard 解锁 → 拉起主界面并同时通知 Dart 打开播放页，
 * 播放页用的是同一套流光参数（Flutter 侧 AuroraFlow），画面不断帧。
 * 左右滑切歌，下滑收起（露出系统锁屏 / 系统媒体卡）。
 */
class LockActivity : android.app.Activity() {

    companion object {
        @Volatile
        var onAction: ((String, Long) -> Unit)? = null

        @Volatile
        private var pending: LockData = LockData()

        @Volatile
        private var alive: LockActivity? = null

        @Volatile
        private var lastShowAt = 0L

        val isShowing: Boolean get() = alive != null

        fun show(ctx: Context, d: LockData) {
            pending = d
            val a = alive
            if (a != null) {
                a.applyData(d)
                return
            }
            val now = android.os.SystemClock.elapsedRealtime()
            if (now - lastShowAt < 300) return
            lastShowAt = now
            try {
                ctx.startActivity(
                    android.content.Intent(ctx, LockActivity::class.java).addFlags(
                        android.content.Intent.FLAG_ACTIVITY_NEW_TASK
                            or android.content.Intent.FLAG_ACTIVITY_NO_ANIMATION
                            or android.content.Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS
                            or android.content.Intent.FLAG_ACTIVITY_SINGLE_TOP
                    )
                )
            } catch (_: Throwable) {
            }
        }

        fun update(d: LockData) {
            pending = d
            alive?.applyData(d)
        }

        fun hide() {
            val a = alive ?: return
            a.runOnUiThread {
                try {
                    a.finishAndRemoveTask()
                } catch (_: Throwable) {
                    try {
                        a.finish()
                    } catch (_: Throwable) {
                    }
                }
            }
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private var bgView: LockBgView? = null
    private var miniCover: MiniCoverView? = null
    private var torchOn = false
    private var titleView: TextView? = null
    private var artistView: TextView? = null
    private var barView: BarView? = null
    private var playView: CtlView? = null
    private var likeView: CtlView? = null
    private var clockView: TextView? = null
    private var dateView: TextView? = null
    private var posView: TextView? = null
    private var durView: TextView? = null

    private var basePos = 0L
    private var baseAt = 0L

    /** 最近一次点击时间：这段时间内先相信本地乐观状态，避免闪回。 */
    private var inputAt = 0L
    private val coverCache = android.util.LruCache<String, Bitmap>(4)

    /** 播放态。变化时只重启对应定时器：暂停后不再空转重绘，锁屏常驻更省电。 */
    private var playing = false
        set(value) {
            if (field == value) return
            field = value
            startProgressTick()
            startBeatTick()
        }
    private var durationMs = 0L
    private var liked = false
    private var ticker: Runnable? = null
    private var beatTick: Runnable? = null
    private var clockTick: Runnable? = null
    private var lastMinute = -1L
    private var lastDay = -1L
    private var clockFmt: java.text.SimpleDateFormat? = null
    private var dateFmt: java.text.SimpleDateFormat? = null

    private fun dp(v: Float) = v * resources.displayMetrics.density

    /** 按下瞬间的缩放反馈：锁屏上点下去「有感」，不必等数据回来。 */
    private fun press(v: View) {
        v.animate().cancel()
        v.scaleX = 0.88f
        v.scaleY = 0.88f
        v.animate().scaleX(1f).scaleY(1f).setDuration(140).start()
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        // 锁屏盖在最上层时 Flutter 不可见：停掉频谱的跨语言推送（省电大头）
        AuroraBus.sinkMuted = true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED
                    or WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            )
        }
        window.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(Color.TRANSPARENT))
        window.addFlags(
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
                or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
        )

        // 全屏铺满：背景要铺到状态栏、导航栏底下，别在顶上留一条黑边
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.setDecorFitsSystemWindows(false)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_TRANSLUCENT_STATUS
                    or WindowManager.LayoutParams.FLAG_TRANSLUCENT_NAVIGATION
            )
        }

        val root = FrameLayout(this)
        root.isClickable = true

        // ① 背景：封面铺满整屏（iOS 锁屏那种「壁纸 + 顶部压暗」）
        val bg = LockBgView(this)
        root.addView(
            bg,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
        )
        bgView = bg
        bg.onAccent = { a -> barView?.tint = a }

        val padL = dp(16f).toInt()
        val padT = dp(6f).toInt()
        val padB = dp(16f).toInt()
        val col = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(padL, padT, padL, padB)
            isClickable = true
        }
        root.addView(
            col,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            )
        )

        // ── 日期（公历 + 星期 + 农历）──
        // 不再放小锁图标：顶部只留日期，干净一些
        dateView = TextView(this).apply {
            setTextColor(Color.parseColor("#E6FFFFFF"))
            setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, 15f)
            gravity = Gravity.CENTER
            letterSpacing = 0.02f
            setShadowLayer(dp(12f), 0f, 0f, Color.parseColor("#8C000000"))
        }
        col.addView(
            dateView,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(10f).toInt() }
        )

        // ── 大时钟 ──
        clockView = TextView(this).apply {
            setTextColor(Color.WHITE)
            setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, 76f)
            typeface = android.graphics.Typeface.create("sans-serif-thin", android.graphics.Typeface.NORMAL)
            letterSpacing = -0.02f
            gravity = Gravity.CENTER
            includeFontPadding = false
            setShadowLayer(dp(24f), 0f, dp(2f).toInt().toFloat(), Color.parseColor("#73000000"))
        }
        col.addView(
            clockView,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(2f).toInt() }
        )

        // 弹性留白：把播放卡片压到屏幕下方
        col.addView(View(this), LinearLayout.LayoutParams(0, 0, 1f))

        // ── 玻璃播放卡片（原版结构：小封面 + 歌名/歌手 + 收藏 + 进度 + 控制）──
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14f).toInt(), dp(14f).toInt(), dp(14f).toInt(), dp(12f).toInt())
            background = GradientDrawable(
                GradientDrawable.Orientation.TOP_BOTTOM,
                intArrayOf(Color.parseColor("#2EFFFFFF"), Color.parseColor("#14FFFFFF"))
            ).apply {
                cornerRadius = dp(26f)
                setStroke(dp(1f).toInt(), Color.parseColor("#33FFFFFF"))
            }
        }
        col.addView(
            card,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        )

        // 卡片第 1 行：小封面 + 歌名/歌手 + 收藏 + 更多
        val row1 = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        card.addView(
            row1,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        )
        val mini = MiniCoverView(this)
        row1.addView(mini, LinearLayout.LayoutParams(dp(46f).toInt(), dp(46f).toInt()))
        miniCover = mini

        val titles = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        row1.addView(
            titles,
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                .apply { marginStart = dp(10f).toInt() }
        )
        titleView = TextView(this).apply {
            setTextColor(Color.WHITE)
            setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, 17f)
            typeface = android.graphics.Typeface.create("sans-serif-medium", android.graphics.Typeface.NORMAL)
            setSingleLine(true)
            ellipsize = TextUtils.TruncateAt.END
        }
        titles.addView(titleView)
        artistView = TextView(this).apply {
            setTextColor(Color.parseColor("#CCFFFFFF"))
            setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, 13f)
            setSingleLine(true)
            ellipsize = TextUtils.TruncateAt.END
            setPadding(0, dp(2f).toInt(), 0, 0)
        }
        titles.addView(artistView)

        val heart = CtlView(this, 3).apply {
            filled = liked
            setOnClickListener {
                liked = !liked
                filled = liked
                onAction?.invoke("like", 0L)
            }
        }
        row1.addView(
            heart,
            LinearLayout.LayoutParams(dp(26f).toInt(), dp(26f).toInt())
                .apply { marginEnd = dp(10f).toInt() }
        )
        likeView = heart

        val more = CtlView(this, 4).apply {
            setOnClickListener { enterApp() }
        }
        row1.addView(more, LinearLayout.LayoutParams(dp(26f).toInt(), dp(26f).toInt()))

        // 卡片第 2 行：时间 + 进度条 + 时间
        val row2 = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        card.addView(
            row2,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                dp(22f).toInt()
            ).apply { topMargin = dp(10f).toInt() }
        )
        posView = TextView(this).apply {
            setTextColor(Color.parseColor("#D9FFFFFF"))
            setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, 10.5f)
        }
        row2.addView(posView)
        val bar = BarView(this) { ratio ->
            if (durationMs > 0) {
                val ms = (ratio * durationMs).toLong().coerceIn(0, durationMs)
                basePos = ms
                baseAt = System.currentTimeMillis()
                onAction?.invoke("seek", ms)
            }
        }
        row2.addView(
            bar,
            LinearLayout.LayoutParams(0, dp(22f).toInt(), 1f).apply {
                marginStart = dp(10f).toInt()
                marginEnd = dp(10f).toInt()
            }
        )
        barView = bar
        durView = TextView(this).apply {
            setTextColor(Color.parseColor("#D9FFFFFF"))
            setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, 10.5f)
        }
        row2.addView(durView)

        // 卡片第 3 行：上一首 / 播放（圆形玻璃） / 下一首
        val row3 = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }
        card.addView(
            row3,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(8f).toInt() }
        )
        val prev = CtlView(this, 0).apply {
            setOnClickListener { v ->
                press(v)
                inputAt = System.currentTimeMillis()
                basePos = 0L
                baseAt = System.currentTimeMillis()
                updateProgress()
                titleView?.alpha = 0.45f
                artistView?.alpha = 0.45f
                onAction?.invoke("prev", 0L)
            }
        }
        row3.addView(prev, LinearLayout.LayoutParams(dp(46f).toInt(), dp(46f).toInt()))
        val play = CtlView(this, 1).apply {
            setOnClickListener { v ->
                press(v)
                inputAt = System.currentTimeMillis()
                playing = !playing
                playView?.playing = playing
                updateProgress()
                onAction?.invoke("toggle", 0L)
            }
        }
        row3.addView(
            play,
            LinearLayout.LayoutParams(dp(58f).toInt(), dp(58f).toInt()).apply {
                marginStart = dp(32f).toInt()
                marginEnd = dp(32f).toInt()
            }
        )
        playView = play
        val next = CtlView(this, 2).apply {
            setOnClickListener { v ->
                press(v)
                inputAt = System.currentTimeMillis()
                basePos = 0L
                baseAt = System.currentTimeMillis()
                updateProgress()
                titleView?.alpha = 0.45f
                artistView?.alpha = 0.45f
                onAction?.invoke("next", 0L)
            }
        }
        row3.addView(next, LinearLayout.LayoutParams(dp(46f).toInt(), dp(46f).toInt()))

        // ── 底部：左 手电筒 / 右 相机（参考图：两颗大圆玻璃，靠两侧边缘）──
        col.addView(View(this), LinearLayout.LayoutParams(0, dp(16f).toInt()))
        val bottomRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        col.addView(
            bottomRow,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        )
        val torch = RoundBtnView(this, 0).apply { setOnClickListener { toggleTorch() } }
        bottomRow.addView(
            torch,
            LinearLayout.LayoutParams(dp(64f).toInt(), dp(64f).toInt())
                .apply { marginStart = dp(4f).toInt() }
        )
        bottomRow.addView(View(this), LinearLayout.LayoutParams(0, 0, 1f))
        val camera = RoundBtnView(this, 1).apply { setOnClickListener { openCamera() } }
        bottomRow.addView(
            camera,
            LinearLayout.LayoutParams(dp(64f).toInt(), dp(64f).toInt())
                .apply { marginEnd = dp(4f).toInt() }
        )

        // 系统栏安全区：背景照样铺满，只让内容避开状态栏与手势条
        root.setOnApplyWindowInsetsListener { _, insets ->
            var top = 0
            var bottom = 0
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val bars = insets.getInsets(android.view.WindowInsets.Type.systemBars())
                top = bars.top
                bottom = bars.bottom
            } else {
                @Suppress("DEPRECATION")
                top = insets.systemWindowInsetTop
                @Suppress("DEPRECATION")
                bottom = insets.systemWindowInsetBottom
            }
            col.setPadding(padL, padT + top, padL, padB + bottom)
            insets
        }
        root.requestApplyInsets()

        // ── 手势 ──
        val gd = android.view.GestureDetector(
            this,
            object : android.view.GestureDetector.SimpleOnGestureListener() {
                override fun onFling(
                    e1: MotionEvent?,
                    e2: MotionEvent,
                    velocityX: Float,
                    velocityY: Float
                ): Boolean {
                    val a = e1 ?: return false
                    val dy = e2.y - a.y
                    val dx = e2.x - a.x
                    if (dy < -70 && kotlin.math.abs(dy) > kotlin.math.abs(dx)) {
                        enterApp()
                        return true
                    }
                    if (dy > 70 && kotlin.math.abs(dy) > kotlin.math.abs(dx)) {
                        onAction?.invoke("close", 0L)
                        return true
                    }
                    if (dx > 90 && kotlin.math.abs(dx) > kotlin.math.abs(dy)) {
                        onAction?.invoke("prev", 0L)
                        return true
                    }
                    if (dx < -90 && kotlin.math.abs(dx) > kotlin.math.abs(dy)) {
                        onAction?.invoke("next", 0L)
                        return true
                    }
                    return false
                }
            }
        )
        root.setOnTouchListener { _, ev -> gd.onTouchEvent(ev); false }

        setContentView(root)
        alive = this
        applyData(pending)
    }

    /**
     * 熄屏 / 被系统盖住时停掉所有定时器：锁屏页整夜挂着也不会一直唤醒主线程。
     * 锁屏页亮屏时（用户刚息屏看到它）才跑动画和进度。
     */
    override fun onStart() {
        super.onStart()
        startTicks()
    }

    override fun onStop() {
        stopTicks()
        super.onStop()
    }

    override fun onNewIntent(intent: android.content.Intent?) {
        super.onNewIntent(intent)
        applyData(pending)
    }

    override fun onDestroy() {
        alive = null
        stopTicks()
        // 上滑解锁 / 收起后恢复频谱推送，App 内播放页继续跟着音乐动
        AuroraBus.sinkMuted = false
        super.onDestroy()
    }

    override fun onBackPressed() {
        // 锁屏页不给返回键退出后卡住：直接收起露出系统锁屏
        try {
            finishAndRemoveTask()
        } catch (_: Throwable) {
            finish()
        }
    }

    private fun startTicks() {
        stopTicks()
        startProgressTick()
        startBeatTick()
        startClockTick()
    }

    /**
     * 进度：播放中 1 秒一帧，暂停时完全不跑。
     *
     * 原来是 400ms 无条件刷新 —— 一秒 2.5 次 invalidate + 文本 relayout，
     * 锁屏挂一整夜就是白白亮屏重绘上万次；进度条最小刻度是秒，1 秒足够了。
     */
    private fun startProgressTick() {
        ticker?.let { main.removeCallbacks(it) }
        ticker = null
        if (!playing) return
        val t = object : Runnable {
            override fun run() {
                if (!playing) return
                updateProgress()
                main.postDelayed(this, 1000)
            }
        }
        ticker = t
        main.postDelayed(t, 1000)
    }

    /** 播放键外圈律动：只在播放中跑，66ms 一帧（≈15fps，肉眼仍然顺）。 */
    private fun startBeatTick() {
        beatTick?.let { main.removeCallbacks(it) }
        beatTick = null
        if (!playing) {
            playView?.pulse = 0f
            return
        }
        val b = object : Runnable {
            override fun run() {
                if (!playing) return
                val e = if (AuroraBus.live) AuroraBus.energy
                else (0.35f + 0.25f * kotlin.math.sin(System.currentTimeMillis() / 620.0).toFloat())
                playView?.pulse = e
                main.postDelayed(this, 66)
            }
        }
        beatTick = b
        main.postDelayed(b, 66)
    }

    /** 时钟：对齐到整分钟再唤醒，且只有分钟/日期真的变了才动 TextView。 */
    private fun startClockTick() {
        clockTick?.let { main.removeCallbacks(it) }
        tickClock()
        val c = object : Runnable {
            override fun run() {
                tickClock()
                val now = System.currentTimeMillis()
                main.postDelayed(this, 60000 - now % 60000 + 40)
            }
        }
        clockTick = c
        main.postDelayed(c, 60000 - System.currentTimeMillis() % 60000 + 40)
    }

    private fun stopTicks() {
        ticker?.let { main.removeCallbacks(it) }
        beatTick?.let { main.removeCallbacks(it) }
        clockTick?.let { main.removeCallbacks(it) }
        ticker = null
        beatTick = null
        clockTick = null
    }

    private fun tickClock() {
        val now = java.util.Date()
        val minute = now.time / 60000
        if (minute != lastMinute) {
            lastMinute = minute
            val f = clockFmt ?: java.text.SimpleDateFormat(
                "HH:mm", java.util.Locale.getDefault()
            ).also { clockFmt = it }
            clockView?.text = f.format(now)
        }
        val day = now.time / 86400000
        if (day != lastDay) {
            lastDay = day
            val f = dateFmt ?: java.text.SimpleDateFormat(
                "M月d日 E", java.util.Locale.CHINA
            ).also { dateFmt = it }
            // 农历换算 + 字符串拼接只在跨天时做一次
            dateView?.text = "${f.format(now)}  ${lunarText(now)}"
        }
    }

    /** 农历：iOS 锁屏日期后面那一段，例如「九月十六」。 */
    private fun lunarText(now: java.util.Date): String {
        return try {
            val cc = android.icu.util.ChineseCalendar()
            cc.timeInMillis = now.time
            val m = cc.get(android.icu.util.Calendar.MONTH) + 1
            val d = cc.get(android.icu.util.Calendar.DAY_OF_MONTH)
            val months = arrayOf(
                "正月", "二月", "三月", "四月", "五月", "六月",
                "七月", "八月", "九月", "十月", "冬月", "腊月"
            )
            val digits = arrayOf(
                "十", "一", "二", "三", "四", "五", "六", "七", "八", "九"
            )
            val day = when {
                d == 10 -> "初十"
                d == 20 -> "二十"
                d == 30 -> "三十"
                d < 10 -> "初" + digits[d]
                d < 20 -> "十" + digits[d - 10]
                d < 30 -> "廿" + digits[d - 20]
                else -> "三十"
            }
            months[(m - 1).coerceIn(0, 11)] + day
        } catch (_: Throwable) {
            ""
        }
    }

    /** 手电筒：直接调相机闪光灯，锁屏上也能用，不需要解锁。 */
    private fun toggleTorch() {
        try {
            val cm = getSystemService(Context.CAMERA_SERVICE)
                as android.hardware.camera2.CameraManager
            val id = cm.cameraIdList.firstOrNull { c ->
                cm.getCameraCharacteristics(c)
                    .get(android.hardware.camera2.CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            } ?: return
            torchOn = !torchOn
            cm.setTorchMode(id, torchOn)
        } catch (_: Throwable) {
        }
    }

    private fun openCamera() {
        try {
            startActivity(
                android.content.Intent(android.provider.MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA)
                    .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        } catch (_: Throwable) {
        }
    }

    private fun applyData(d: LockData) {
        val fresh = System.currentTimeMillis() - inputAt < 700
        playing = if (fresh && d.playing != playing) playing else d.playing
        durationMs = d.duration
        liked = d.liked
        basePos = max(0L, d.position)
        baseAt = System.currentTimeMillis()
        // 文本相同就不赋值：setText 会触发 requestLayout / 重绘，
        // Dart 每 900ms 推一帧，无条件赋值会让锁屏一直 layout。
        setText(titleView, d.title)
        setText(artistView, d.artist)
        titleView?.alpha = 1f
        artistView?.alpha = 1f
        playView?.playing = playing
        likeView?.filled = d.liked
        setText(durView, fmt(d.duration))
        updateProgress()
        loadCover(d.cover)
    }

    private fun setText(v: TextView?, text: String) {
        if (v == null) return
        if (v.text?.toString() == text) return
        v.text = text
    }

    private fun currentPos(): Long {
        if (!playing || durationMs <= 0) return basePos
        return min(basePos + (System.currentTimeMillis() - baseAt), durationMs)
    }

    private fun updateProgress() {
        val p = currentPos()
        barView?.progress = if (durationMs > 0) (p.toFloat() / durationMs).coerceIn(0f, 1f) else 0f
        setText(posView, fmt(p))
    }

    private fun fmt(ms: Long): String {
        val s = (ms / 1000).toInt().coerceAtLeast(0)
        return String.format(java.util.Locale.US, "%02d:%02d", s / 60, s % 60)
    }

    private fun loadCover(src: String) {
        val bv = bgView ?: return
        if (bv.tag == src) return
        bv.tag = src
        if (src.isBlank()) {
            bv.setBitmap(null)
            miniCover?.setBitmap(null)
            return
        }
        // 切回上一首时封面已在缓存里：立刻上屏，不再等网络
        coverCache.get(src)?.let { b ->
            bv.setBitmap(b)
            miniCover?.setBitmap(b)
            return
        }
        Thread {
            var bmp: Bitmap? = null
            try {
                if (src.startsWith("http")) {
                    val conn = (URL(src).openConnection() as HttpURLConnection).apply {
                        connectTimeout = 5000
                        readTimeout = 5000
                        setRequestProperty("User-Agent", "Mozilla/5.0")
                    }
                    val bytes = conn.inputStream.use { it.readBytes() }
                    bmp = decodeCapped(bytes)
                } else {
                    bmp = decodeCappedFile(src.removePrefix("file://"))
                }
            } catch (_: Throwable) {
            }
            val b = bmp
            if (b != null) {
                try {
                    coverCache.put(src, b)
                } catch (_: Throwable) {
                }
            }
            main.post {
                if (bgView?.tag == src) {
                    bgView?.setBitmap(b)
                    miniCover?.setBitmap(b)
                }
            }
        }.start()
    }

    /** 限制解码长边在 1440px 内：原图动辄 3000px，解码 + 上传显存都拖慢切歌。 */
    private fun decodeCapped(bytes: ByteArray): Bitmap? {
        val probe = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, probe)
        var sample = 1
        while (probe.outWidth / (sample * 2) >= 1440) sample *= 2
        return BitmapFactory.decodeByteArray(
            bytes, 0, bytes.size,
            BitmapFactory.Options().apply { inSampleSize = sample }
        )
    }

    private fun decodeCappedFile(path: String): Bitmap? {
        val probe = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, probe)
        var sample = 1
        while (probe.outWidth / (sample * 2) >= 1440) sample *= 2
        return BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })
    }

    /** 上滑：解锁并一镜到底地落到 App 播放页。 */
    private fun enterApp() {
        AuroraBus.onEnter?.invoke()
        val km = try {
            getSystemService(Context.KEYGUARD_SERVICE) as android.app.KeyguardManager
        } catch (_: Throwable) {
            null
        }
        if (km != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && km.isKeyguardLocked) {
            try {
                km.requestDismissKeyguard(
                    this,
                    object : android.app.KeyguardManager.KeyguardDismissCallback() {
                        override fun onDismissSucceeded() {
                            launchMain()
                        }

                        override fun onDismissError() {
                            launchMain()
                        }
                    }
                )
                return
            } catch (_: Throwable) {
            }
        }
        launchMain()
    }

    private fun launchMain() {
        try {
            val i = packageManager.getLaunchIntentForPackage(packageName)
                ?: android.content.Intent(this, MainActivity::class.java)
            i.addFlags(
                android.content.Intent.FLAG_ACTIVITY_NEW_TASK
                    or android.content.Intent.FLAG_ACTIVITY_SINGLE_TOP
                    or android.content.Intent.FLAG_ACTIVITY_NO_ANIMATION
                    or android.content.Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
            )
            startActivity(i)
            overridePendingTransition(0, 0)
        } catch (_: Throwable) {
        }
        try {
            finishAndRemoveTask()
        } catch (_: Throwable) {
            finish()
        }
    }
}

/** 进度条：可点可拖。 */
private class BarView(
    context: Context,
    private val onSeek: (Float) -> Unit,
) : View(context) {
    var progress = 0f
        set(value) {
            if ((field - value) != 0f) invalidate()
            field = value
        }

    private val bg = Paint(Paint.ANTI_ALIAS_FLAG)
    private val fg = Paint(Paint.ANTI_ALIAS_FLAG)
    private val glow = Paint(Paint.ANTI_ALIAS_FLAG)
    private val track = RectF()

    /** 封面主色：0 表示还没取到色，用暖橙兜底。 */
    var tint: Int = 0
        set(value) {
            if (field == value) return
            field = value
            invalidate()
        }

    init {
        isClickable = true
    }

    private fun lighten(c: Int, k: Float): Int = Color.rgb(
        (Color.red(c) + (255 - Color.red(c)) * k).toInt().coerceIn(0, 255),
        (Color.green(c) + (255 - Color.green(c)) * k).toInt().coerceIn(0, 255),
        (Color.blue(c) + (255 - Color.blue(c)) * k).toInt().coerceIn(0, 255)
    )

    override fun onDraw(canvas: Canvas) {
        val d = resources.displayMetrics.density
        val h = 4f * d
        val cy = height / 2f
        val w = width.toFloat()
        if (w <= 0f) return
        bg.color = Color.parseColor("#33FFFFFF")
        track.set(0f, cy - h / 2, w, cy + h / 2)
        canvas.drawRoundRect(track, h / 2, h / 2, bg)

        val pw = (w * progress).coerceIn(0f, w)
        if (pw <= 0.5f) return

        // 已播放段：从封面主色渐亮到主色（暖色渐变，和参考图一致）
        val base = if (tint == 0) Color.parseColor("#FFC98A") else tint
        val hot = lighten(base, 0.45f)
        fg.shader = LinearGradient(
            0f, cy, pw, cy,
            intArrayOf(base, hot),
            null,
            Shader.TileMode.CLAMP
        )
        track.set(0f, cy - h / 2, pw, cy + h / 2)
        canvas.drawRoundRect(track, h / 2, h / 2, fg)
        fg.shader = null

        // 播放头：一个小亮点 + 一圈柔光
        glow.color = Color.argb(70, Color.red(hot), Color.green(hot), Color.blue(hot))
        canvas.drawCircle(pw, cy, 7f * d, glow)
        fg.color = Color.WHITE
        canvas.drawCircle(pw, cy, 3.2f * d, fg)
    }

    override fun onTouchEvent(e: MotionEvent): Boolean {
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_MOVE, MotionEvent.ACTION_UP -> {
                val r = (e.x / width.toFloat()).coerceIn(0f, 1f)
                progress = r
                if (e.actionMasked == MotionEvent.ACTION_UP) onSeek(r)
            }
        }
        return true
    }
}

/** 控制按钮：0 上一首 / 1 播放暂停（圆形玻璃底） / 2 下一首 / 3 收藏 / 4 更多。 */
private class CtlView(context: Context, private val kind: Int) : View(context) {
    var playing = false
        set(value) {
            if (field == value) return
            field = value
            invalidate()
        }
    var filled = false
        set(value) {
            if (field == value) return
            field = value
            invalidate()
        }
    var pulse = 0f
        set(value) {
            if (kotlin.math.abs(field - value) > 0.02f) {
                field = value
                invalidate()
            }
        }

    private val glass = Paint(Paint.ANTI_ALIAS_FLAG)
    private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    private val icon = Paint(Paint.ANTI_ALIAS_FLAG)

    init {
        isClickable = true
    }

    override fun onDraw(canvas: Canvas) {
        val d = resources.displayMetrics.density
        val cx = width / 2f
        val cy = height / 2f
        val r = min(width, height) / 2f

        // 播放键：一圈半透明玻璃底（iOS 锁屏按钮的观感）
        if (kind == 1) {
            glass.color = Color.parseColor("#33FFFFFF")
            canvas.drawCircle(cx, cy, r, glass)
            ring.color = Color.parseColor("#26FFFFFF")
            ring.strokeWidth = d
            canvas.drawCircle(cx, cy, r - d / 2f, ring)
            // 播放中：外圈随律动呼吸
            if (playing) {
                ring.color = Color.argb((60 + 90 * pulse).toInt().coerceIn(0, 160), 255, 255, 255)
                ring.strokeWidth = (1f + 2f * pulse) * d
                canvas.drawCircle(cx, cy, r + (2f + 5f * pulse) * d, ring)
            }
        }

        icon.color = Color.WHITE
        icon.style = Paint.Style.FILL
        icon.strokeCap = Paint.Cap.ROUND

        when (kind) {
            0 -> { // 上一首
                val u = min(width, height) / 47f
                canvas.drawRect(cx - 7.2f * u, cy - 7 * u, cx - 5.2f * u, cy + 7 * u, icon)
                val p = Path()
                p.moveTo(cx + 4.6f * u, cy - 7 * u)
                p.lineTo(cx + 4.6f * u, cy + 7 * u)
                p.lineTo(cx - 5f * u, cy)
                p.close()
                canvas.drawPath(p, icon)
            }
            1 -> { // 播放 / 暂停
                val u = min(width, height) / 53f * 1.12f
                if (playing) {
                    canvas.drawRoundRect(
                        RectF(cx - 6.6f * u, cy - 7.6f * u, cx - 2.2f * u, cy + 7.6f * u),
                        1.6f * u, 1.6f * u, icon
                    )
                    canvas.drawRoundRect(
                        RectF(cx + 2.2f * u, cy - 7.6f * u, cx + 6.6f * u, cy + 7.6f * u),
                        1.6f * u, 1.6f * u, icon
                    )
                } else {
                    val p = Path()
                    p.moveTo(cx - 4.4f * u, cy - 8f * u)
                    p.lineTo(cx - 4.4f * u, cy + 8f * u)
                    p.lineTo(cx + 8.4f * u, cy)
                    p.close()
                    canvas.drawPath(p, icon)
                }
            }
            2 -> { // 下一首
                val u = min(width, height) / 47f
                canvas.drawRect(cx + 5.2f * u, cy - 7 * u, cx + 7.2f * u, cy + 7 * u, icon)
                val p = Path()
                p.moveTo(cx - 4.6f * u, cy - 7 * u)
                p.lineTo(cx - 4.6f * u, cy + 7 * u)
                p.lineTo(cx + 5f * u, cy)
                p.close()
                canvas.drawPath(p, icon)
            }
            3 -> { // 收藏（心形）
                val s = min(width, height) * 0.30f
                val p = Path()
                p.moveTo(cx, cy + s * 0.86f)
                p.cubicTo(cx - s * 1.55f, cy - s * 0.20f, cx - s * 0.68f, cy - s * 1.28f, cx, cy - s * 0.46f)
                p.cubicTo(cx + s * 0.68f, cy - s * 1.28f, cx + s * 1.55f, cy - s * 0.20f, cx, cy + s * 0.86f)
                p.close()
                if (filled) {
                    icon.style = Paint.Style.FILL
                    canvas.drawPath(p, icon)
                } else {
                    icon.style = Paint.Style.STROKE
                    icon.strokeWidth = 1.7f * d
                    canvas.drawPath(p, icon)
                }
            }
            4 -> { // 更多（三点）
                val rad = min(width, height) * 0.075f
                val gap = min(width, height) * 0.28f
                canvas.drawCircle(cx - gap, cy, rad, icon)
                canvas.drawCircle(cx, cy, rad, icon)
                canvas.drawCircle(cx + gap, cy, rad, icon)
            }
        }
    }
}

/**
 * 锁屏背景：完全照搬手机播放页（player_page 的 60/40 版式）。
 *
 * 上半：原尺寸封面 centerCrop（不模糊、不压暗），底部 90dp 渐变接到纯色；
 * 下半：纯色 = 封面主色压暗 12%（和播放页 `bg = alphaBlend(black12%, accent)` 一致）。
 * 主色用与 Dart `CoverPalette` 同一套分桶算法 + `_usable()` 钳制，
 * 所以同一首歌在锁屏和播放页里是同一个颜色。
 */
private class LockBgView(context: Context) : View(context) {
    private var bmp: Bitmap? = null

    /**
     * 背景是「一次成型、反复显示」的：铺底模糊 + 主封面 + 四层渐变，
     * 以前每次 onDraw 都要把这些重画一遍（全屏 24px 位图放大 + 5 个
     * LinearGradient + 色彩矩阵），锁屏常驻时就是持续的主线程开销。
     * 现在改成合成到一张缓存位图，onDraw 只做一次 drawBitmap。
     */
    private var cache: Bitmap? = null

    /** 合成代次：切歌/尺寸变化时 +1，旧任务回来发现代次不对直接丢弃。 */
    @Volatile
    private var gen = 0

    private val main = Handler(Looper.getMainLooper())

    /**
     * 主封面：原图亮度 + 高饱和（3.0）+ 暗部 -3，
     * 颜色比播放页更浓一档，但仍然保留原图的高光与细节。
     */
    private val img = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG).apply {
        colorFilter = android.graphics.ColorMatrixColorFilter(
            android.graphics.ColorMatrix().apply {
                setSaturation(3.0f)
                postConcat(
                    android.graphics.ColorMatrix(
                        // 饱和 3.0 + 暗部 -3：颜色更浓更实。
                        // 亮度保持原图（再乘倍数会直接过曝成白板），
                        // 「加深」靠饱和与整屏 2% 压暗来体现。
                        floatArrayOf(
                            1f, 0f, 0f, 0f, -3f,
                            0f, 1f, 0f, 0f, -3f,
                            0f, 0f, 1f, 0f, -3f,
                            0f, 0f, 0f, 1f, 0f
                        )
                    )
                )
            }
        )
    }

    private val rect = RectF()

    /** 封面主色（与播放页 accent 一致）。 */
    var accent: Int = Color.parseColor("#51607A")
        private set

    /** 纯色区底色：主色压暗 12%，与播放页 backgroundColor 一致。 */
    var base: Int = Color.parseColor("#47546B")
        private set

    var onAccent: ((Int) -> Unit)? = null

    fun setBitmap(b: Bitmap?) {
        bmp = b
        if (b == null) {
            val old = cache
            cache = null
            try {
                old?.recycle()
            } catch (_: Throwable) {
            }
            invalidate()
            return
        }
        // 不清掉旧缓存：新封面合成只要几十毫秒，这段时间继续显示上一张背景，
        // 比先闪一下深色底更顺，合成完再无缝替换（切歌观感更快）。
        invalidate()
        buildAsync()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        buildAsync()
    }

    /**
     * 后台线程把「铺底 + 主封面 + 渐变」合成成一张位图。
     *
     * 以前这些都在 onDraw 里做：锁屏常驻时每次重绘都要全屏放大一张位图、
     * 建 5 个 LinearGradient、跑两次色彩矩阵，主线程直接被拖住（切歌、点
     * 按钮都发涩）。现在合成只做一次，onDraw 退化成一次 drawBitmap。
     * 用 RGB_565 存：整屏 1080×2400 约占 5MB，比 ARGB 省一半，且背景不透明。
     */
    private fun buildAsync() {
        val b = bmp ?: return
        val w = width
        val h = height
        if (w <= 0 || h <= 0 || b.width <= 0 || b.height <= 0) return
        val myGen = ++gen
        Thread {
            var out: Bitmap? = null
            try {
                if (gen != myGen) return@Thread
                val a = accentOf(b)
                if (gen != myGen) return@Thread
                out = Bitmap.createBitmap(w, h, Bitmap.Config.RGB_565)
                val c = Canvas(out)
                c.drawColor(Color.parseColor("#0A0B10"))
                paintInto(c, b, a, w.toFloat(), h.toFloat())
                main.post {
                    if (gen != myGen) {
                        try {
                            out.recycle()
                        } catch (_: Throwable) {
                        }
                        return@post
                    }
                    val old = cache
                    cache = out
                    accent = a
                    base = shade(a, 0.88f)
                    onAccent?.invoke(a)
                    try {
                        old?.recycle()
                    } catch (_: Throwable) {
                    }
                    invalidate()
                }
            } catch (_: Throwable) {
                try {
                    out?.recycle()
                } catch (_: Throwable) {
                }
            }
        }.start()
    }

    /** 真正的合成逻辑（后台线程跑，所有 Paint 用局部变量，不和 onDraw 抢）。 */
    private fun paintInto(
        c: Canvas,
        b: Bitmap,
        accent: Int,
        w: Float,
        h: Float,
    ) {
        val imgP = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG).apply {
            isDither = true
            (img.colorFilter)?.let { colorFilter = it }
        }
        val fadeP = Paint(Paint.ANTI_ALIAS_FLAG).apply { isDither = true }
        val r = RectF()

        // ① 主封面：cover 铺满整屏 —— 不再分「上面封面 + 下面纯色」两块，
        //    任意比例的封面都按「取大到铺满、居中裁切」处理，整屏就是一张壁纸。
        val s = max(w / b.width, h / b.height)
        val dw = b.width * s
        val dh = b.height * s
        val left = (w - dw) / 2f
        val top = (h - dh) / 2f
        r.set(left, top, left + dw, top + dh)
        c.drawBitmap(b, null, r, imgP)

        // ② 整屏再压 12% 暗色：在「原图亮度」基础上再深一档
        c.drawColor(Color.argb(5, 0, 0, 0))

        // ③ 顶部轻度压暗：只为让状态栏 / 日期 / 大时钟在浅色封面上也读得清，
        //    不再是整屏蒙一层灰黑（那会把画面压成「发浅」的感觉）
        fadeP.shader = LinearGradient(
            0f, 0f, 0f, h * 0.30f,
            intArrayOf(Color.parseColor("#73000000"), Color.TRANSPARENT),
            floatArrayOf(0f, 1f),
            Shader.TileMode.CLAMP
        )
        c.drawRect(0f, 0f, w, h * 0.30f, fadeP)

        // ④ 底部压暗：玻璃卡片与底部两个按钮有依托
        fadeP.shader = LinearGradient(
            0f, h * 0.42f, 0f, h,
            intArrayOf(
                Color.TRANSPARENT,
                Color.parseColor("#6B000000"),
                Color.parseColor("#C4000000")
            ),
            floatArrayOf(0f, 0.55f, 1f),
            Shader.TileMode.CLAMP
        )
        c.drawRect(0f, h * 0.42f, w, h, fadeP)
        fadeP.shader = null
    }

    private fun dp(v: Float) = v * resources.displayMetrics.density

    /** 通道整体乘一个系数（等价于 alphaBlend 一层黑）。 */
    private fun shade(c: Int, k: Float): Int = Color.rgb(
        (Color.red(c) * k).toInt().coerceIn(0, 255),
        (Color.green(c) * k).toInt().coerceIn(0, 255),
        (Color.blue(c) * k).toInt().coerceIn(0, 255)
    )

    /**
     * 移植 Dart `CoverPalette._dominant`：
     * 缩到 32×32 → 4bit 分桶 → 按「出现次数 + 饱和度」打分取最高分桶 → 求均值
     * → `_usable()` 把亮度钳到 0.26~0.44、饱和度补到 ≥0.42。
     * 播放页用的是同一套，所以两边颜色能对上。
     */
    private fun accentOf(b: Bitmap): Int {
        try {
            val n = 32
            val sm = Bitmap.createScaledBitmap(b, n, n, true)
            val buckets = HashMap<Int, DoubleArray>()
            for (y in 0 until n) {
                for (x in 0 until n) {
                    val c = sm.getPixel(x, y)
                    if (Color.alpha(c) < 200) continue
                    val r = Color.red(c)
                    val g = Color.green(c)
                    val bl = Color.blue(c)
                    val mx = max(r, max(g, bl))
                    val mn = min(r, min(g, bl))
                    val lightness = (mx + mn) / 510.0
                    if (lightness < 0.06 || lightness > 0.95) continue
                    val denom = 255 - kotlin.math.abs(mx + mn - 255)
                    val sat = if (mx == mn || denom == 0) 0.0 else (mx - mn).toDouble() / denom
                    val key = ((r shr 4) shl 8) or ((g shr 4) shl 4) or (bl shr 4)
                    val acc = buckets.getOrPut(key) { DoubleArray(5) }
                    acc[0] += r.toDouble()
                    acc[1] += g.toDouble()
                    acc[2] += bl.toDouble()
                    acc[3] += 1.0
                    acc[4] += 1.0 + sat * 2.4
                }
            }
            sm.recycle()
            if (buckets.isEmpty()) return accent
            var best = buckets.values.first()
            for (v in buckets.values) if (v[4] > best[4]) best = v
            val cnt = if (best[3] <= 0.0) 1.0 else best[3]
            val raw = Color.rgb(
                (best[0] / cnt).toInt().coerceIn(0, 255),
                (best[1] / cnt).toInt().coerceIn(0, 255),
                (best[2] / cnt).toInt().coerceIn(0, 255)
            )
            return usable(raw)
        } catch (_: Throwable) {
            return accent
        }
    }

    /** 对应 Dart `_usable`：太亮压到 0.44、太暗抬到 0.30，饱和度至少 0.42。 */
    private fun usable(c: Int): Int {
        val r = Color.red(c) / 255f
        val g = Color.green(c) / 255f
        val b = Color.blue(c) / 255f
        val mx = max(r, max(g, b))
        val mn = min(r, min(g, b))
        val d = mx - mn
        var l = (mx + mn) / 2f
        var s = if (d == 0f) 0f else d / (1f - kotlin.math.abs(2f * l - 1f))
        var h = (when {
            d == 0f -> 0f
            mx == r -> ((g - b) / d + 6f) % 6f
            mx == g -> (b - r) / d + 2f
            else -> (r - g) / d + 4f
        }) * 60f
        if (l > 0.55f) l = 0.44f
        if (l < 0.26f) l = 0.30f
        if (s < 0.42f) s = 0.42f
        // HSL → RGB（Color.HSVToColor 是 HSV，不能直接用）
        val cc = (1f - kotlin.math.abs(2f * l - 1f)) * s
        val x = cc * (1f - kotlin.math.abs((h / 60f) % 2f - 1f))
        val m = l - cc / 2f
        val rgb = when {
            h < 60f -> floatArrayOf(cc, x, 0f)
            h < 120f -> floatArrayOf(x, cc, 0f)
            h < 180f -> floatArrayOf(0f, cc, x)
            h < 240f -> floatArrayOf(0f, x, cc)
            h < 300f -> floatArrayOf(x, 0f, cc)
            else -> floatArrayOf(cc, 0f, x)
        }
        return Color.rgb(
            ((rgb[0] + m) * 255f).toInt().coerceIn(0, 255),
            ((rgb[1] + m) * 255f).toInt().coerceIn(0, 255),
            ((rgb[2] + m) * 255f).toInt().coerceIn(0, 255)
        )
    }

    override fun onDraw(canvas: Canvas) {
        val w = width
        val h = height
        if (w <= 0 || h <= 0) return
        val c = cache
        // 绝大多数帧只做一次贴图：合成在 onSizeChanged / setBitmap 时已经做好
        if (c != null && !c.isRecycled && c.width == w && c.height == h) {
            canvas.drawBitmap(c, 0f, 0f, null)
            return
        }
        // 合成还没回来：先铺深色底 + 主封面顶上，不闪黑，也不把合成塞回主线程
        canvas.drawColor(Color.parseColor("#0A0B10"))
        val b = bmp ?: return
        if (b.width <= 0 || b.height <= 0) return
        val wf = w.toFloat()
        val hf = h.toFloat()
        val s = max(wf / b.width, hf / b.height)
        val dw = b.width * s
        val dh = b.height * s
        val left = (wf - dw) / 2f
        val top = (hf - dh) / 2f
        rect.set(left, top, left + dw, top + dh)
        canvas.drawBitmap(b, null, rect, img)
    }

}
/** 锁屏顶部的小锁图标（描边，白色）。 */
private class LockIconView(context: Context) : View(context) {
    private val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
    }

    override fun onDraw(canvas: Canvas) {
        val d = resources.displayMetrics.density
        val cx = width / 2f
        val bw = 12f * d
        val bh = 9.5f * d
        val top = height / 2f - bh / 2f + 2.6f * d
        p.strokeWidth = 1.6f * d
        canvas.drawRoundRect(
            RectF(cx - bw / 2f, top, cx + bw / 2f, top + bh),
            2.4f * d, 2.4f * d, p
        )
        canvas.drawArc(
            RectF(cx - bw * 0.32f, top - 6.2f * d, cx + bw * 0.32f, top + 4.4f * d),
            180f, 180f, false, p
        )
    }
}

/** 卡片里的小封面（46dp 圆角方块）。 */
private class MiniCoverView(context: Context) : View(context) {
    private var bmp: Bitmap? = null
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
    private val bg = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#26FFFFFF") }
    private val clip = Path()
    private val rect = RectF()

    fun setBitmap(b: Bitmap?) {
        // 卡片里的封面只有 46dp：先缩到 2 倍显示尺寸再交出去，
        // 免得每帧都拿一张 1000+px 的大图做缩小采样（切歌/动画时很吃 GPU）。
        bmp = if (b == null || b.width <= 0 || b.height <= 0) {
            null
        } else {
            try {
                val side = (46f * resources.displayMetrics.density * 2f)
                    .toInt().coerceAtLeast(96)
                val scale = side.toFloat() / max(b.width, b.height)
                val w = (b.width * scale).toInt().coerceAtLeast(1)
                val h = (b.height * scale).toInt().coerceAtLeast(1)
                Bitmap.createScaledBitmap(b, w, h, true)
            } catch (_: Throwable) {
                b
            }
        }
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val d = resources.displayMetrics.density
        rect.set(0f, 0f, width.toFloat(), height.toFloat())
        clip.reset()
        clip.addRoundRect(rect, 10f * d, 10f * d, Path.Direction.CW)
        canvas.save()
        canvas.clipPath(clip)
        val b = bmp
        if (b != null && b.width > 0 && b.height > 0) {
            val scale = max(rect.width() / b.width, rect.height() / b.height)
            val dw = b.width * scale
            val dh = b.height * scale
            val l = rect.centerX() - dw / 2f
            val t = rect.centerY() - dh / 2f
            canvas.drawBitmap(b, null, RectF(l, t, l + dw, t + dh), paint)
        } else {
            canvas.drawRect(rect, bg)
        }
        canvas.restore()
    }
}

/** 底部圆形玻璃按钮：0 手电筒 / 1 相机。 */
private class RoundBtnView(context: Context, private val kind: Int) : View(context) {
    private val glass = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#38FFFFFF") }
    private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        color = Color.parseColor("#4DFFFFFF")
    }
    private val icon = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        style = Paint.Style.FILL
        strokeCap = Paint.Cap.ROUND
    }

    init {
        isClickable = true
    }

    override fun onDraw(canvas: Canvas) {
        val d = resources.displayMetrics.density
        val cx = width / 2f
        val cy = height / 2f
        val r = min(width, height) / 2f
        canvas.drawCircle(cx, cy, r, glass)
        ring.strokeWidth = d
        canvas.drawCircle(cx, cy, r - d / 2f, ring)

        // 图标按圆径缩放：按钮 60dp 时约 1.05 倍，图形不会缩在中间
        val k = (min(width, height) / (64f * d)).coerceIn(0.7f, 1.4f)
        canvas.save()
        canvas.scale(k, k, cx, cy)

        // 实心白色图标（和参考图一致）：手电筒 / 相机
        val shape = Path()
        shape.fillType = Path.FillType.WINDING
        if (kind == 0) {
            // 灯头横条
            val head = Path()
            head.addRoundRect(
                RectF(cx - 8.6f * d, cy - 13.4f * d, cx + 8.6f * d, cy - 8.6f * d),
                1.6f * d, 1.6f * d, Path.Direction.CW
            )
            // 灯罩（梯形收窄）
            val shade = Path()
            shade.moveTo(cx - 7.2f * d, cy - 8.2f * d)
            shade.lineTo(cx + 7.2f * d, cy - 8.2f * d)
            shade.lineTo(cx + 4.2f * d, cy - 2.0f * d)
            shade.lineTo(cx - 4.2f * d, cy - 2.0f * d)
            shade.close()
            // 筒身
            val body = Path()
            body.addRoundRect(
                RectF(cx - 3.6f * d, cy - 3.0f * d, cx + 3.6f * d, cy + 13.0f * d),
                1.8f * d, 1.8f * d, Path.Direction.CW
            )
            shape.op(head, shade, Path.Op.UNION)
            shape.op(shape, body, Path.Op.UNION)
            // 尾部小孔（挖空）
            val hole = Path()
            hole.addCircle(cx, cy + 9.6f * d, 1.15f * d, Path.Direction.CW)
            shape.op(shape, hole, Path.Op.DIFFERENCE)
        } else {
            // 机身
            val body = Path()
            body.addRoundRect(
                RectF(cx - 12.0f * d, cy - 6.0f * d, cx + 12.0f * d, cy + 10.4f * d),
                3.4f * d, 3.4f * d, Path.Direction.CW
            )
            // 顶部取景凸起
            val bump = Path()
            bump.addRoundRect(
                RectF(cx - 4.6f * d, cy - 9.2f * d, cx + 4.6f * d, cy - 5.0f * d),
                1.4f * d, 1.4f * d, Path.Direction.CW
            )
            shape.op(body, bump, Path.Op.UNION)
            // 镜头（挖空透出背景）
            val lens = Path()
            lens.addCircle(cx, cy + 2.0f * d, 4.4f * d, Path.Direction.CW)
            shape.op(shape, lens, Path.Op.DIFFERENCE)
        }
        canvas.drawPath(shape, icon)
        canvas.restore()
    }
}
