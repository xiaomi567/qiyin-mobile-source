package com.miumusic.miu_music

import android.app.*
import android.content.*
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.AudioAttributes
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.app.Notification
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.KeyEvent
import io.flutter.plugin.common.MethodChannel
import java.net.URL

/**
 * 栖音音乐原生媒体通知 + 媒体会话。
 *
 * 为什么不用 audio_service 的 notification：
 *   它的按钮走 `MediaButtonReceiver` 广播 + keycode 路由，在 vivo / OriginOS
 *   上被系统拦截/丢弃 —— 通知能显示、但点了没反应。
 *   这里所有按钮都用**显式 PendingIntent**（指向我们自己的 BroadcastReceiver），
 *   点击直接回 Dart，不经过 MediaSession keycode 路由，在任何国产 ROM 上都可靠。
 *
 * 媒体会话使用框架层 `android.media.session.MediaSession`（SDK 自带，无额外依赖）：
 *   - 让系统锁屏显示封面 + 标准播放控件（可靠的锁屏方案）
 *   - 让蓝牙 / 车载设备能控制播放
 */
object MiuMediaBridge {
    var channel: MethodChannel? = null
    var service: MiuMediaService? = null

    /** 服务还没起来时 Dart 推来的第一帧，起来后补上（否则首播通知一直是空的）。 */
    var pending: Map<*, *>? = null

    /** 原生收到按钮事件 → 反调 Dart 侧处理逻辑。 */
    fun fire(action: String, position: Long = 0) {
        // 按下就先跟手：把本地播放状态翻过去并立刻重绘通知 / 会话。
        // 以前要等 Dart 侧真正 pause() 完再回推（100~400ms，蓝牙 / 车机更久），
        // 通知栏那颗按钮就一直「按了不动」，连点两下还会反向。
        try {
            when (action) {
                "play" -> service?.applyPlaying(true)
                "pause" -> service?.applyPlaying(false)
                else -> {}
            }
        } catch (_: Throwable) {
        }
        try {
            channel?.invokeMethod("mediaAction", mapOf("action" to action, "position" to position))
        } catch (_: Throwable) {
        }
    }
}

class MiuMediaService : Service() {
    companion object {
        // v2：旧渠道 importance=LOW，vivo / OriginOS 把 LOW 的 MediaStyle 通知
        // 判成「静默通知」，锁屏只给收起态小横条，不铺开系统原生大封面卡片。
        // 换全新 ID（App 对已存在的渠道无法再提高 importance），首次创建即
        // DEFAULT，并继续保持静音 / 不震动 / 锁屏可见。
        const val CHANNEL_ID = "com.miumusic.miu_music.media.v2"
        const val NOTIF_ID = 4271

        /** 预热启动标记：只建会话，不占通知栏（见 onStartCommand）。 */
        const val EXTRA_WARM = "warm"
    }

    private var session: MediaSession? = null
    /** 是否已经 startForeground 过（预热启动时是 false）。 */
    private var foregrounded = false
    private var lastCover: String? = null
    private var lastTitle = ""
    private var lastArtist = ""
    private var lastAlbum = ""
    /** 当前歌词行：只在「歌词状态栏」开着时由 Dart 推送，空串=不显示。 */
    private var lastLyric = ""
    private var lastIsPlaying = false

    // 不再持有播放期间的 PARTIAL_WAKE_LOCK。
    // 1.46.45 曾为「退到后台断流」加了 10 小时常驻唤醒锁，结果 vivo / OriginOS
    // 把长时间持锁的应用判为后台高耗电，锁屏媒体面板（原子随身听 / 上岛的
    // 大封面卡片）不再渲染 —— 这正是 ≤1.46.44 能看到、1.46.45 起消失的分界原因
    // （1.46.44 与 1.46.45 的 MiuMediaService 逐指令差异只有这一处）。
    // 后台保活交给前台服务 startForeground + START_STICKY：进程优先级已是最高的
    // foreground，Doze 不会冻结；音频播放时 AudioTrack 本身也由系统持有内核锁。
    private var lastPos = 0L
    private var lastDur = 0L
    private var lastFav = false
    private var coverBitmap: Bitmap? = null

