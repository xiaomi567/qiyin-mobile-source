package com.miumusic.miu_music

import android.util.Log
import android.media.audiofx.BassBoost
import android.media.audiofx.Equalizer
import android.media.audiofx.LoudnessEnhancer
import android.media.audiofx.Virtualizer
import kotlin.math.ln
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.app.PendingIntent
import android.os.Build
import android.os.Bundle
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * 标准 FlutterActivity。原先继承 AudioServiceActivity 只为复用 audio_service 的
 * 共享引擎；现通知/媒体会话已改为原生实现（MiuMediaService），不再需要该基类。
 */
class MainActivity : FlutterActivity() {
    private var lyricOverlay: LyricOverlay? = null

    companion object {
        /** 媒体通知点击的 intent extra：Dart 侧用它决定是否直接打开播放页。 */
        const val EXTRA_OPEN_PLAYER = "miu_open_player"
    }

    /** 冷启动时从通知进来：等 Dart 侧来取（这时 MethodChannel 还没有 handler）。 */
    private var pendingOpenPlayer = false

    // ---- 锁屏播放页（原生悬浮窗）----
    private var lockOverlay: LockScreenOverlay? = null
    private var lockEnabled = false
    private var lastLockData: LockData? = null
    private var lockReceiver: android.content.BroadcastReceiver? = null
    private var channelRef: MethodChannel? = null
    private val ui = android.os.Handler(android.os.Looper.getMainLooper())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 引擎此时已 attach，先绑一次渠道，保证自定义方法一定可用
        flutterEngine?.let { bindChannel(it) }
        // 从媒体通知点进来的：先记下来，等 Dart 侧起来主动来取（打开播放页）
        pendingOpenPlayer = intent?.getBooleanExtra(EXTRA_OPEN_PLAYER, false) == true
        intent?.removeExtra(EXTRA_OPEN_PLAYER)
        applyEdgeToEdge()
        createPlaybackChannel()
        lyricOverlay = LyricOverlay(applicationContext)
        lockEnabled = getSharedPreferences("miu_settings", MODE_PRIVATE)
            .getBoolean("lock.screen.enabled", false)
        registerLockReceiver()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        // App 已在前台 / 后台存活：直接把「进播放页」推给 Dart
        if (intent.getBooleanExtra(EXTRA_OPEN_PLAYER, false)) {
            intent.removeExtra(EXTRA_OPEN_PLAYER)
            ui.postDelayed({ fireOpenPlayer() }, 260)
        }
    }

    /** 通知栏点击 → 落到播放页（复用锁屏上滑的 lockAction/enter 通道）。 */
    private fun fireOpenPlayer() {
        try {
            channelRef?.invokeMethod(
                "lockAction",
                mapOf("action" to "enter", "value" to 0L)
            )
        } catch (_: Throwable) {
        }
    }

    /**
     * 锁屏播放页的显示时机：
     *  - 息屏（随后系统进入锁屏）→ 延时 800ms 用缓存的一帧数据浮上去；
     *  - 解锁（USER_PRESENT）或回到 App → 立刻撤掉；
     *  - 亮屏但仍在锁屏（有人脸/密码未解）→ 保持显示。
     */
    private fun registerLockReceiver() {
        if (lockReceiver != null) return
        val r = object : android.content.BroadcastReceiver() {
            override fun onReceive(c: Context?, intent: Intent?) {
                when (intent?.action) {
                    Intent.ACTION_SCREEN_OFF -> ui.postDelayed({ maybeShowLock() }, 800)
                    Intent.ACTION_SCREEN_ON -> ui.postDelayed({
                        if (!isDeviceLocked()) hideLock()
                    }, 600)
                    Intent.ACTION_USER_PRESENT -> hideLock()
                }
            }
        }
        lockReceiver = r
        val f = android.content.IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        try {
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(r, f, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                registerReceiver(r, f)
            }
        } catch (_: Throwable) {
        }
    }

    private fun isDeviceLocked(): Boolean {
        return try {
            (getSystemService(Context.KEYGUARD_SERVICE) as android.app.KeyguardManager)
                .isKeyguardLocked
        } catch (_: Throwable) {
            false
        }
    }

    private fun ensureLockOverlay(): LockScreenOverlay =
        lockOverlay ?: LockScreenOverlay(applicationContext) { action, value ->
            try {
                channelRef?.invokeMethod(
                    "lockAction",
                    mapOf("action" to action, "value" to value)
                )
            } catch (_: Throwable) {
            }
        }.also { lockOverlay = it }

    private fun maybeShowLock() {
        if (!lockEnabled || !isDeviceLocked()) return
        val d = lastLockData ?: return
        if (d.title.isBlank()) return
        // 自定义锁屏页是真正的 Activity（setShowWhenLocked(true)），
        // 由系统允许压在锁屏之上，不需要「悬浮窗 / 显示在其他应用上层」权限；
        // 之前错误地用 canDraw()（悬浮窗权限）拦截，导致只开了「后台弹出界面」
        // 却始终浮不出。这里直接尝试浮出，被后台启动限制拦下时由系统原生
        // MediaStyle 媒体卡兜底显示封面与控件。
        LockActivity.show(this, d)
    }

    private fun hideLock() {
        try {
            LockActivity.hide()
        } catch (_: Throwable) {
        }
        try {
            lockOverlay?.hide()
        } catch (_: Throwable) {
        }
    }

    override fun onResume() {
        super.onResume()
        // 回到 App：锁屏页必须让位（否则会盖住播放页）
        hideLock()
    }

    override fun onDestroy() {
        try {
            lockReceiver?.let { unregisterReceiver(it) }
        } catch (_: Throwable) {
        }
        lockReceiver = null
        hideLock()
        super.onDestroy()
    }

    override fun onPostResume() {
        super.onPostResume()
        // 部分 ROM 在页面恢复时会重置 decorFitsSystemWindows，
        // 复位一次，避免下滑列表顶部又出现状态栏色块。
        applyEdgeToEdge()
    }

    /**
     * 强制沉浸式（内容延伸到状态栏 / 导航栏下方）。
     *
     * targetSdk 35 时系统默认开启 edge-to-edge，降到 34 后系统不再自动开启，
     * 表现为首页 / 我的歌单 / 设置页顶部出现一条状态栏色块（内容没布满状态栏）。
     * 这里显式开启，行为与 targetSdk 无关。
     */
    private fun applyEdgeToEdge() {
        try {
            WindowCompat.setDecorFitsSystemWindows(window, false)
            // API 35 起这两个属性已废弃且系统强制忽略，只在 34 及以下设置
            if (Build.VERSION.SDK_INT < 35) {
                @Suppress("DEPRECATION")
                window.statusBarColor = android.graphics.Color.TRANSPARENT
                @Suppress("DEPRECATION")
                window.navigationBarColor = android.graphics.Color.TRANSPARENT
            }
        } catch (_: Throwable) {
        }
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine? {
        // audio_service 复用缓存引擎：引擎可能在别的时机就已 attach，
        // configureFlutterEngine 不一定还会走，这里补注册一次，
        // 否则 Dart 侧调用自定义方法会抛 MissingPluginException。
        val engine = super.provideFlutterEngine(context)
        if (engine != null) bindChannel(engine)
        return engine
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        bindChannel(flutterEngine)
    }

    private var boundEngine: FlutterEngine? = null

    private fun bindChannel(engine: FlutterEngine) {
        if (boundEngine === engine) return
        boundEngine = engine
        // 锁屏上滑 → 解锁后直接落在播放页，画面从流光锁屏延续过去
        AuroraBus.onEnter = {
            try {
                channelRef?.invokeMethod(
                    "lockAction",
                    mapOf("action" to "enter", "value" to 0L)
                )
            } catch (_: Throwable) {
            }
        }
        LockActivity.onAction = { action, value ->
            try {
                channelRef?.invokeMethod(
                    "lockAction",
                    mapOf("action" to action, "value" to value)
                )
            } catch (_: Throwable) {
            }
        }
        val ch = MethodChannel(
            engine.dartExecutor.binaryMessenger,
            "com.miummusic.miu_music/native"
        )
        ch.setMethodCallHandler { call, result -> handleCall(call, result) }
        channelRef = ch

        // 调音 DSP 通道：EQ / 低频增强 / 声场 / 响度，挂在 audioSessionId 上
        val fxCh = MethodChannel(
            engine.dartExecutor.binaryMessenger,
            "com.miummusic.miu_music/audiofx"
        )
        fxCh.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "attach" -> {
                        val id = (call.argument<Number>("sessionId") ?: 0).toInt()
                        MiuAudioFx.attach(id)
                        result.success(true)
                    }
                    "apply" -> {
                        val cfg = call.arguments as? Map<*, *>
                        if (cfg != null) MiuAudioFx.applyConfig(cfg)
                        result.success(true)
                    }
                    "release" -> {
                        MiuAudioFx.release()
                        result.success(true)
                    }
                    // ---- 车机：回桌面（保留播放）/ 退出（先暂停再结束） ----
                "moveToBack" -> {
                    var ok = false
                    runOnUiThread {
                        try {
                            ok = moveTaskToBack(true)
                        } catch (_: Throwable) {
                        }
                        // 部分车机 moveTaskToBack 无效（Activity 是 singleTask /
                        // 前台服务把任务钉住）：直接发 HOME Intent 回桌面，
                        // 音乐继续由前台服务播放。
                        if (!ok) {
                            try {
                                val home = Intent(Intent.ACTION_MAIN).apply {
                                    addCategory(Intent.CATEGORY_HOME)
                                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                }
                                startActivity(home)
                                ok = true
                            } catch (_: Throwable) {
                            }
                        }
                    }
                    result.success(ok)
                }
                "exitApp" -> {
                    result.success(true)
                    runOnUiThread {
                        try {
                            stopService(Intent(this, MiuMediaService::class.java))
                        } catch (_: Throwable) {
                        }
                        try {
                            finishAndRemoveTask()
                        } catch (_: Throwable) {
                            try {
                                finishAffinity()
                            } catch (_: Throwable) {
                            }
                        }
                        // 车机上 finish 有时只回到上一个任务：延迟一点直接结束进程，
                        // 保证点「退出」是真的退出（播放已先暂停）。
                        android.os.Handler(android.os.Looper.getMainLooper())
                            .postDelayed({
                                android.os.Process.killProcess(android.os.Process.myPid())
                            }, 350)
                    }
                }
                else -> result.notImplemented()
                }
            } catch (t: Throwable) {
                result.error("fx", t.message, null)
            }
        }

        // 频谱通道：原生 Visualizer 采到的 8 段能量推给 Flutter，
        // 供播放页 / 锁屏的流光跟着音乐律动。
        EventChannel(
            engine.dartExecutor.binaryMessenger,
            "com.miummusic.miu_music/visualizer"
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                MiuVisualizer.sink = events
            }

            override fun onCancel(arguments: Any?) {
                MiuVisualizer.sink = null
                MiuVisualizer.instance.release()
            }
        })

        // 媒体通知通道：Dart 侧发起 start / update / stop，原生回传 mediaAction
        val mediaCh = MethodChannel(
            engine.dartExecutor.binaryMessenger,
            "com.miumusic.miu_music/media"
        )
        MiuMediaBridge.channel = mediaCh
        mediaCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    try {
                        startForegroundService(Intent(this, MiuMediaService::class.java))
                    } catch (_: Throwable) {
                    }
                    result.success(null)
                }
                "update" -> {
                    val args = call.arguments as? Map<*, *>
                    val svc = MiuMediaBridge.service
                    if (args != null) {
                        if (svc != null) {
                            svc.update(args)
                        } else {
                            // 服务还没起来：先缓存这一帧，再把服务拉起来
                            MiuMediaBridge.pending = args
                            try {
                                startForegroundService(
                                    Intent(this, MiuMediaService::class.java)
                                )
                            } catch (_: Throwable) {
                            }
                        }
                    }
                    result.success(null)
                }
                "stop" -> {
                    try {
                        stopService(Intent(this, MiuMediaService::class.java))
                    } catch (_: Throwable) {
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // 提前把 MediaSession 挂到系统上（只建会话、不占通知栏）。
        // vivo / OriginOS 的「首次播放状态栏不识别、第二次才正常」就是
        // 会话建立得太晚：SystemUI 在首播那一瞬间来不及绑定。
        // 这里在界面一打开就把会话置为 active，首播时只需要更新 metadata。
        try {
            startService(
                Intent(this, MiuMediaService::class.java)
                    .putExtra(MiuMediaService.EXTRA_WARM, true)
            )
        } catch (_: Throwable) {
        }
    }

    /** 当前安装包的签名证书 SHA-256（重签名后一定变）。 */
    private fun signingSha256(): String {
        return try {
            val pm = packageManager
            val certBytes: ByteArray? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                pm.getPackageInfo(packageName, android.content.pm.PackageManager.GET_SIGNING_CERTIFICATES)
                    .signingInfo?.apkContentsSigners?.firstOrNull()?.toByteArray()
            } else {
                @Suppress("DEPRECATION")
                pm.getPackageInfo(packageName, android.content.pm.PackageManager.GET_SIGNATURES)
                    .signatures?.firstOrNull()?.toByteArray()
            }
            if (certBytes == null) {
                ""
            } else {
                java.security.MessageDigest.getInstance("SHA-256")
                    .digest(certBytes)
                    .joinToString("") { "%02x".format(it) }
            }
        } catch (_: Throwable) {
            ""
        }
    }

    /** 官方签名证书 SHA-256（重签名后一定变）。 */
    private val officialSigning = "929a56a8d084adfa99751d22b0025f76d18dcd959c7e7f739cd0b6d9a509f376"

    /**
     * 挑战应答令牌：Dart 侧每次带一个随机 nonce 过来，这里用「真实签名 +
     * nonce」算 HASH 返回。只把 native 校验函数 hook 成恒 `ok=true` 的破解
     * 方式会答不出正确 token（它不知道真签名），Dart 侧比对失败即判篡改。
     * 提高改 smali / 内存补丁的门槛，正常用户零感知。
     */
    private fun integrityToken(nonce: String): String {
        return try {
            val raw = "${signingSha256()}|$nonce|miu.guard.v3"
            java.security.MessageDigest.getInstance("SHA-256")
                .digest(raw.toByteArray(Charsets.UTF_8))
                .joinToString("") { "%02x".format(it) }
        } catch (_: Throwable) {
            ""
        }
    }

    /**
     * 抓包 / 注入 / Hook / 二次打包环境探测。
     *
     * 只作为**软风险信号**上报，绝不用来拦截启动：很多正常用户会开 VPN、
     * 装了 Magisk / 抓包工具却从未针对本 App，一拦就误伤。硬拦截只保留
     * 「签名不符 / 挂调试器 / debuggable」这三项确定性证据（见 appIntegrity）。
     */
    private fun securityRisks(): List<String> {
        val out = mutableListOf<String>()
        // ① 系统 HTTP 代理（Charles / Fiddler / Burp 常用）
        try {
            val host = System.getProperty("http.proxyHost")
            if (!host.isNullOrEmpty()) out.add("http_proxy")
        } catch (_: Throwable) {}
        // ② VPN 传输（HttpCanary / 小黄鸟 / Packet Capture 走本地 VPN 抓包）
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val cm = getSystemService(Context.CONNECTIVITY_SERVICE)
                        as? android.net.ConnectivityManager
                val net = cm?.activeNetwork
                val caps = if (net != null) cm?.getNetworkCapabilities(net) else null
                if (caps != null &&
                    caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN)) {
                    out.add("vpn")
                }
            }
        } catch (_: Throwable) {}
        // ③ 进程被注入：Frida / Xposed / LSPosed / Riru / Substrate 的 so 特征。
        //    读 /proc/self/maps 逐行匹配，命中即停；文件不存在就跳过。
        try {
            val maps = java.io.File("/proc/self/maps")
            if (maps.exists()) {
                val marks = arrayOf(
                    "frida", "gadget", "gum-js-loop", "linjector",
                    "xposedbridge", "libriru", "liblsposed", "edxposed",
                    "sandhook", "libsubstrate", "libepic", "libwhale",
                    "zygisk", "magisk"
                )
                maps.bufferedReader().useLines { lines ->
                    for (line in lines) {
                        val low = line.lowercase()
                        if (marks.any { low.contains(it) }) {
                            out.add("injected")
                            break
                        }
                    }
                }
            }
        } catch (_: Throwable) {}
        // ④ ptrace 附加（动态调试 / 内存修改器）
        try {
            java.io.File("/proc/self/status").bufferedReader().useLines { lines ->
                for (line in lines) {
                    if (line.startsWith("TracerPid:")) {
                        val pid = line.substringAfter(":").trim().toIntOrNull() ?: 0
                        if (pid != 0) out.add("traced")
                        break
                    }
                }
            }
        } catch (_: Throwable) {}
        // ⑤ 常见抓包 / Hook 管理器是否已安装（存在 ≠ 正在攻击，仅记录）
        try {
            val probes = arrayOf(
                "com.guoshi.httpcanary", "com.guoshi.httpcanary.premium",
                "com.minhui.wifianalyzer", "app.greyshirts.sslcapture",
                "com.packet.capture", "org.proxydroid",
                "de.robv.android.xposed.installer", "org.lsposed.manager",
                "com.topjohnwu.magisk", "io.github.vvb2060.mahoshojo"
            )
            val pm = packageManager
            if (probes.any { p ->
                    try {
                        pm.getPackageInfo(p, 0)
                        true
                    } catch (_: Throwable) {
                        false
                    }
                }) out.add("sniffer_app")
        } catch (_: Throwable) {}
        // ⑥ 用户自装 CA（Android 7+ 默认已不信任用户 CA；这里再记一笔，
        //    配合 network_security_config 只信 system，抓包证书解不了 HTTPS）
        try {
            val cap = "com.android.certinstaller"
            packageManager.getPackageInfo(cap, 0)
            // 不额外判定"是否真装了用户证书"，避免遍历 KeyChain 拖慢启动
        } catch (_: Throwable) {}
        // ⑦ APK 从非常规路径加载（虚拟多开 / 分身 / 外置挂载的假包）
        try {
            val src = applicationInfo.sourceDir ?: ""
            if (src.isNotEmpty() &&
                !src.startsWith("/data/app/") &&
                !src.startsWith("/system/") &&
                !src.startsWith("/mnt/asec/") &&
                !src.startsWith("/vendor/")) {
                out.add("apk_path")
            }
        } catch (_: Throwable) {}
        return out
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        val overlay = lyricOverlay ?: LyricOverlay(applicationContext).also { lyricOverlay = it }
        when (call.method) {
                // ---- 通知栏点击进播放页：Dart 侧起来后主动来取一次 ----
                "consumeOpenPlayer" -> {
                    val pending = pendingOpenPlayer
                    pendingOpenPlayer = false
                    result.success(pending)
                }
                // ---- 完整性自检：重打包 / 二次签名 / 挂调试器 → ok=false ----
                //      v3：加挑战应答令牌 + 抓包/注入环境信号（信号只上报不拦）。
                "appIntegrity" -> {
                    val reasons = mutableListOf<String>()
                    val nonce = call.argument<String>("nonce") ?: ""
                    try {
                        val actual = signingSha256()
                        if (actual.isEmpty()) reasons.add("unsigned")
                        else if (!actual.equals(officialSigning, ignoreCase = true)) reasons.add("signature")
                    } catch (_: Throwable) {
                    }
                    try {
                        if ((applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0) {
                            reasons.add("debuggable")
                        }
                    } catch (_: Throwable) {
                    }
                    try {
                        if (android.os.Debug.isDebuggerConnected()) reasons.add("debugger")
                    } catch (_: Throwable) {
                    }
                    result.success(
                        mapOf(
                            "ok" to reasons.isEmpty(),
                            "reasons" to reasons,
                            "risks" to securityRisks(),
                            "token" to integrityToken(nonce),
                            "package" to packageName
                        )
                    )
                }
                // ---- 当前网络类型：wifi / ethernet / mobile / none ----
                // 供「边听边存 · 仅 WiFi 下自动缓存」判断，不引入额外依赖。
                "networkType" -> {
                    var type = "none"
                    try {
                        val cm = getSystemService(Context.CONNECTIVITY_SERVICE)
                                as android.net.ConnectivityManager
                        if (Build.VERSION.SDK_INT >= 23) {
                            val n = cm.activeNetwork
                            val caps = if (n != null) cm.getNetworkCapabilities(n) else null
                            when {
                                caps == null -> type = "none"
                                caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) -> type = "wifi"
                                caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_ETHERNET) -> type = "ethernet"
                                caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR) -> type = "mobile"
                                else -> type = "other"
                            }
                        } else {
                            @Suppress("DEPRECATION")
                            val info = cm.activeNetworkInfo
                            if (info == null || !info.isConnected) {
                                type = "none"
                            } else {
                                @Suppress("DEPRECATION")
                                type = when (info.type) {
                                    android.net.ConnectivityManager.TYPE_WIFI -> "wifi"
                                    android.net.ConnectivityManager.TYPE_ETHERNET -> "ethernet"
                                    android.net.ConnectivityManager.TYPE_MOBILE -> "mobile"
                                    else -> "other"
                                }
                            }
                        }
                    } catch (_: Throwable) {
                    }
                    result.success(type)
                }
                // ---- 删除本地音频文件（本地音乐长按多选删除）----
                "deleteAudio" -> {
                    val path = call.argument<String>("path") ?: ""
                    var ok = false
                    if (path.isNotEmpty()) {
                        try {
                            val f = java.io.File(path)
                            if (f.exists()) ok = f.delete()
                        } catch (_: Throwable) {}
                        // 一并清掉媒体库记录与缩略图缓存，否则列表里还留着
                        try {
                            contentResolver.delete(
                                android.provider.MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                                android.provider.MediaStore.Audio.Media.DATA + "=?",
                                arrayOf(path)
                            )
                        } catch (_: Throwable) {}
                        try {
                            android.media.MediaScannerConnection.scanFile(
                                applicationContext, arrayOf(path), null, null
                            )
                        } catch (_: Throwable) {}
                    }
                    result.success(ok)
                }
                // ---- 歌曲下载完成提醒（独立渠道，不跟媒体通知抢位置）----
                "notifyDownload" -> {
                    val title = call.argument<String>("title") ?: "下载完成"
                    val text = call.argument<String>("text") ?: ""
                    try {
                        val nm = getSystemService(NotificationManager::class.java)
                        val chId = "com.miumusic.miu_music.download"
                        if (Build.VERSION.SDK_INT >= 26 &&
                            nm.getNotificationChannel(chId) == null
                        ) {
                            nm.createNotificationChannel(
                                NotificationChannel(
                                    chId,
                                    "下载",
                                    NotificationManager.IMPORTANCE_DEFAULT
                                ).apply { description = "歌曲下载完成提醒" }
                            )
                        }
                        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                                (if (Build.VERSION.SDK_INT >= 23)
                                    PendingIntent.FLAG_IMMUTABLE else 0)
                        val pi = PendingIntent.getActivity(
                            this,
                            0,
                            Intent(this, MainActivity::class.java)
                                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                            flags
                        )
                        val notif = NotificationCompat.Builder(this, chId)
                            .setSmallIcon(applicationInfo.icon)
                            .setContentTitle(title)
                            .setContentText(text)
                            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
                            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
                            .setAutoCancel(true)
                            .setContentIntent(pi)
                            .build()
                        NotificationManagerCompat.from(this)
                            .notify((System.currentTimeMillis() % 100000).toInt() + 700000, notif)
                        result.success(true)
                    } catch (e: Throwable) {
                        result.success(false)
                    }
                }
                "openUrl" -> {
                    val url = call.argument<String>("url")
                    if (url.isNullOrBlank()) {
                        result.success(false)
                        return
                    }
                    // 直接 startActivity 会被部分国产 ROM（MIUI / HyperOS 等）
                    // 的「应用跳转」策略静默拦掉：Dart 侧拿到 true，用户却
                    // 什么都没看到。这里改用 chooser，跳转由系统弹层接管，
                    // 被拦时抛异常，Dart 侧会走「已复制」提示兜底。
                    var opened = false
                    val view = Intent(Intent.ACTION_VIEW, Uri.parse(url))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        .addCategory(Intent.CATEGORY_BROWSABLE)
                    try {
                        val chooser = Intent.createChooser(view, "打开下载链接")
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(chooser)
                        opened = true
                    } catch (e: Exception) {
                        try {
                            startActivity(view)
                            opened = true
                        } catch (e2: Exception) {
                            opened = false
                        }
                    }
                    result.success(opened)
                }
                "deviceInfo" -> {
                    // 机型信息（监测页按机型统计安装设备）
                    result.success(deviceInfoMap())
                }
                // ---- 本地音乐：走 MediaStore，比递归扫目录快且能拿到标签 ----
                "queryAudio" -> {
                    Thread {
                        val list = try {
                            queryAudioFiles()
                        } catch (e: Throwable) {
                            emptyList<Map<String, Any?>>()
                        }
                        runOnUiThread { result.success(list) }
                    }.start()
                }
                // ---- 目录扫描到的歌回写媒体库，下次能直接拿到标签/封面 ----
                "indexFiles" -> {
                    val paths = call.argument<List<String>>("paths") ?: emptyList()
                    Thread {
                        try {
                            if (paths.isNotEmpty()) {
                                android.media.MediaScannerConnection.scanFile(
                                    this@MainActivity, paths.toTypedArray(), null, null
                                )
                            }
                            runOnUiThread { result.success(true) }
                        } catch (e: Throwable) {
                            runOnUiThread { result.success(false) }
                        }
                    }.start()
                }
                // ---- 本地音乐：从音频文件里直接抠内嵌封面（不联网）----
                "extractCover" -> {
                    val path = call.argument<String>("path") ?: ""
                    val id = call.argument<String>("id") ?: ""
                    val uri = call.argument<String>("uri") ?: ""
                    Thread {
                        val out = try {
                            extractEmbeddedCover(path, id, uri)
                        } catch (e: Throwable) {
                            null
                        }
                        runOnUiThread { result.success(out) }
                    }.start()
                }
                // ---- 清空封面缓存（重新扫描时强制重取，修「封面一直是空的」）----
                "clearCoverCache" -> {
                    Thread {
                        try {
                            albumArtCache.clear()
                            java.io.File(cacheDir, "albumart").deleteRecursively()
                            java.io.File(cacheDir, "embedded").deleteRecursively()
                        } catch (_: Throwable) {
                        }
                        runOnUiThread { result.success(true) }
                    }.start()
                }
                // ---- 扫描设置：单文件探测（时长 / 标签 / 内嵌封面）----
                // 目录兜底扫描出来的歌没有元信息，滚动到哪就补到哪。
                "probeAudio" -> {
                    val path = call.argument<String>("path") ?: ""
                    val id = call.argument<String>("id") ?: ""
                    val uri = call.argument<String>("uri") ?: ""
                    Thread {
                        val out = try {
                            probeAudioFile(path, id, uri)
                        } catch (e: Throwable) {
                            null
                        }
                        runOnUiThread { result.success(out) }
                    }.start()
                }
                // ---- 保存图片到相册（走 MediaStore，无需额外权限）----
                "saveImage" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name")
                        ?: "qiyin_${System.currentTimeMillis()}.jpg"
                    if (bytes == null || bytes.isEmpty()) {
                        result.success(false)
                        return
                    }
                    try {
                        result.success(saveImageToGallery(bytes, name))
                    } catch (e: Throwable) {
                        result.success(false)
                    }
                }
                // ---- 桌面歌词（悬浮窗）----
                "overlayCanDraw" -> result.success(overlay.canDraw())
                "overlayRequest" -> {
                    overlay.requestPermission()
                    result.success(true)
                }
                "overlayShow" -> {
                    overlay.show(call.argument<String>("text"))
                    result.success(overlay.isShowing())
                }
                "overlayHide" -> {
                    overlay.hide()
                    result.success(true)
                }
                "overlayUpdate" -> {
                    overlay.update(
                        call.argument<String>("text"),
                        call.argument<String>("sub"),
                        call.argument<String>("trans")
                    )
                    result.success(true)
                }
                // ---- 扫描设置：所有文件访问权限（打通本地目录）----
                "hasAllFiles" -> result.success(hasAllFilesAccess())
                "requestAllFiles" -> result.success(openAllFilesAccessSettings())
                "overlayVisible" -> result.success(overlay.isShowing())
                "overlayConfig" -> {
                    overlay.configure(
                        call.argument<Double>("x")?.toFloat(),
                        call.argument<Double>("y")?.toFloat(),
                        call.argument<Double>("width")?.toFloat(),
                        call.argument<Number>("color")?.toInt(),
                        call.argument<Double>("fontSize")?.toFloat(),
                        call.argument<Number>("lines")?.toInt(),
                        call.argument<Boolean>("lock")
                    )
                    result.success(true)
                }
                // ---- 锁屏播放页 ----
                "lockCanDraw" -> result.success(ensureLockOverlay().canDraw())
                "lockRequest" -> {
                    // vivo / OriginOS：流光锁屏是系统允许的锁屏 Activity，
                    // 唯一可能挡住它的是「后台弹出界面 / 自启动」，
                    // 这个开关在应用详情 - 权限管理里，这里直接带用户过去。
                    try {
                        startActivity(
                            Intent(
                                android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                android.net.Uri.parse("package:$packageName")
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                    } catch (_: Throwable) {
                        try {
                            ensureLockOverlay().requestPermission()
                        } catch (_: Throwable) {
                        }
                    }
                    result.success(true)
                }
                "lockEnabled" -> {
                    lockEnabled = call.argument<Boolean>("on") ?: false
                    getSharedPreferences("miu_settings", MODE_PRIVATE)
                        .edit().putBoolean("lock.screen.enabled", lockEnabled).apply()
                    if (!lockEnabled) hideLock()
                    result.success(lockEnabled)
                }
                "lockUpdate" -> {
                    val d = LockData(
                        title = call.argument<String>("title") ?: "",
                        artist = call.argument<String>("artist") ?: "",
                        cover = call.argument<String>("cover") ?: "",
                        position = (call.argument<Number>("position") ?: 0).toLong(),
                        duration = (call.argument<Number>("duration") ?: 0).toLong(),
                        playing = call.argument<Boolean>("playing") ?: false,
                        liked = call.argument<Boolean>("liked") ?: false,
                        repeat = (call.argument<Number>("repeat") ?: 0).toInt(),
                    )
                    lastLockData = d
                    // 锁屏中收到数据就保证浮出：不再依赖 SCREEN_OFF 广播
                    // （vivo 息屏后 keyguard 状态延迟、或进程被冻过一会儿，
                    //   仅靠广播会「该显示时不显示」）。
                    if (lockEnabled && isDeviceLocked()) {
                        if (LockActivity.isShowing) {
                            LockActivity.update(d)
                        } else {
                            // 不依赖悬浮窗权限：LockActivity 是 setShowWhenLocked
                            // 的 Activity，只要系统允许后台启动即可浮出。
                            LockActivity.show(this, d)
                        }
                    }
                    result.success(true)
                }
                "lockHide" -> {
                    hideLock()
                    result.success(true)
                }
                // ---- 频谱（流光律动）----
                "vizAttach" -> {
                    val id = (call.argument<Number>("sessionId") ?: 0).toInt()
                    MiuVisualizer.instance.attach(id)
                    result.success(true)
                }
                "vizRelease" -> {
                    MiuVisualizer.instance.release()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
    }

    /// 专辑封面导出缓存：albumId -> 本地文件路径（-1 表示没有封面）
    private val albumArtCache = HashMap<Long, String?>()

    /**
     * 读取系统媒体库里的全部音乐。
     *
     * 比递归遍历 /storage/emulated/0 快一个数量级，而且能直接拿到
     * 标题 / 歌手 / 专辑 / 时长 / 专辑封面，不用自己解 ID3。
     */
    /**
     * 读取系统媒体库里的全部音乐。
     *
     * 小米 / HyperOS 会把下载目录、其它 App 保存的歌排除在媒体库之外，
     * 所以 Dart 侧还会再做一次目录扫描兜底；这里只负责把「库里有的」尽量取全：
     * 多存储卷（内置 + SD 卡）逐个查，且不再按 IS_MUSIC / 时长过滤。
     */
    private fun queryAudioFiles(): List<Map<String, Any?>> {
        val out = ArrayList<Map<String, Any?>>()
        val volumes = ArrayList<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                volumes.addAll(android.provider.MediaStore.getExternalVolumeNames(this))
            } catch (_: Throwable) {
                // 部分 ROM 不开放多卷枚举，退回主外部卷
            }
        }
        if (volumes.isEmpty()) {
            volumes.add(
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
                    android.provider.MediaStore.VOLUME_EXTERNAL
                else "external"
            )
        }
        val seen = HashSet<String>()
        for (volume in volumes) {
            try {
                queryAudioVolume(volume, out, seen)
            } catch (_: Throwable) {
                // 单个卷查询失败不影响其它卷
            }
        }
        return out
    }

    private fun queryAudioVolume(
        volume: String,
        out: MutableList<Map<String, Any?>>,
        seen: MutableSet<String>,
    ) {
        val cols = mutableListOf(
            android.provider.MediaStore.Audio.Media._ID,
            android.provider.MediaStore.Audio.Media.TITLE,
            android.provider.MediaStore.Audio.Media.ARTIST,
            android.provider.MediaStore.Audio.Media.ALBUM,
            android.provider.MediaStore.Audio.Media.ALBUM_ID,
            android.provider.MediaStore.Audio.Media.DURATION,
            android.provider.MediaStore.Audio.Media.SIZE,
            android.provider.MediaStore.Audio.Media.DATA,
            android.provider.MediaStore.Audio.Media.DISPLAY_NAME,
            android.provider.MediaStore.Audio.Media.DATE_ADDED,
            android.provider.MediaStore.Audio.Media.DATE_MODIFIED,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            cols.add(android.provider.MediaStore.MediaColumns.VOLUME_NAME)
        }
        // 码率（bit/s）：只有 API 30+ 的音频表带这一列，用来标 HQ
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            cols.add(android.provider.MediaStore.MediaColumns.BITRATE)
        }
        // 不按 IS_MUSIC 过滤：下载/缓存的歌常被系统标成 0（铃声、播客）。
        // 不按时长过滤：小米上大量歌曲时长索引为 0 或不准，带
        // `DURATION >= ...` 会整批漏掉；短音频统一交给 Dart 侧按设置过滤。
        val order = "${android.provider.MediaStore.Audio.Media.TITLE} COLLATE NOCASE ASC"
        val uri =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                android.provider.MediaStore.Audio.Media.getContentUri(volume)
            } else {
                android.provider.MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
            }
        contentResolver.query(uri, cols.toTypedArray(), null, null, order)?.use { c ->
            val volumeIdx =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    c.getColumnIndex(android.provider.MediaStore.MediaColumns.VOLUME_NAME)
                } else {
                    -1
                }
            val bitrateIdx =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    c.getColumnIndex(android.provider.MediaStore.MediaColumns.BITRATE)
                } else {
                    -1
                }
            while (c.moveToNext()) {
                val id = c.getLong(0)
                if (id <= 0) continue
                if (!seen.add("$volume:$id")) continue
                val duration = c.getLong(5)
                val albumId = c.getLong(4)
                val data = c.getString(7) ?: ""
                val name = c.getString(8) ?: if (data.isNotEmpty()) {
                    data.substringAfterLast('/')
                } else ""
                if (name.isEmpty()) continue
                val vol =
                    if (volumeIdx >= 0) c.getString(volumeIdx) ?: volume else volume
                val bitrateKbps =
                    if (bitrateIdx >= 0) (c.getLong(bitrateIdx) / 1000L).toInt() else 0
                val mediaUri =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        android.content.ContentUris.withAppendedId(
                            android.provider.MediaStore.Audio.Media.getContentUri(vol),
                            id
                        ).toString()
                    } else {
                        android.content.ContentUris.withAppendedId(
                            android.provider.MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                            id
                        ).toString()
                    }
                out.add(
                    mapOf(
                        "id" to id,
                        "title" to (c.getString(1) ?: name.substringBeforeLast('.')),
                        "artist" to (c.getString(2) ?: ""),
                        "album" to (c.getString(3) ?: ""),
                        "albumId" to albumId,
                        "duration" to duration,
                        "size" to c.getLong(6),
                        "path" to data,
                        "fileName" to name,
                        "addedAt" to c.getLong(9),
                        "modified" to c.getLong(10),
                        "uri" to mediaUri,
                        "cover" to exportAlbumArt(albumId),
                        "bitrate" to bitrateKbps,
                    )
                )
            }
        }
    }

    /** 把 MediaStore 里的专辑封面导成缓存文件（Flutter 侧才能直接画）。 */
    private fun exportAlbumArt(albumId: Long): String? {
        if (albumId <= 0) return null
        albumArtCache[albumId]?.let { return it.ifEmpty { null } }
        val dir = java.io.File(cacheDir, "albumart").apply { mkdirs() }
        val file = java.io.File(dir, "$albumId.jpg")
        if (file.exists() && file.length() > 0) {
            albumArtCache[albumId] = file.absolutePath
            return file.absolutePath
        }
        albumArtCache[albumId] = ""
        // 1) 传统专辑封面接口
        try {
            val uri = android.content.ContentUris.withAppendedId(
                android.net.Uri.parse("content://media/external/audio/albumart"),
                albumId
            )
            contentResolver.openInputStream(uri)?.use { input ->
                file.outputStream().use { output -> input.copyTo(output) }
            }
        } catch (_: Throwable) {
        }
        // 2) vivo / OriginOS 等 ROM 只认 Albums 表的 ALBUM_ART 路径
        if (!file.exists() || file.length() == 0L) {
            try {
                val albumUri = android.content.ContentUris.withAppendedId(
                    android.provider.MediaStore.Audio.Albums.EXTERNAL_CONTENT_URI,
                    albumId
                )
                @Suppress("DEPRECATION")
                val col = android.provider.MediaStore.Audio.Albums.ALBUM_ART
                contentResolver.query(albumUri, arrayOf(col), null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        val art = c.getString(0)
                        if (!art.isNullOrEmpty()) {
                            val src = java.io.File(art)
                            if (src.exists() && src.length() > 0) {
                                src.copyTo(file, overwrite = true)
                            }
                        }
                    }
                }
            } catch (_: Throwable) {
            }
        }
        return if (file.exists() && file.length() > 0) {
            albumArtCache[albumId] = file.absolutePath
            file.absolutePath
        } else {
            null
        }
    }

    /**
     * 依次尝试多种方式把探测源绑到 MediaMetadataRetriever：
     * content:// uri → 文件路径 → file:// 路径 → 文件描述符。
     *
     * vivo / OriginOS 上经常出现「路径能读、uri 读不了」或反过来，
     * 单一路径失败就一直没封面，所以这里全试一遍。
     */
    /** 用 fd 兜底读取时保持流不关闭（否则元数据读到一半就被关掉）。 */
    private var fdKeepAlive: java.io.FileInputStream? = null

    private fun bindRetriever(
        mmr: android.media.MediaMetadataRetriever,
        path: String,
        uri: String
    ): Boolean {
        val isContent = uri.startsWith("content://")
        if (isContent) {
            try {
                mmr.setDataSource(this, Uri.parse(uri))
                return true
            } catch (_: Throwable) {
            }
        }
        val paths = ArrayList<String>()
        if (path.isNotEmpty()) paths.add(path)
        if (uri.startsWith("file://")) {
            Uri.parse(uri).path?.let { if (it.isNotEmpty()) paths.add(it) }
        }
        for (p in paths) {
            try {
                mmr.setDataSource(p)
                return true
            } catch (_: Throwable) {
            }
            try {
                val f = java.io.File(p)
                if (f.exists() && f.length() > 0) {
                    try {
                        fdKeepAlive?.close()
                    } catch (_: Throwable) {
                    }
                    val ins = java.io.FileInputStream(f)
                    fdKeepAlive = ins
                    mmr.setDataSource(ins.fd)
                    return true
                }
            } catch (_: Throwable) {
            }
        }
        if (uri.isNotEmpty() && !isContent && !uri.startsWith("file://")) {
            try {
                mmr.setDataSource(this, Uri.parse(uri))
                return true
            } catch (_: Throwable) {
            }
        }
        return false
    }

    /**
     * 单文件探测：时长 / 标题 / 歌手 / 专辑 / 内嵌封面。
     * 目录兜底扫描出来的歌没有这些信息，滚动到哪就补到哪（不阻塞列表）。
     */
    private fun probeAudioFile(path: String, id: String, uri: String): Map<String, Any?>? {
        if (path.isEmpty() && uri.isEmpty()) return null
        val mmr = android.media.MediaMetadataRetriever()
        try {
            if (!bindRetriever(mmr, path, uri)) return null
            fun meta(key: Int): String =
                try {
                    mmr.extractMetadata(key)?.trim() ?: ""
                } catch (e: Throwable) {
                    ""
                }
            val title = meta(android.media.MediaMetadataRetriever.METADATA_KEY_TITLE)
            val artist = meta(android.media.MediaMetadataRetriever.METADATA_KEY_ARTIST)
                .ifEmpty {
                    meta(android.media.MediaMetadataRetriever.METADATA_KEY_ALBUMARTIST)
                }
            val album = meta(android.media.MediaMetadataRetriever.METADATA_KEY_ALBUM)
            val duration = try {
                mmr.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION)
                    ?.toLongOrNull() ?: 0L
            } catch (e: Throwable) {
                0L
            }
            val cover = try {
                extractEmbeddedCover(path, id, uri)
            } catch (e: Throwable) {
                null
            }
            // 音质：码率（bit/s → kbps）。采样率 / 位深要 API 31+ 才有，
            // 拿不到就让 Flutter 侧解析 FLAC 的 STREAMINFO 兜底。
            fun metaLong(key: Int): Long =
                try {
                    mmr.extractMetadata(key)?.toLongOrNull() ?: 0L
                } catch (e: Throwable) {
                    0L
                }
            val bitrate = (metaLong(android.media.MediaMetadataRetriever.METADATA_KEY_BITRATE) / 1000L)
                .toInt()
            val sampleRate =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    metaLong(android.media.MediaMetadataRetriever.METADATA_KEY_SAMPLERATE).toInt()
                } else {
                    0
                }
            val bitsPerSample =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    metaLong(android.media.MediaMetadataRetriever.METADATA_KEY_BITS_PER_SAMPLE)
                        .toInt()
                } else {
                    0
                }
            return mapOf(
                "title" to title,
                "artist" to artist,
                "album" to album,
                "duration" to duration,
                "cover" to cover,
                "bitrate" to bitrate,
                "sampleRate" to sampleRate,
                "bitsPerSample" to bitsPerSample,
            )
        } catch (e: Throwable) {
            return null
        } finally {
            try {
                mmr.release()
            } catch (_: Throwable) {
            }
        }
    }

    /**
     * 从音频文件本身抠出内嵌封面（ID3 APIC / MP4 covr / FLAC picture）。
     *
     * 系统媒体库里很多歌没有登记 album_id（尤其是下载到本地、文件名很乱的），
     * 这类歌的封面只能用 MediaMetadataRetriever 直接从文件里读。
     * 结果按文件缓存成 jpg，滚动列表时不会再反复解码。
     */
    private fun extractEmbeddedCover(path: String, id: String, uri: String = ""): String? {
        if (path.isEmpty() && uri.isEmpty()) return null
        val key = Integer.toHexString(
            (if (id.isNotEmpty()) id else path).hashCode()
        )
        val dir = java.io.File(cacheDir, "embedded").apply { mkdirs() }
        val file = java.io.File(dir, "$key.jpg")
        if (file.exists() && file.length() > 0) return file.absolutePath
        val mmr = android.media.MediaMetadataRetriever()
        return try {
            // 先按文件路径读（最快）；分区存储下读不了再换 content:// / fd
            if (!bindRetriever(mmr, path, uri)) return null
            val pic = mmr.embeddedPicture
            if (pic == null || pic.isEmpty()) return null
            file.outputStream().use { it.write(pic) }
            if (file.length() > 0) file.absolutePath else null
        } catch (e: Throwable) {
            null
        } finally {
            try {
                mmr.release()
            } catch (_: Throwable) {
            }
        }
    }

    /**
     * 机型信息：优先取系统市场名（如「小米15」「Redmi Note 17」「vivo S30」），
     * 拿不到再退回 Build.BRAND + Build.MODEL。
     */
    private fun deviceInfoMap(): Map<String, Any> {        val market = marketName()
        val model = market ?: ((Build.BRAND ?: "") + " " + (Build.MODEL ?: "")).trim()
        // ANDROID_ID：同一台设备 + 同一签名的 App 恒定，卸载重装也不变。
        // 卡密「一机一码」靠它绑定，重装后不用重新买码 / 重新找客服解绑。
        val androidId = runCatching {
            android.provider.Settings.Secure.getString(
                contentResolver,
                android.provider.Settings.Secure.ANDROID_ID
            ) ?: ""
        }.getOrDefault("")
        // 稳定设备指纹兜底：部分机型 / ROM 读不到 ANDROID_ID（返回空串），
        // 客户端就会退化成「随机 UUID」，用户清除软件数据后再进来就变成一台
        // 新设备，体验卡能不能重复领、卡密绑定是否还在都会乱。这里用硬件指纹
        // 做一段 SHA-1，清数据、重装都不变（同型号同 ROM 会相同，可接受）。
        val fid = runCatching {
            val raw = listOf(
                Build.FINGERPRINT ?: "", Build.HARDWARE ?: "", Build.BOARD ?: "",
                Build.MODEL ?: "", Build.DEVICE ?: "", Build.MANUFACTURER ?: ""
            ).joinToString("|")
            java.security.MessageDigest.getInstance("SHA-1")
                .digest(raw.toByteArray())
                .joinToString("") { b -> "%02x".format(b) }
        }.getOrDefault("")
        return mapOf(
            "brand" to (Build.BRAND ?: ""),
            "model" to model,
            "raw" to (Build.MODEL ?: ""),
            "android" to (Build.VERSION.RELEASE ?: ""),
            "sdk" to Build.VERSION.SDK_INT,
            "id" to androidId,
            "fid" to fid
        )
    }

    /**
     * 把图片字节写入系统相册。
     *
     * API 29+ 走 MediaStore + RELATIVE_PATH（写入 Pictures/栖音），不需要任何权限；
     * API 28 及以下回退到传统 EXTERNAL_CONTENT_URI + MediaScanner 扫描。
     */
    private fun saveImageToGallery(bytes: ByteArray, name: String): Boolean {
        val resolver = contentResolver
        // 赞赏码是 PNG，封面之类是 JPG：按扩展名给正确的 MIME，
        // 否则部分机型相册里看不到刚保存的图片。
        val mime = if (name.endsWith(".png", ignoreCase = true)) "image/png"
                   else "image/jpeg"
        val values = android.content.ContentValues().apply {
            put(android.provider.MediaStore.Images.Media.DISPLAY_NAME, name)
            put(android.provider.MediaStore.Images.Media.MIME_TYPE, mime)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                put(
                    android.provider.MediaStore.Images.Media.RELATIVE_PATH,
                    android.os.Environment.DIRECTORY_PICTURES + "/栖音"
                )
                put(android.provider.MediaStore.Images.Media.IS_PENDING, 1)
            }
        }
        val uri = resolver.insert(
            android.provider.MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values
        ) ?: return false
        try {
            resolver.openOutputStream(uri)?.use { out -> out.write(bytes) }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                values.clear()
                values.put(android.provider.MediaStore.Images.Media.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
            } else {
                android.media.MediaScannerConnection.scanFile(
                    applicationContext, arrayOf(uri.path), arrayOf(mime), null
                )
            }
            return true
        } catch (e: Throwable) {
            try { resolver.delete(uri, null, null) } catch (_: Throwable) {}
            return false
        }
    }

    /** 是否已授予「所有文件访问权限」（Android 11+ 为 MANAGE_EXTERNAL_STORAGE）。 */
    private fun hasAllFilesAccess(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            android.os.Environment.isExternalStorageManager()
        } else {
            true
        }

    /**
     * 打开本应用的「所有文件访问权限」设置页。
     * 逐个尝试系统页面：专属授权页 → 全局「所有文件」页 → 应用详情 → 设置首页。
     * 返回是否成功拉起（拉不起来时前端给明确提示，而不是「点了没反应」）。
     */
    private fun openAllFilesAccessSettings(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return true
        if (android.os.Environment.isExternalStorageManager()) return true
        val pkgUri = Uri.parse("package:$packageName")
        val candidates = listOf(
            Intent(
                android.provider.Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                pkgUri
            ),
            Intent(android.provider.Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION),
            Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS, pkgUri),
            Intent(android.provider.Settings.ACTION_SETTINGS),
        )
        for (intent in candidates) {
            try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
                return true
            } catch (_: Throwable) {
                // 换下一个入口
            }
        }
        return false
    }

    /** 读各厂商市场名系统属性，第一个非空即用；反射不可用时返回 null。 */
    private fun marketName(): String? {
        val keys = listOf(
            "ro.product.marketname",
            "ro.product.system.model",
            "ro.product.vendor.marketname",
            "ro.product.oppo_marketname",
            "ro.config.marketing_name",
            "ro.product.vendor.model"
        )
        for (k in keys) {
            try {
                val clazz = Class.forName("android.os.SystemProperties")
                val method = clazz.getMethod("get", String::class.java, String::class.java)
                val v = method.invoke(null, k, "") as? String
                if (!v.isNullOrBlank()) return v.trim()
            } catch (e: Throwable) {
                // 继续尝试下一个 key
            }
        }
        return null
    }

    /**
     * 预创建高优先级媒体通知渠道。
     * audio_service 会复用同名渠道；如果由插件创建，默认重要性偏低，
     * 部分机型不会在状态栏显示媒体卡片。
     */
    private fun createPlaybackChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel(
            "com.miummusic.miu_music.audio2",
            "栖音 播放",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "正在播放的音乐"
            setShowBadge(true)
            lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
            enableVibration(false)
            setSound(null, null)
        }
        manager.createNotificationChannel(channel)
    }
}

