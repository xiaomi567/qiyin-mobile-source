package com.miumusic.miu_music

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.PixelFormat
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.SpannableString
import android.text.Spanned
import android.text.TextUtils
import android.text.style.AbsoluteSizeSpan
import android.text.style.ForegroundColorSpan
import android.text.style.StyleSpan
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.TextView

/**
 * 状态栏歌词（悬浮窗版）。
 *
 * 只有一行字，**没有背景块**：直接浮在状态栏区域，像系统自带的状态栏歌词。
 * 位置 / 宽度 / 颜色由设置页滑杆控制，播放时随进度逐行滚动。
 */
class LyricOverlay(private val context: Context) {

    private val main = Handler(Looper.getMainLooper())
    private var view: TextView? = null
    private var params: WindowManager.LayoutParams? = null
    private var wm: WindowManager? = null
    private var textColor: Int = Color.WHITE

    // 悬浮歌词字号（sp）与行数布局：2 = 原文 + 音译/翻译，3 = 再加一行翻译
    private var fontSizeSp: Float = 16f
    private var lineMode: Int = 2

    /// 位置锁定：true 时不响应拖动。
    private var locked: Boolean = false
    // 记住最近一行，改字号 / 切行数时立刻重绘，不用等下一句歌词
    private var lastMain: String = ""
    private var lastSub: String = ""
    private var lastTrans: String = ""

    // 0~1 比例：x 0=贴左 0.5=居中 1=贴右；y 0=最顶部（状态栏内）
    private var xFrac: Float = 0.5f
    private var yFrac: Float = 0.022f
    private var widthFrac: Float = 0.86f

    fun canDraw(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(context)
        } else true