    /** 上一次下发的 metadata 指纹：没变化就不再 setMetadata。
     *  否则每秒重发一次（带着整篇歌词 JSON）会让 SystemUI 的锁屏岛反复重建。 */
    private var lastMetaSig = ""
    private var lastNotifSig = ""
    private val notifMgr by lazy { getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager }

    override fun onCreate() {
        super.onCreate()
        session = MediaSession(this, "MiuMedia").apply {
            setFlags(
                MediaSession.FLAG_HANDLES_MEDIA_BUTTONS
                        or MediaSession.FLAG_HANDLES_TRANSPORT_CONTROLS
            )
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() = MiuMediaBridge.fire("play")
                override fun onPause() = MiuMediaBridge.fire("pause")
                override fun onSkipToNext() = MiuMediaBridge.fire("next")
                override fun onSkipToPrevious() = MiuMediaBridge.fire("previous")
                override fun onSeekTo(pos: Long) = MiuMediaBridge.fire("seek", pos)
                override fun onStop() = MiuMediaBridge.fire("stop")
                // 原子岛 / 原子随身听上的收藏（心形）走这里。
                override fun onSetRating(rating: android.media.Rating) =
                    MiuMediaBridge.fire("favorite")
                // 队列里点到某一首：id 就是 setQueue 时的下标。
                override fun onSkipToQueueItem(id: Long) = MiuMediaBridge.fire("queue", id)
            }, Handler(Looper.getMainLooper()))
            // 声明支持「收藏」：OriginOS 的随身听卡片才会渲染心形并回调 onSetRating。
            // 1 = MediaSession.RATING_HEART（该常量未进公开 SDK，只能写字面量）。
            setRatingType(1)
            // 锁屏 / 通知上的整块封面可点：直接回到 App（SystemUI 读的就是这个 PendingIntent）
            setSessionActivity(openAppIntent())
            // 音频走本机扬声器，让系统把这条会话当成真正的媒体会话（音量键、音频焦点都跟着走）
            setPlaybackToLocal(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            isActive = true
        }
        MiuMediaBridge.service = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannel()
        // 预热启动（App 刚打开、还没点播放）：只把 MediaSession 建好并置为
        // active，不占通知栏、不 startForeground。
        //
        // 为什么要预热：vivo / OriginOS 的原子岛 + 状态栏媒体卡片，是在
        // 「会话已经存在」并且收到第一帧 metadata 时创建并绑定的。
        // 以前要等用户第一次点播放才 startForegroundService，SystemUI 那一下
        // 来不及绑定，表现就是「首次播放没有媒体状态栏，第二次才正常」。
        val warm = intent?.getBooleanExtra(EXTRA_WARM, false) == true
        val hasPending = MiuMediaBridge.pending != null
        if (warm && !hasPending && lastTitle.isEmpty()) {
            return START_NOT_STICKY
        }
        // 关键顺序：先把「服务启动前就到达的那一帧播放状态」灌进去，再
        // startForeground —— 这样第一帧通知就带着标题 / 封面 / MediaStyle，
        // 而不是先弹一条空通知再更新（OriginOS 会把空的那条判成「无媒体」，
        // 之后同 ID 的更新不再铺开大卡片）。
        MiuMediaBridge.pending?.let {
            MiuMediaBridge.pending = null
            update(it)
        }
        ensureForeground()
        return START_STICKY
    }

    /// 确保服务已经进入前台并挂上带媒体信息的通知。
    ///
    /// 预热启动时不调用；第一次 update（真正开始播放）时补上。
    private fun ensureForeground() {
        if (foregrounded) return
        try {
            ensureChannel()
            startForeground(NOTIF_ID, buildNotification())
            foregrounded = true
        } catch (_: Throwable) {
            // Android 12+ 在后台启动前台服务会抛 ForegroundServiceStartNotAllowed：
            // 忽略即可，Dart 侧后续 'start' 会走 startForegroundService 正常进入前台。
        }
    }

    override fun onBind(intent: Intent?) = null

    override fun onDestroy() {
        try {
            session?.release()
        } catch (_: Throwable) {
        }
        session = null
        MiuMediaBridge.service = null
        super.onDestroy()
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT >= 26) {
            if (notifMgr.getNotificationChannel(CHANNEL_ID) == null) {
                val c = NotificationChannel(
                    CHANNEL_ID,
                    "栖音音乐 播放",
                    // DEFAULT 才会被 vivo / OriginOS 当作标准媒体通知，锁屏铺开
                    // 系统原生大封面卡片；IMPORTANCE_LOW 一律降级成收起态小横条。
                    NotificationManager.IMPORTANCE_DEFAULT
                ).apply {
                    description = "播放控制与进度展示"
                    setShowBadge(false)
                    // 虽然提到 DEFAULT，仍然静音 / 不震动 / 不弹窗：
                    // 常驻媒体通知不该在每次切歌时响一声或亮屏。
                    setSound(null, null)
                    enableVibration(false)
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                }
                notifMgr.createNotificationChannel(c)
            }
        }
    }

    /**
     * 通知栏按钮的「乐观状态」：点下即翻，铃声还没停先让图标变。
     * Dart 侧真正完成 pause/play 后会推一帧 update 覆盖它。
     */
    fun applyPlaying(playing: Boolean) {
        if (lastIsPlaying == playing) return
        lastIsPlaying = playing
        refresh()
    }

    /** Dart 侧推来的一帧播放状态。 */
    fun update(args: Map<*, *>) {
        ensureChannel()
        (args["title"] as? String)?.let { lastTitle = it }
        (args["artist"] as? String)?.let { lastArtist = it }
        (args["album"] as? String)?.let { lastAlbum = it }
        // 歌词状态栏：空串也要收（关掉开关时用它把通知还原成歌手名）
        if (args.containsKey("lyric")) lastLyric = (args["lyric"] as? String) ?: ""
        lastIsPlaying = (args["isPlaying"] as? Boolean) ?: lastIsPlaying
        lastPos = (args["positionMs"] as? Number)?.toLong() ?: lastPos
        lastDur = (args["durationMs"] as? Number)?.toLong() ?: lastDur
        lastFav = (args["isFavorite"] as? Boolean) ?: lastFav
        // 预热启动的服务，第一次收到播放数据时才进前台。
        // 放在标题 / 歌手 / 封面都赋值之后：startForeground 用的那条通知
        // 第一帧就带着完整媒体信息，OriginOS 才不会把它当成「无媒体卡片」。
        ensureForeground()
        val cover = args["cover"] as? String
        if (cover != null && cover != lastCover) {
            lastCover = cover
            loadCover(cover)
        }
        // 播放队列：Dart 只在切歌 / 队列变化时推（force），这里整体重建一次。
        // 原子岛的「下一首」提示与队列跳播（onSkipToQueueItem）都依赖它。
        (args["queue"] as? List<*>)?.let { raw ->
            val items = mutableListOf<MediaSession.QueueItem>()
            raw.forEachIndexed { i, e ->
                val m = e as? Map<*, *>
                val title = m?.get("title") as? String
                if (!title.isNullOrEmpty()) {
                    val artist = m["artist"] as? String ?: ""
                    val desc = android.media.MediaDescription.Builder()
                        .setMediaId(i.toString())
                        .setTitle(title)
                        .setSubtitle(artist)
                        .build()
                    items.add(MediaSession.QueueItem(desc, i.toLong()))
                }
            }
            if (items.isNotEmpty()) {
                session?.setQueue(items)
                session?.setQueueTitle("播放列表")
                // 同步给 MediaBrowserService：vivo 原子随身听「完整功能」探测
                // 会绑定 BrowserService 浏览队列，绑上才给收藏 / 队列跳播。
                QiyinBrowser.items = items
                QiyinBrowser.notifyRoot()
            }
        }
        refresh()
    }

    private fun refresh() {
        updateSession()
        // 通知只在「显示内容」变化时重建：pos 每秒都在变，但通知本身不显示进度，
        // 每秒 notify 一次纯属浪费（OriginOS 上还会拖慢状态栏）。
        val sig = "$lastTitle\u0001$lastArtist\u0001$lastLyric\u0001$lastIsPlaying\u0001$lastFav\u0001" +
                System.identityHashCode(coverBitmap)
        if (sig == lastNotifSig) return
        lastNotifSig = sig
        try {
            notifMgr.notify(NOTIF_ID, buildNotification())
        } catch (_: Throwable) {
        }
    }

    private fun updateSession() {
        val sig = "$lastTitle\u0001$lastArtist\u0001$lastAlbum\u0001$lastDur\u0001" +
                "${lastCover ?: ""}\u0001${System.identityHashCode(coverBitmap)}"
        if (sig != lastMetaSig) {
            lastMetaSig = sig
            val meta = MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, lastTitle)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, lastArtist)
                .putString(MediaMetadata.METADATA_KEY_ALBUM, lastAlbum)
                // OriginOS 的原子岛 / 原子随身听读的是 DISPLAY_* 这一组键
                // （utils.p.s() 里按 DISPLAY_TITLE / DISPLAY_SUBTITLE / DISPLAY_ICON 取），
                // 普通 TITLE/ARTIST 它不认，所以两组都要写。
                .putString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE, lastTitle)
                .putString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE, lastArtist)
                .putString(MediaMetadata.METADATA_KEY_DISPLAY_DESCRIPTION, lastAlbum)
                .putString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST, lastArtist)
                .putLong(MediaMetadata.METADATA_KEY_DURATION, lastDur)
                .putLong(MediaMetadata.METADATA_KEY_TRACK_NUMBER, 1)
                .putLong(MediaMetadata.METADATA_KEY_NUM_TRACKS, 1)
            // 有些 ROM 不读 bitmap，只按 URI 自己加载封面（OriginOS 两种都试）。
            // 关键：vivo 原子岛 / 原子随身听是跨进程读这个 URI 的，私有目录的
            // file:// 它没权限读 → 封面一直加载不出。统一换成 content://
            // （NotiArtProvider 暴露），SystemUI 才能跨进程取到图。
            // URI 三键必须存在：vivo / OriginOS 先看 metadata 里有没有
            // ART_URI / ALBUM_ART_URI，有才铺开「大封面」布局，缺键就退化成
            // 收起态小横条（1.46.44 正是三个都写才自动出大封面的）。
            // 优先 content://（NotiArtProvider，SystemUI 可跨进程读取）；
            // 转不出来也要把原值写进去占位，绝不能整组不写。
            lastCover?.let { raw ->
                val artUri = toArtContentUri(raw) ?: raw
                meta.putString(MediaMetadata.METADATA_KEY_ART_URI, artUri)
                meta.putString(MediaMetadata.METADATA_KEY_ALBUM_ART_URI, artUri)
                meta.putString(MediaMetadata.METADATA_KEY_DISPLAY_ICON_URI, artUri)
            }
            // 锁屏大图同时写 ART / ALBUM_ART / DISPLAY_ICON：
            // 各家 SystemUI（原生、MIUI、OriginOS、HarmonyOS）取图的 key 不一致，
            // 三个都写才能保证「一定有封面」，缺一个就可能出现灰块。
            if (coverBitmap != null) {
                meta.putBitmap(MediaMetadata.METADATA_KEY_ART, coverBitmap)
                meta.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, coverBitmap)
                meta.putBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON, coverBitmap)
            }
            // setMetadata 走 Binder，个别 ROM 放不下三张 bitmap 会抛异常；
            // 必须吞掉，否则下面的 setPlaybackState 不执行，锁屏进度条会卡死。
            try {
                session?.setMetadata(meta.build())
            } catch (_: Throwable) {
                try {
                    val lean = MediaMetadata.Builder()
                        .putString(MediaMetadata.METADATA_KEY_TITLE, lastTitle)
                        .putString(MediaMetadata.METADATA_KEY_ARTIST, lastArtist)
                        .putString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE, lastTitle)
                        .putString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE, lastArtist)
                        .putLong(MediaMetadata.METADATA_KEY_DURATION, lastDur)
                    lastCover?.let { raw ->
                        val u = toArtContentUri(raw) ?: raw
                        lean.putString(MediaMetadata.METADATA_KEY_ART_URI, u)
                        lean.putString(MediaMetadata.METADATA_KEY_ALBUM_ART_URI, u)
                        lean.putString(MediaMetadata.METADATA_KEY_DISPLAY_ICON_URI, u)
                    }
                    session?.setMetadata(lean.build())
                } catch (_: Throwable) {
                }
            }
        }

        val actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
                PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SKIP_TO_NEXT or
                PlaybackState.ACTION_SKIP_TO_PREVIOUS or PlaybackState.ACTION_SEEK_TO or
                PlaybackState.ACTION_STOP or PlaybackState.ACTION_SET_RATING or
                PlaybackState.ACTION_SKIP_TO_QUEUE_ITEM
        val state = if (lastIsPlaying) PlaybackState.STATE_PLAYING
        else PlaybackState.STATE_PAUSED
        // 带 elapsedRealtime 的 setState：SystemUI 自己按 1x 速度推进进度条，
        // Dart 侧不必每秒推帧，锁屏上的时间也不会卡住不动。
        // 原子岛同样按 position + speed + updateTime 三者插值算进度，
        // 缺 updateTime 会一直停在 0:00。
        session?.setPlaybackState(
            PlaybackState.Builder()
                .setState(state, lastPos, if (lastIsPlaying) 1f else 0f, SystemClock.elapsedRealtime())
                .setBufferedPosition(if (lastDur > 0) lastDur else lastPos)
                .setActions(actions)
                .build()
        )
    }

    /**
     * file:///…/noti_art/<name> -> content://<applicationId>.notiart/noti_art/<name>。
     * 系统媒体面板靠这个 content:// 跨进程读封面（file:// 私有目录它没权限）。
     */
    private fun toArtContentUri(raw: String?): String? {
        if (raw.isNullOrEmpty()) return null
        val marker = "/noti_art/"
        val idx = raw.indexOf(marker)
        if (idx < 0) return null
        val name = raw.substring(idx + marker.length)
        if (name.isEmpty() || name.contains("/") || name.contains("\\") || name.contains("..")) {
            return null
        }
        return "content://$packageName.notiart/noti_art/$name"
    }

    private fun loadCover(src: String) {
        // 不先清空：新图解码完成前继续用上一张，避免锁屏封面闪成灰块。
        Thread {
            var bmp: Bitmap? = null
            try {
                bmp = if (src.startsWith("http")) {
                    val conn = (URL(src).openConnection() as java.net.HttpURLConnection).apply {
                        connectTimeout = 8000
                        readTimeout = 8000
                        setRequestProperty("User-Agent", "Mozilla/5.0")
                    }
                    conn.inputStream.use { BitmapFactory.decodeStream(it) }
                } else {
                    BitmapFactory.decodeFile(src.removePrefix("file://"))
                }
            } catch (_: Throwable) {
            }
            // 锁屏/通知只需要大图 640px，原图动辄 2000px，
            // 直接塞进 Notification 会触发 Binder 1MB 事务上限（TransactionTooLarge）。
            // 必须**居中裁成正方形**：vivo 原子岛 / 超级岛、部分锁屏按正方形
            // 展示封面，宽图或带黑边的横图会被裁掉两侧 / 上下留白，
            // 表现就是「封面显示不全」。
            bmp = bmp?.let { squareTo(it, 640) }
            if (bmp != null) coverBitmap = bmp
            refresh()
        }.start()
    }

    /// 居中裁成正方形并缩放到 max 边长。
    ///
    /// vivo 原子岛 / 超级岛等系统媒体面板按正方形渲染封面：非正方形图
    /// 会被系统按短边裁切（横图两侧内容直接看不到）或留黑边，用户体感
    /// 就是「歌曲封面显示不全」。统一在本地裁好正方形交给系统最稳。
    private fun squareTo(src: Bitmap, max: Int): Bitmap {
        val side = minOf(src.width, src.height).coerceAtLeast(1)
        val left = (src.width - side) / 2
        val top = (src.height - side) / 2
        var out = src
        if (left != 0 || top != 0 || side != src.width || side != src.height) {
            val cropped = Bitmap.createBitmap(src, left, top, side, side)
            if (cropped != src) src.recycle()
            out = cropped
        }
        if (side <= max) return out
        val scaled = Bitmap.createScaledBitmap(out, max, max, true)
        if (scaled != out) out.recycle()
        return scaled
    }

    private fun scaleTo(src: Bitmap, max: Int): Bitmap {
        val side = maxOf(src.width, src.height)
        if (side <= max) return src
        val ratio = max.toFloat() / side
        val out = Bitmap.createScaledBitmap(
            src,
            (src.width * ratio).toInt().coerceAtLeast(1),
            (src.height * ratio).toInt().coerceAtLeast(1),
            true
        )
        if (out != src) src.recycle()
        return out
    }

    /** 取封面平均色给通知着色：缩到 1x1 像素，开销可忽略；压暗保证白色控件可读。 */
    private fun dominantColor(src: Bitmap): Int {
        return try {
            val one = Bitmap.createScaledBitmap(src, 1, 1, true)
            val c = one.getPixel(0, 0)
            if (one != src) one.recycle()
            val r = ((c shr 16) and 0xFF) / 2
            val g = ((c shr 8) and 0xFF) / 2
            val bl = (c and 0xFF) / 2
            (0xFF000000.toInt()) or (r shl 16) or (g shl 8) or bl
        } catch (_: Throwable) {
            0xFF1B1B1E.toInt()
        }
    }

    private fun actionIntent(action: String, req: Int): PendingIntent {
        val i = Intent(this, MediaActionReceiver::class.java).apply {
            `package` = packageName
            putExtra("action", action)
        }
        return PendingIntent.getBroadcast(
            this, req, i,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
    }

    private fun openAppIntent(): PendingIntent {
        val intent = packageManager.getLaunchIntentForPackage(packageName)
        // 带上标记：点通知栏的「整条通知」直接落到播放页（MediaSession 封面点击同理）。
        // 冷启动时 MainActivity 记下这个 extra，Dart 起来后主动来取。
        intent?.putExtra("miu_open_player", true)
        return PendingIntent.getActivity(
            this, 0,
            intent?.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
    }

    private fun buildNotification(): Notification {
        // 框架层 Builder（不依赖 androidx.media，沙箱内该制品路径异常）。
        val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
            .setSmallIcon(R.drawable.miu_noti_icon)
            .setContentTitle(lastTitle.ifEmpty { "栖音音乐" })
            // 歌词状态栏开着且有歌词时，通知正文换成当前这一行，
            // 展开通知 / 锁屏就能直接看歌词；没有歌词就照常显示歌手。
            .setContentText(
                lastLyric.ifBlank { lastArtist }.ifBlank { "正在播放" }
            )
            .setContentIntent(openAppIntent())
            .setOngoing(true)
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setShowWhen(false)
            .setOnlyAlertOnce(true)
            // setSilent 是 API 26 才有的，minSdk 24 上会 NoSuchMethod；
            // 用老 API 静音，O+ 的静音由 channel（DEFAULT + sound=null）负责。
            .setSound(null)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // Android 12 起前台服务通知默认延迟 10 秒才显示，
            // 媒体通知必须立刻出现，否则刚播放那几秒锁屏是空的。
            b.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        if (coverBitmap != null) {
            b.setLargeIcon(coverBitmap)
        }
        // 媒体播放栏改为浅色：不再用封面主色染色（深色封面会把整条通知染黑），
        // 统一走系统浅色主题，下拉通知 / 锁屏卡片都清爽一致。
        // 顺带避免在 vivo / OriginOS 上被当成「富媒体卡片」铺成大封面。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                b.setColorized(false)
            } catch (_: Throwable) {
            }
        }

        b.addAction(R.drawable.miu_noti_prev, "上一首", actionIntent("previous", 1))
        if (lastIsPlaying) {
            b.addAction(R.drawable.miu_noti_pause, "暂停", actionIntent("pause", 2))
        } else {
            b.addAction(R.drawable.miu_noti_play, "播放", actionIntent("play", 2))
        }
        b.addAction(R.drawable.miu_noti_next, "下一首", actionIntent("next", 3))
        b.addAction(
            if (lastFav) R.drawable.miu_noti_heart_filled else R.drawable.miu_noti_heart_outline,
            "收藏",
            actionIntent("favorite", 4)
        )

        // API 21+：用框架层 Notification.MediaStyle 把通知绑定到 MediaSession，
        // 让系统锁屏原生显示「大封面 + 播放/暂停/上一首/下一首/收藏」控件 ——
        // 这是最可靠的跨 OEM 锁屏方案，OS 直接渲染，vivo/OriginOS 无法拦截。
        // 注意：不走 audio_service 的 MediaButtonReceiver 广播（vivo 会拦截），
        // 通知按钮仍用显式 PendingIntent 直连 Dart，硬件媒体键走 session 回调，
        // 两条路径互不依赖、均可靠。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
            val style = Notification.MediaStyle()
                .setMediaSession(session?.sessionToken)
                .setShowActionsInCompactView(0, 1, 2)
            b.setStyle(style)
        }
        return b.build()
    }
}