/**
 * 栖音调音 Pro 的原生 DSP 链（挂在 just_audio 的 audioSessionId 上）。
 *
 * 之前只用 just_audio 的 Equalizer：
 *  - 5 段曲线被硬映射到设备的段数，频点对不上 → 调了像没调；
 *  - 只有增益，没有低频增强 / 声场展宽 / 响度补偿 → 声音发闷、发虚、音量小。
 *
 * 现在四段串联：
 *  Equalizer(按频点插值) → BassBoost(下潜与量感) → Virtualizer(声场/通透) → LoudnessEnhancer(响度)
 * 所有参数都以「比例 0~1」从 Dart 传来，实际 dB / 强度按设备能力换算。
 */
object MiuAudioFx {
    private const val TAG = "MiuAudioFx"

    // 曲线锚点频率（Hz）：60 / 230 / 910 / 3.6k / 14k
    private val anchors = doubleArrayOf(60.0, 230.0, 910.0, 3600.0, 14000.0)

    private var sessionId = 0
    private var eq: Equalizer? = null
    private var bass: BassBoost? = null
    private var virt: Virtualizer? = null
    private var loud: LoudnessEnhancer? = null

    private var enabled = true
    private var curve: List<Double> = emptyList()
    private var strength = 1.0
    private var bassLevel = 0
    private var virtLevel = 0
    private var loudDb = 0.0

