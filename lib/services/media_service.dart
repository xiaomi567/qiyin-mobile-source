import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../models/music_track.dart';
import 'lock_screen.dart';
import 'lyric_service.dart';
import 'player_service.dart';
import '../core/startup_trace.dart';

/// 原生媒体通知（通知栏 / 锁屏 / 蓝牙按键）。
///
/// 全部交给原生 [MiuMediaService] 渲染：通知按钮用显式 PendingIntent，
/// 点击直接回 Dart，不再依赖 audio_service 的 MediaSession keycode 路由
/// —— 这正是 vivo / OriginOS 上「通知能显示、点了没反应」的根因。
class MediaService {
  MediaService._(this.player);

  static MediaService? _instance;
  static MediaService? get instance => _instance;

  static bool get enabled => _instance != null;

  /// 通知是否就绪（设置页用它实时刷新状态）。
  static final ValueNotifier<bool> ready = ValueNotifier<bool>(false);

  /// 通知栏「播放列表」按钮回调（由 UI 层注册，service 不依赖 UI）。
  static VoidCallback? onOpenQueue;

  /// 通知栏「收藏」按钮回调（由 UI 层注册）。
  static VoidCallback? onToggleFavorite;

  /// 通知栏「桌面歌词」按钮回调（由 UI 层注册）。
  static VoidCallback? onToggleLyricOverlay;

  /// 当前歌曲是否已收藏（决定爱心图标实心/空心）。
  static bool Function()? isFavorite;

  /// 歌词状态栏开关（由 UI 层从设置同步）。
  static bool lyricStatusBar = false;

  /// 当前这一行歌词（由 [LyricTicker] 按播放进度写入）。
  ///
  /// 通知栏「歌词状态栏」开着时，原生会把 contentText 换成这一行；
  /// 关掉或没有歌词时留空，通知照常显示歌手。
  static String lyricLine = '';

  /// 当前歌曲歌词加载器（由 UI 层注册）。
  static Future<Lyrics?> Function(MusicTrack)? lyricLoader;

  static const _channel = MethodChannel('com.miumusic.miu_music/media');
  final PlayerService player;

  /// 封面本地缓存：网络地址 -> 本地文件路径。
  final Map<String, String?> _coverCache = <String, String?>{};

  static Future<void> init(PlayerService player, {bool isRetry = false}) async {
    if (_instance != null) return;
    StartupTrace.instance.mark('media.audioService.init.start');
    try {
      _instance = MediaService._(player);
      _channel.setMethodCallHandler(_onNative);
      player.attachMedia(MiuAudioHandler()..player = player);
      ready.value = true;
      // 顺序有讲究：有「上次那首」时先把数据推过去，原生在服务还没起来时
      // 会把它存成 pending，并在 startForeground 之前先灌进去 —— 这样第一条
      // 通知就带着标题 / 封面 / MediaStyle，而不是先弹一条空通知再更新
      // （OriginOS 会把空的那条当成「无媒体」，后续更新不再铺开大卡片，
      //  这就是「第一次播放不识别、第二次才正常」的直接原因）。
      if (player.current != null) {
        _instance?.sync(player, force: true);
      }
      // 幂等：服务已经被上面的 update 拉起时，这里只相当于再走一次
      // onStartCommand，不会重复建会话。
      await _channel.invokeMethod('start');
      StartupTrace.instance.mark('media.audioService.init.done');
      debugPrint('媒体通知已启用');
    } catch (e) {
      _instance = null;
      ready.value = false;
      StartupTrace.instance.fail('media.audioService.init', e);
      debugPrint('媒体通知初始化失败（不影响播放）：$e');
      if (!isRetry) {
        Future.delayed(
          const Duration(seconds: 5),
          () => init(player, isRetry: true),
        );
      }
    }
  }

  /// 原生按钮事件（play/pause/next/previous/favorite/seek/stop）。
  static Future<dynamic> _onNative(MethodCall call) async {
    if (call.method != 'mediaAction') return null;
    final args = (call.arguments as Map?) ?? const <String, dynamic>{};
    final action = '${args['action'] ?? ''}';
    final pos = ((args['position'] as num?) ?? 0).toInt();
    final p = _instance?.player;
    if (p == null) return null;
    switch (action) {
      case 'play':
        await p.playFromNotification();
        break;
      case 'pause':
        await p.pauseFromNotification();
        break;
      case 'next':
        await p.next();
        break;
      case 'previous':
        await p.previous();
        break;
      case 'favorite':
        onToggleFavorite?.call();
        await Future<void>.delayed(const Duration(milliseconds: 180));
        _instance?.sync(p, force: true);
        break;
      case 'seek':
        await p.seek(Duration(milliseconds: pos));
        break;
      case 'stop':
        if (p.isPlaying) await p.toggle();
        break;
      case 'queue':
        // 原子岛 / 随身听队列里点了某一首：pos 是 setQueue 的下标
        await p.playQueueAt(pos.toInt());
        break;
    }
    return null;
  }