/** 通知栏按钮的显式接收器：直接回 Dart，规避 MediaSession keycode 路由在 vivo 上被丢的问题。 */
class MediaActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        val action = intent?.getStringExtra("action") ?: return
        MiuMediaBridge.fire(action, intent.getLongExtra("position", 0L))
    }
}

/**
 * 供系统（vivo 原子随身听 / 原子岛、Android Auto、蓝牙等）浏览播放队列的
 * 标准 MediaBrowserService。musicwidgetmix 只有成功绑定它，才认为当前
 * 前台媒体应用是「完整能力」的音乐 App，从而开放收藏、队列展示与跳播。
 */
class QiyinBrowser : android.service.media.MediaBrowserService() {

    companion object {
        /** 当前播放队列（与 MediaSession.setQueue 同一份数据）。 */
        @Volatile
        var items: List<MediaSession.QueueItem> = emptyList()

        private val subs = mutableListOf<android.service.media.MediaBrowserService.Result<MutableList<android.media.browse.MediaBrowser.MediaItem>>>()

        /** 队列变化后让已连接的浏览器端重新拉取。 */
        fun notifyRoot() {
            val snapshot = ArrayList(subs)
            for (r in snapshot) {
                try { r.sendResult(children()) } catch (_: Throwable) {}
                subs.remove(r)
            }
        }

        private fun children(): MutableList<android.media.browse.MediaBrowser.MediaItem> {
            val out = mutableListOf<android.media.browse.MediaBrowser.MediaItem>()
            for (q in items) {
                out.add(
                    android.media.browse.MediaBrowser.MediaItem(
                        q.description,
                        android.media.browse.MediaBrowser.MediaItem.FLAG_BROWSABLE
                                or android.media.browse.MediaBrowser.MediaItem.FLAG_PLAYABLE
                    )
                )
            }
            return out
        }
    }