    /** EQ 最大提升量：固定 12dB，比设备默认的 15dB 保守一点，避免直接削顶。 */
    private const val MAX_EQ_DB = 12.0

    fun attach(id: Int) {
        if (id <= 0) return
        if (id == sessionId && eq != null) {
            apply()
            return
        }
        release()
        sessionId = id
        try {
            eq = Equalizer(0, id).apply { this.enabled = false }
        } catch (t: Throwable) {
            Log.w(TAG, "Equalizer 不可用: ${t.message}")
        }
        try {
            bass = BassBoost(0, id).apply { this.enabled = false }
        } catch (t: Throwable) {
            Log.w(TAG, "BassBoost 不可用: ${t.message}")
        }
        try {
            virt = Virtualizer(0, id).apply { this.enabled = false }
        } catch (t: Throwable) {
            Log.w(TAG, "Virtualizer 不可用: ${t.message}")
        }
        try {
            loud = LoudnessEnhancer(id).apply { this.enabled = false }
        } catch (t: Throwable) {
            Log.w(TAG, "LoudnessEnhancer 不可用: ${t.message}")
        }
        apply()
    }

    fun release() {
        try { eq?.enabled = false; eq?.release() } catch (_: Throwable) {}
        try { bass?.enabled = false; bass?.release() } catch (_: Throwable) {}
        try { virt?.enabled = false; virt?.release() } catch (_: Throwable) {}
        try { loud?.enabled = false; loud?.release() } catch (_: Throwable) {}
        eq = null
        bass = null
        virt = null
        loud = null
        sessionId = 0
    }