  /// 把当前播放状态推给原生通知（节流由调用方 / 播放器负责）。
  void sync(PlayerService p, {bool force = false}) {
    final track = p.current;
    if (track == null) return;
    final durationMs = p.duration.inMilliseconds > 0
        ? p.duration.inMilliseconds
        : (track.duration?.inMilliseconds ?? 0);
    final cover = _coverPathFor(track);
    unawaited(
      _channel
          .invokeMethod<bool>('update', <String, dynamic>{
            'title': track.title,
            'artist': track.artist.isEmpty ? '未知艺术家' : track.artist,
            'album': track.album,
            'cover': cover,
            'isPlaying': p.isPlaying,
            'positionMs': p.position.inMilliseconds,
            'durationMs': durationMs,
            'isFavorite': isFavorite?.call() ?? false,
            // 歌词状态栏：开关关着就发空串，原生据此回落到歌手名
            'lyric': lyricStatusBar ? lyricLine : '',
            // 队列只在切歌 / 手动刷新时推：原生会用 setQueue 建媒体队列，
            // 原子岛靠它显示「下一首」，也支持从队列直接跳播。
            if (force)
              'queue': p.queue
                  .take(120)
                  .map((t) => <String, dynamic>{
                        'title': t.title,
                        'artist': t.artist,
                      })
                  .toList(),
          })
          .catchError((_) => null),
    );
    // 锁屏页（自定义 Activity）：仅缓存数据，锁屏时再浮出
    if (LockScreen.instance.enabled.value) {
      unawaited(LockScreen.instance.push(p));
    }
  }

  /// 封面地址 -> 本地文件路径（网络封面先下载缓存）。返回 null 表示无封面。
  String? _coverPathFor(MusicTrack track) {
    final cover = (track.cover ?? '').trim();
    if (cover.isEmpty) return null;
    if (_coverCache.containsKey(cover)) return _coverCache[cover];
    if (!cover.startsWith('http')) {
      final path = cover.contains('://') ? cover : 'file://$cover';
      _coverCache[cover] = path;
      return path;
    }
    // 网络封面：异步下载到本地，下载完成后下一次 sync 才会带上
    unawaited(_downloadCover(cover));
    return _coverCache[cover]; // 可能仍为 null，等下载完成
  }

  Future<void> _downloadCover(String url) async {
    try {
      // 存到应用缓存目录：原生用 content://（NotiArtProvider）把封面 fd 跨进程
      // 交给 SystemUI，vivo 原子岛 / 原子随身听就能读到封面。content:// 走的是
      // Binder fd，不依赖对方对文件有读权限，所以内部缓存目录即可。
      final dir = await getTemporaryDirectory();
      final folder = Directory('${dir.path}/noti_art');
      if (!await folder.exists()) await folder.create(recursive: true);
      // 按真实类型给扩展名：系统媒体面板按扩展名 / MIME 加载封面，
      // 没有扩展名（旧版 .img）会被部分 ROM 拒读。
      String ext = '.jpg';
      final file = File('${folder.path}/${url.hashCode.toUnsigned(20)}$ext');
      if (!await file.exists() || await file.length() == 0) {
        final resp = await Dio().get<List<int>>(
          url,
          options: Options(
            responseType: ResponseType.bytes,
            receiveTimeout: const Duration(seconds: 8),
            sendTimeout: const Duration(seconds: 5),
            validateStatus: (_) => true,
          ),
        );
        final bytes = resp.data;
        if (bytes == null || bytes.isEmpty) {
          _coverCache[url] = null;
          return;
        }
        // 真不是 jpg 就按响应头改成 png/webp，避免扩展名错配
        final ct = (resp.headers.value('content-type') ?? '').toLowerCase();
        if (ct.contains('png')) {
          ext = '.png';
        } else if (ct.contains('webp')) {
          ext = '.webp';
        }
        final realFile = File('${folder.path}/${url.hashCode.toUnsigned(20)}$ext');
        if (realFile.path != file.path && await file.exists()) {
          await file.delete();
        }
        await realFile.writeAsBytes(bytes, flush: true);
        _coverCache[url] = 'file://${realFile.path}';
      } else {
        _coverCache[url] = 'file://${file.path}';
      }
      // 封面就绪：立刻刷新一次通知
      final p = _instance?.player;
      if (p != null) sync(p, force: true);
    } catch (_) {
      _coverCache[url] = null;
    }
  }
}

/// 播放器挂载点：保持与原 audio_service 时期的接口一致，
/// 实际同步动作转发给 [MediaService]。
class MiuAudioHandler {
  PlayerService? player;

  void sync(PlayerService p, {bool force = false}) =>
      MediaService.instance?.sync(p, force: force);
}