    fun requestPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        try {
            val intent = Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:${context.packageName}")
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
        } catch (_: Throwable) {
        }
    }

    fun isShowing(): Boolean = view != null

    fun configure(
        x: Float?, y: Float?, width: Float?, color: Int?,
        fontSize: Float? = null, lines: Int? = null, lock: Boolean? = null
    ) {
        // 「锁定位置」：开启后拖动不再改变悬浮窗坐标，避免误触。
        if (lock != null) locked = lock
        if (x != null) xFrac = x.coerceIn(0f, 1f)
        if (y != null) yFrac = y.coerceIn(0f, 1f)
        if (width != null) widthFrac = width.coerceIn(0.3f, 1f)
        if (color != null && color != 0) textColor = color
        if (fontSize != null) fontSizeSp = fontSize.coerceIn(10f, 34f)
        if (lines != null) lineMode = if (lines >= 3) 3 else 2
        main.post {
            try {
                view?.setTextColor(textColor)
                view?.textSize = fontSizeSp
                // 字号 / 行数改了立刻重绘当前这一句
                view?.text = buildLyric(lastMain, lastSub, lastTrans)
                applyLayout()
            } catch (_: Throwable) {
            }
        }
    }

    fun show(text: String?) {
        if (!canDraw()) return
        main.post {
            try {
                if (view == null) build()
                lastMain = text?.takeIf { it.isNotBlank() } ?: "状态栏歌词已开启"
                view?.text = lastMain
                view?.visibility = View.VISIBLE
                applyLayout()
            } catch (_: Throwable) {
            }
        }
    }

    fun update(text: String?, sub: String? = null, trans: String? = null) {
        main.post {
            try {
                if (view == null) {
                    if (!canDraw()) return@post
                    build()
                }
                lastMain = text?.takeIf { it.isNotBlank() } ?: ""
                lastSub = sub?.takeIf { it.isNotBlank() } ?: ""
                lastTrans = trans?.takeIf { it.isNotBlank() } ?: ""
                view?.text = buildLyric(lastMain, lastSub, lastTrans)
            } catch (_: Throwable) {
            }
        }
    }

    /** 按双行 / 三行布局拼出带字号样式的多行歌词。缺音译时翻译自动上移，不留空行。 */
    private fun buildLyric(mainText: String, sub: String, trans: String): CharSequence {
        if (mainText.isEmpty()) return ""
        val second: String
        val third: String
        if (lineMode >= 3) {
            if (sub.isNotEmpty()) {
                second = sub
                third = trans
            } else {
                second = trans
                third = ""
            }
        } else {
            second = if (sub.isNotEmpty()) sub else trans
            third = ""
        }
        val parts = mutableListOf(mainText)
        if (second.isNotEmpty()) parts.add(second)
        if (third.isNotEmpty()) parts.add(third)
        if (parts.size == 1) {
            return SpannableString(mainText).apply {
                setSpan(
                    AbsoluteSizeSpan(fontSizeSp.toInt(), true),
                    0, mainText.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                )
            }
        }
        val full = parts.joinToString("\n")
        val sp = SpannableString(full)
        val subColor = Color.argb(
            200, Color.red(textColor), Color.green(textColor), Color.blue(textColor)
        )
        var start = 0
        parts.forEachIndexed { idx, p ->
            val end = start + p.length
            val size = if (idx == 0) fontSizeSp.toInt()
            else (fontSizeSp * 0.72f).toInt().coerceAtLeast(9)
            sp.setSpan(
                AbsoluteSizeSpan(size, true),
                start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
            )
            if (idx == 0) {
                sp.setSpan(
                    StyleSpan(Typeface.BOLD),
                    start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                )
                sp.setSpan(
                    ForegroundColorSpan(textColor),
                    start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                )
            } else {
                sp.setSpan(
                    StyleSpan(Typeface.NORMAL),
                    start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                )
                sp.setSpan(
                    ForegroundColorSpan(subColor),
                    start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                )
            }
            start = end + 1
        }
        return sp
    }

    fun hide() {
        main.post {
            try {
                view?.let { v ->
                    v.visibility = View.GONE
                    wm?.removeView(v)
                }
            } catch (_: Throwable) {
            }
            view = null
        }
    }

    private fun applyLayout() {
        val lp = params ?: return
        val w = wm ?: return
        val v = view ?: return
        val dm = context.resources.displayMetrics
        val sw = dm.widthPixels
        val sh = dm.heightPixels
        val widthPx = (sw * widthFrac).toInt()
        lp.width = widthPx
        lp.x = ((sw - widthPx) * xFrac).toInt()
        lp.y = (sh * yFrac).toInt()
        lp.gravity = Gravity.TOP or Gravity.START
        try {
            w.updateViewLayout(v, lp)
        } catch (_: Throwable) {
        }
    }

    private fun build() {
        val ctx = context
        wm = ctx.getSystemService(Context.WINDOW_SERVICE) as? WindowManager ?: return

        val tv = TextView(ctx).apply {
            setTextColor(textColor)
            textSize = fontSizeSp
            typeface = Typeface.DEFAULT_BOLD
            maxLines = 3
            ellipsize = TextUtils.TruncateAt.END
            gravity = Gravity.CENTER
            includeFontPadding = false
            setLineSpacing(0f, 1.14f)
            // 没有背景块，只靠描影保证在浅色壁纸上也看得清
            setShadowLayer(8f, 0f, 1f, Color.parseColor("#E6000000"))
        }

        val lp = WindowManager.LayoutParams(
            (ctx.resources.displayMetrics.widthPixels * widthFrac).toInt(),
            WindowManager.LayoutParams.WRAP_CONTENT,
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            else
                @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
                or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
                or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
                or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            y = (ctx.resources.displayMetrics.heightPixels * yFrac).toInt()
            x = 0
        }

        // 拖动：按住移动即改比例，松手后记住
        var downX = 0f
        var downY = 0f
        var startX = 0
        var startY = 0
        tv.setOnTouchListener { _, e ->
            if (locked) return@setOnTouchListener true
            when (e.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX; downY = e.rawY
                    startX = lp.x; startY = lp.y
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dm = ctx.resources.displayMetrics
                    val sw = dm.widthPixels
                    val sh = dm.heightPixels
                    lp.x = (startX + (e.rawX - downX)).toInt()
                    lp.y = (startY + (e.rawY - downY)).toInt()
                    if (lp.width > 0 && lp.width < sw) {
                        xFrac = (lp.x.toFloat() / (sw - lp.width)).coerceIn(0f, 1f)
                    }
                    yFrac = (lp.y.toFloat() / sh).coerceIn(0f, 1f)
                    try {
                        wm?.updateViewLayout(tv, lp)
                    } catch (_: Throwable) {
                    }
                    true
                }
                else -> false
            }
        }

        wm?.addView(tv, lp)
        view = tv
        params = lp
    }
}