    /** Dart 侧下发的完整配置。字段缺失时保持原值。 */
    fun applyConfig(cfg: Map<*, *>) {
        (cfg["enabled"] as? Boolean)?.let { enabled = it }
        (cfg["strength"] as? Number)?.let { strength = it.toDouble().coerceIn(0.0, 1.0) }
        (cfg["bass"] as? Number)?.let { bassLevel = it.toInt().coerceIn(0, 1000) }
        (cfg["virtual"] as? Number)?.let { virtLevel = it.toInt().coerceIn(0, 1000) }
        (cfg["loudness"] as? Number)?.let { loudDb = it.toDouble().coerceIn(0.0, 10.0) }
        (cfg["curve"] as? List<*>)?.let { list ->
            curve = list.mapNotNull { (it as? Number)?.toDouble() }
        }
        apply()
    }

    fun apply() {
        val on = enabled && (strength > 0.01)
        applyEq(on)
        applyBass(on)
        applyVirtual(on)
        applyLoudness(on)
    }

    private fun applyEq(on: Boolean) {
        val e = eq ?: return
        try {
            if (!on || curve.isEmpty()) {
                e.enabled = false
                return
            }
            // 先开再写电平：部分 ROM 在 disabled 状态下写入会被重置（「调了没反应」的根因）
            e.enabled = true
            val range = e.bandLevelRange // 单位 millibel
            val lo = range[0].toDouble() / 100.0
            val hi = range[1].toDouble() / 100.0
            for (b in 0 until e.numberOfBands.toInt()) {
                val freq = e.getCenterFreq(b.toShort()) / 1000.0 // milliHz → Hz
                val ratio = interpolate(freq)
                var db = ratio * strength * MAX_EQ_DB
                if (db > hi) db = hi
                if (db < lo) db = lo
                e.setBandLevel(b.toShort(), (db * 100).toInt().toShort())
            }
        } catch (t: Throwable) {
            Log.w(TAG, "EQ 写入失败: ${t.message}")
        }
    }

