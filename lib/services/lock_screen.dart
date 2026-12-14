import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'library_store.dart';
import 'player_service.dart';
import 'visualizer_service.dart';

/// 锁屏播放页（原生悬浮窗）。
///
/// 交互链路：
///   Dart 推一帧数据（歌名 / 歌手 / 封面 / 进度 / 播放态）
///     → 原生缓存；息屏进入锁屏时浮到锁屏上方
///     → 用户点按钮，原生回调 `lockAction`，这里转给 PlayerService。
///
/// 视觉由原生自绘（大封面 + 玻璃播放条），不吃 Flutter 引擎，
/// 所以锁屏时切歌/暂停不会掉帧，也不会因为引擎退出而消失。
class LockScreen {
  LockScreen._();

  static final LockScreen instance = LockScreen._();

  static const _channel = MethodChannel('com.miummusic.miu_music/native');
  static const _prefsKey = 'lock.screen.enabled';

  final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);

  /// 锁屏上滑进入 App：由 main 注册（打开播放页，接住锁屏的那一帧流光）。
  static VoidCallback? onEnter;

  bool _inited = false;
  int _lastPushMs = 0;
  Timer? _settleA;
  Timer? _settleB;

  /// 点完按钮后补推：真机切歌是异步的（要等音源解析 / 播放器回调），
  /// 只推一帧会停在旧歌名上，看起来像「点了没动」。
  void _settle(PlayerService player) {
    _settleA?.cancel();
    _settleB?.cancel();
    _settleA = Timer(const Duration(milliseconds: 240), () {
      unawaited(push(player, force: true));
    });
    _settleB = Timer(const Duration(milliseconds: 1000), () {
      unawaited(push(player, force: true));
    });
  }

  Future<void> init(PlayerService player) async {
    if (_inited) return;
    _inited = true;
    // 流光律动：订阅系统频谱（拿不到会自动走呼吸兜底）
    await VisualizerService.instance.init();
    player.androidAudioSessionIdStream.listen(
      VisualizerService.instance.attach,
      onError: (_) {},
    );
    unawaited(VisualizerService.instance.attach(player.androidAudioSessionId));
    _channel.setMethodCallHandler((MethodCall call) async {
      if (call.method != 'lockAction') return null;
      final args = (call.arguments as Map?) ?? const {};
      final action = '${args['action'] ?? ''}';
      final value = (args['value'] as num?)?.toInt() ?? 0;
      // 关键：这里绝不能 await 播放器操作。
      // next / prev 要解析音源（几百毫秒到几秒），一旦 await，整个通道会被
      // 串行卡住，后面连点上一首 / 下一首就全排队，锁屏上就是「点了没反应」。
      // 原生侧已经做了乐观更新（按钮立刻翻转、标题淡出），这里发出去就返回。
      void fire(Future<void> future) {
        future.catchError((Object _) {});
      }

      switch (action) {
        case 'toggle':
          fire(player.toggle());
          break;
        case 'next':
          fire(player.next());
          break;
        case 'prev':
          fire(player.previous());
          break;
        case 'seek':
          fire(player.seek(Duration(milliseconds: value)));
          break;
        case 'like':
          final t = player.current;
          if (t != null) {
            fire(
              LibraryStore.current?.toggleFavorite(t) ?? Future<void>.value(),
            );
          }
          break;
        case 'repeat':
          player.toggleRepeat();
          break;
        case 'close':
          unawaited(_channel.invokeMethod('lockHide').catchError((Object _) {}));
          break;
        case 'enter':
          // 上滑解锁：直接落在播放页，画面从流光锁屏延续过来
          onEnter?.call();
          break;
      }
      // 先回推一帧（原生乐观状态在这里对齐），再补两帧等真实数据到位，
      // 这样点下去 0ms 有反馈、切歌完成后立刻换成新歌名与新封面。
      unawaited(push(player, force: true));
      _settle(player);
      return null;
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      // 确保「沉浸式自绘锁屏」默认关：它用 setShowWhenLocked(true) 压在
      // 系统锁屏之上，一旦浮出就会盖住 vivo / OriginOS 的原生媒体卡片。
      // 真正让 1.46.45 起卡片消失的是 MiuMediaService 的常驻唤醒锁（已移除），
      // 这里只是把「不用开任何开关、锁屏就有系统卡片」的默认值再压实一次。
      // v3：上一版 v2 标记可能在用户装过的中间包里已写过，换新标记保证
      // 这次覆盖升级一定会再下发一次关态到原生 miu_settings。
      const migration = 'lock.screen.systemcard.v3';
      if (!(prefs.getBool(migration) ?? false)) {
        await prefs.setBool(migration, true);
        await prefs.setBool(_prefsKey, false);
      }
      enabled.value = prefs.getBool(_prefsKey) ?? false;
      // 显式同步原生（原生读的是 "miu_settings"，与 Flutter 的 prefs 不是同一份），
      // 关态也要下发，确保屏灭时不会再浮出自绘锁屏抢占系统媒体卡片。
      await _channel.invokeMethod('lockEnabled', {'on': enabled.value});
    } catch (_) {}
  }

  /// 旧版兼容入口：保留方法签名（shell 在 premium 时会调用），但**不再
  /// 自动把沉浸式锁屏打开**。系统原生锁屏媒体卡片优先，用户要沉浸式锁屏
  /// 到「设置 → 播放设置」手动打开即可。
  Future<void> restoreAfterUpgrade(PlayerService player) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      const flag = 'lock.screen.restore.v1';
      if (prefs.getBool(flag) ?? false) return;
      await prefs.setBool(flag, true);
      // 不再 setEnabled(true)：系统原生锁屏媒体卡片优先。
      // 用户若要沉浸式锁屏，到「设置 → 播放设置」手动打开，之后完全尊重。
    } catch (_) {}
  }

  /// 冷启动时从「媒体通知栏」点进来的：原生记了一个标记，
  /// Dart 侧起来后取一次，取到就直接落到播放页。
  Future<bool> consumeOpenPlayer() async {
    try {
      return await _channel.invokeMethod<bool>('consumeOpenPlayer') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> canDraw() async {    try {
      return await _channel.invokeMethod<bool>('lockCanDraw') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> requestPermission() async {
    try {
      await _channel.invokeMethod('lockRequest');
    } catch (_) {}
  }

  /// 开关。自定义锁屏页是真正的 Activity（setShowWhenLocked），不需要
  /// 「悬浮窗 / 显示在其他应用上层」权限，因此不再以 canDraw() 拦截启用；
  /// 后台启动 Activity 的权限（如 vivo「后台弹出界面」）由用户在系统设置授予，
  /// 若被限制则浮出失败，此时系统原生 MediaStyle 媒体卡仍会显示封面与控件。
  Future<bool> setEnabled(bool on, PlayerService player) async {
    enabled.value = on;
    try {
      await _channel.invokeMethod('lockEnabled', {'on': on});
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefsKey, on);
    } catch (_) {}
    if (on) await push(player, force: true);
    return on;
  }

  /// 推一帧给原生。未开启时零开销；进度类更新做 1.5s 节流
  /// （原生按 basePos 自己推算进度，这里只校准，推得越少越省电）。
  Future<void> push(PlayerService p, {bool force = false}) async {
    if (!enabled.value) return;
    VisualizerService.instance.setPlaying(p.isPlaying);
    final track = p.current;
    if (track == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - _lastPushMs < 1500) return;
    _lastPushMs = now;
    final cover = (track.cover ?? '').trim();
    try {
      await _channel.invokeMethod('lockUpdate', <String, dynamic>{
        'title': track.title,
        'artist': track.artist.isEmpty ? (track.album) : track.artist,
        'cover': cover,
        'position': p.position.inMilliseconds,
        'duration': p.duration.inMilliseconds > 0
            ? p.duration.inMilliseconds
            : (track.duration?.inMilliseconds ?? 0),
        'playing': p.isPlaying,
        'liked': LibraryStore.current?.isFavorite(track) ?? false,
        'repeat': p.repeat ? 1 : 0,
      });
    } catch (_) {}
  }
}