    override fun onGetRoot(
        clientPackageName: String,
        clientUid: Int,
        rootHints: android.os.Bundle?
    ): BrowserRoot {
        // 对所有系统客户端开放（vivo / Auto / 蓝牙），浏览器端只能看到队列，无敏感数据。
        return BrowserRoot("queue", null)
    }

    override fun onLoadChildren(
        parentId: String,
        result: android.service.media.MediaBrowserService.Result<MutableList<android.media.browse.MediaBrowser.MediaItem>>
    ) {
        if (parentId != "queue") {
            result.sendResult(mutableListOf())
            return
        }
        result.detach()
        synchronized(subs) { subs.add(result) }
        // 立刻回一份数据，避免客户端等 notify 超时。
        try { result.sendResult(children()) } catch (_: Throwable) {}
    }
}

/** 标准媒体按钮接收器：耳机线控 / 蓝牙按键的 MEDIA_BUTTON 广播入口。 */
class MiuMediaButtonReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        if (intent?.action != Intent.ACTION_MEDIA_BUTTON) return
        val ev = intent.getParcelableExtra<KeyEvent>(Intent.EXTRA_KEY_EVENT) ?: return
        when (ev.action) {
            KeyEvent.ACTION_DOWN -> when (ev.keyCode) {
                KeyEvent.KEYCODE_MEDIA_PLAY -> MiuMediaBridge.fire("play")
                KeyEvent.KEYCODE_MEDIA_PAUSE -> MiuMediaBridge.fire("pause")
                KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_HEADSETHOOK ->
                    MiuMediaBridge.fire("toggle")
                KeyEvent.KEYCODE_MEDIA_NEXT -> MiuMediaBridge.fire("next")
                KeyEvent.KEYCODE_MEDIA_PREVIOUS -> MiuMediaBridge.fire("previous")
                KeyEvent.KEYCODE_MEDIA_STOP -> MiuMediaBridge.fire("stop")
            }
        }
    }
}