    private fun applyBass(on: Boolean) {
        val b = bass ?: return
        try {
            val want = (bassLevel * strength).toInt().coerceIn(0, 1000)
            if (!on || want <= 0) {
                b.enabled = false
                return
            }
            if (!b.strengthSupported) return
            b.setStrength(want.toShort())
            b.enabled = true
        } catch (t: Throwable) {
            Log.w(TAG, "BassBoost 写入失败: ${t.message}")
        }
    }

    private fun applyVirtual(on: Boolean) {
        val v = virt ?: return
        try {
            val want = (virtLevel * strength).toInt().coerceIn(0, 1000)
            if (!on || want <= 0) {
                v.enabled = false
                return
            }
            if (!v.strengthSupported) return
            v.setStrength(want.toShort())
            v.enabled = true
        } catch (t: Throwable) {
            Log.w(TAG, "Virtualizer 写入失败: ${t.message}")
        }
    }

    private fun applyLoudness(on: Boolean) {
        val l = loud ?: return
        try {
            val target = (loudDb * strength).coerceIn(0.0, 10.0)
            if (!on || target <= 0.05) {
                l.enabled = false
                return
            }
            l.setTargetGain((target * 100).toInt())
            l.enabled = true
        } catch (t: Throwable) {
            Log.w(TAG, "LoudnessEnhancer 写入失败: ${t.message}")
        }
    }

    /** 按对数频率在 5 个锚点之间线性插值，得到该频段的目标比例。 */
    private fun interpolate(freq: Double): Double {
        if (curve.isEmpty()) return 0.0
        if (curve.size == 1) return curve[0]
        if (freq <= anchors[0]) return curve[0]
        val n = minOf(curve.size, anchors.size)
        if (freq >= anchors[n - 1]) return curve[n - 1]
        for (i in 0 until n - 1) {
            val f0 = anchors[i]
            val f1 = anchors[i + 1]
            if (freq in f0..f1) {
                val t = (ln(freq / f0) / ln(f1 / f0)).coerceIn(0.0, 1.0)
                return curve[i] + (curve[i + 1] - curve[i]) * t
            }
        }
        return curve[n - 1]
    }
}
