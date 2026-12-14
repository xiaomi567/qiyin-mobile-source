import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../plugins/plugin_manager.dart';

import '../core/app_config.dart';
import '../core/safe_mode.dart';
import '../core/startup_trace.dart';
import '../platform/adaptive.dart';
import '../platform/app_form.dart';
import '../platform/focus_kit.dart';
import '../services/backup_service.dart';
import '../services/library_store.dart';
import '../services/lyric_service.dart';
import '../services/media_service.dart';
import '../services/monitor_service.dart';
import '../services/license_service.dart';
import '../services/lock_screen.dart';
import '../services/player_service.dart';
import '../services/update_service.dart';
import '../services/settings_store.dart';
import '../services/song_cache.dart';
import '../services/lyric_overlay.dart';
import '../services/lyric_ticker.dart';
import 'pages/activate_page.dart';
import 'pages/car_home_page.dart';
import 'pages/home_page.dart';
import 'pages/pad_home_page.dart';
import 'pages/tv_home_page.dart';
import 'pages/library_page.dart';
import 'pages/local_music_page.dart';
import 'pages/queue_page.dart';
import 'pages/search_page.dart';
import 'pages/settings_page.dart';
import 'pages/update_block_page.dart';
import 'widgets/mini_player.dart';
import 'pages/update_helper.dart';
import 'shells/shells.dart';
import 'widgets/lazy_indexed_stack.dart';
import 'widgets/page_bg.dart';
import 'pages/player_page.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  int _index = 0;

  final _searchKey = GlobalKey<SearchPageState>();

  /// 非空表示当前版本已被停用，整个应用被拦截。
  UpdateInfo? _blocked;
  bool _rechecking = false;

  LibraryStore? _library;

  @override
  void initState() {
    super.initState();
    StartupTrace.instance.mark('shell.initState');
    WidgetsBinding.instance.addObserver(this);
    // 启动 700ms 内忽略滚动收缩，避免打开瞬间底栏被误收。
    Timer(const Duration(milliseconds: 700), () {
      if (mounted) _booted = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // 首帧后的启动装配整体兜底：任何异常都不应逃逸到框架层
      // （表现会是深色错误页 / 二次崩溃）。
      try {
        StartupTrace.instance.mark('frame.first');
        final settings = context.read<SettingsStore>();
        // 关键：启动阶段**完全不碰音源 / JS 运行时**。
        // 之前在这里初始化四个内置源（每个都要建 QuickJS 原生运行时并 eval 脚本），
        // 任何一步在原生层卡住，首帧就永远画不出来 —— 表现就是「白屏 + 秒退」。
        // 现在改为按需初始化：第一次播放 / 进音源页时才 bootstrap。
        StartupTrace.instance.mark('frame.bootstrap.deferred');
        StartupTrace.instance.mark('frame.bootstrap.kicked');
        // 1.51f：播放器预初始化——音源 QuickJS 运行时提前到首帧后 900ms
        // 预热（原来 4.5s），解决「首次点歌要等 5~6 秒」：用户最快也要看一眼
        // 首页、滑一下才点歌，900ms 预热在那之前就完成了，点歌时取流沙箱已就绪。
        // bootstrap 内部串行建运行时，放到首帧后错峰，不阻塞首帧渲染。
        final warmManager = context.read<PluginManager>();
        unawaited(
          Future<void>.delayed(const Duration(milliseconds: 900), () async {
            try {
              // 幂等：进行中就等同一个 Future 完成
              await warmManager.bootstrap();
            } catch (_) {}
          }),
        );
        // 歌曲缓存清理要遍历目录，放到 8 秒后（进软件那一下不参与竞争）
        unawaited(
          Future<void>.delayed(
            const Duration(seconds: 8),
            () => SongCache.instance.sweep(),
          ),
        );
        // 记忆播放 / 自动跳过开关要先于恢复播放记录应用：
        // restoreLast 读取开关决定是否恢复进度，晚了会读到默认值。
        final player = context.read<PlayerService>();
        player.rememberPosition = settings.rememberPlay;
        player.autoSkip = settings.autoSkip;
        player.preloadNext = settings.preloadNext;
        player.crossfade = settings.crossfade;
        player.seamlessSwitch = settings.seamlessSwitch;
        warmManager.crossSourceEnabled = settings.crossSource;
        warmManager.crossSourceOrder = settings.crossSourceOrder;
        // 歌词状态栏：开关 + 歌词加载器（插件逐字歌词优先，公开 LRC 兜底，
        // 网易云音源同样可用；仍无歌词时按歌名/歌手从网易云曲库补全）。
        MediaService.lyricStatusBar = settings.lyricStatusBar;
        // 桌面歌词：按上次开关恢复（没有权限就静默跳过）
        unawaited(() async {
          await LyricOverlay.instance.restore(settings.lyricOverlay);
          // 上次选的是「五颜六色」：恢复彩虹循环
          if (settings.lyricColor == 0) {
            LyricOverlay.instance.startRainbow();
          }
          await LyricOverlay.instance.configure(
            x: settings.lyricX,
            y: settings.lyricY,
            width: settings.lyricWidth,
            color: settings.lyricColor,
            fontSize: settings.lyricOverlayFont,
            lines: settings.lyricOverlayLines,
            lock: settings.lyricOverlayLock,
          );
        }());
        MediaService.lyricLoader = (track) async {
          // 媒体通知可能在界面销毁后仍触发歌词加载：context.read 对已卸载
          // 的 context 会抛异常，这里整体兜底，绝不让异常逃逸到通知链路。
          try {
            final lyricService = context.read<LyricService>();
            final pluginManager = context.read<PluginManager>();
            final settingsStore = context.read<SettingsStore>();
            final preferTtml = settingsStore.preferTtml;
            final lyrics = await lyricService.fetchOnline(
              track,
              preferTtml: preferTtml,
              pluginLyric: () => pluginManager.lyric(track),
            );
            if (lyrics != null && !lyrics.isEmpty) return lyrics;
            if (!settingsStore.lyricStatusBarNetease) return lyrics;
            return await lyricService.neteaseFallback(track);
          } catch (_) {
            return null;
          }
        };
        // 状态栏歌词推送器：把当前行持续喂给悬浮窗与通知栏。
        // 以前只有播放页在推，播放页一关就断了 —— 这是「打开了却不显示歌词」的根因。
        LyricTicker.instance.attach(player, MediaService.lyricLoader!);
        // 恢复上次播放：默认只恢复歌曲、不出声；设置里开了「自动播放」
        // 才会在首屏稳定后自动起播（等 1.5 秒让内置插件先跑起来，
        // 否则一进软件就取流，容易抢在插件就绪前失败）。
        player.restoreLast().then((_) {
          // 1.51d「提前跑好」：只把「上次在播那首歌所属的脚本」单独预热，
          // 不等整套 bootstrap。这样用户点半首 / 自动续播时沙箱已就绪，
          // 取流当场只剩发请求；其余音源仍在 4.5s 那批里后台慢慢热。
          final cur = player.current;
          if (cur != null) {
            final src = cur.source;
            unawaited(() async {
              // 1.51f：从 1200ms 提前到 400ms——上次在播的那首歌最可能是
              // 用户进来第一首点的，把它的脚本沙箱最先备好，点下去当场取流。
              await Future<void>.delayed(const Duration(milliseconds: 400));
              warmManager.prewarmSource(src);
            }());
          }
          unawaited(() async {
            // 开关直接读存档：设置是异步加载的，首屏这一两秒里实例字段
            // 还停在默认 false，之前就是这样读成「没开」。
            final auto = await SettingsStore.readAutoPlayOnLaunch();
            await Future<void>.delayed(const Duration(seconds: 2));
            if (!auto) return;
            await player.autoPlayLastOnLaunch(enabled: true);
          }());
        });
        StartupTrace.instance.mark('frame.restoreLast');

        _registerNotificationActions();
        StartupTrace.instance.mark('frame.notiActions');

        // 卡密校验：和界面加载并行，校验完成前不遮挡界面（避免白屏）。
        // 首次进入会自动领一天体验卡（静默，不弹领取窗）。
        LicenseService.instance.addListener(_onLicenseChanged);
        unawaited(
          LicenseService.instance.start().whenComplete(() {
            if (!mounted) return;
            _applyLicenseDefaults();
          }),
        );
        // 1.51c：移除冷启动 Q 群公告窗——它每次进软件都弹且不能点背景关，
        // 是「刚进来就跳出页面」的主要来源。需要进群的用户可从设置页进入。
        // 启动更新检测延后到 3s：首屏交互稳定后再静默检查，避免刚进来就弹窗。
        Future<void>.delayed(
          const Duration(milliseconds: 3000),
          _checkUpdateOnStart,
        );
        // 保存读取任务：检查更新前必须等它完成，消除启动竞态
        _pushBatchReady = _loadPushBatch();
        _startUpdateWatcher();
        StartupTrace.instance.mark('frame.postFrame.done');
        // 再等一帧：确认界面真的画出来了，才清掉启动看门狗标记。
        // 下一次启动若还看到标记，说明这次是白屏/秒退，直接进安全模式。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(SafeMode.ok());
        });
      } catch (e, st) {
        StartupTrace.instance.fail('frame.postFrame', e, st);
        rethrow;
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 设备使用监测：进出次数上报（失败静默，不影响任何功能）
    if (state == AppLifecycleState.resumed) {
      MonitorService.instance.enter();
      // 1.51d：回到前台不再触发更新检测 / 弹窗，避免「重新进入就弹提醒」。
      LicenseService.instance.onResume();
      // 1.51 性能优化：不再在回到前台时全量同步歌单。
      // 歌单同步改为「点进对应歌单」时由 SheetPage._autoRefresh 按需加载，
      // 避免切回 App 就后台跑一堆网络请求拖慢前台响应。
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      MonitorService.instance.exit();
    }
    // 退到后台 / 被划掉前立即落盘，避免「收藏后重启被重置」
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      final library = _library;
      if (library != null) unawaited(library.flush());
      // 记忆播放：杀进程前把当前进度写盘（周期保存最多差 5 秒）
      unawaited(context.read<PlayerService>().savePositionNow());
      // 导入的音源同样需要立即落盘，否则杀进程后会「重启要重新添加」
      unawaited(context.read<PluginManager>().persistNow());
    }
  }

  @override
  void dispose() {
    _updateWatch?.cancel();
    _miniTimer?.cancel();
    _miniVisible.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _library?.removeListener(_onLibraryChanged);
    LicenseService.instance.removeListener(_onLicenseChanged);
    MediaService.onOpenQueue = null;
    MediaService.onToggleFavorite = null;
    MediaService.isFavorite = null;
    super.dispose();
  }

  /// 通知栏自定义按钮（播放列表 / 收藏）的 UI 层回调。
  void _registerNotificationActions() {
    // 通知栏「桌面歌词」：切换悬浮窗（权限没给时提示去授权）
    MediaService.onToggleLyricOverlay = () async {
      if (!mounted) return;
      final settings = context.read<SettingsStore>();
      final next = !settings.lyricOverlay;
      final ok = await LyricOverlay.instance.setEnabled(next);
      await settings.setLyricOverlay(ok);
      if (!ok && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('请先允许「显示在其他应用上层」')));
      }
    };
    MediaService.onOpenQueue = () {
      if (!mounted) return;
      Navigator.of(context).push(queueRoute<void>());
    };
    MediaService.isFavorite = () {
      if (!mounted) return false;
      final player = context.read<PlayerService>();
      final library = context.read<LibraryStore>();
      final track = player.current;
      return track != null && library.isFavorite(track);
    };
    MediaService.onToggleFavorite = () {
      if (!mounted) return;
      final player = context.read<PlayerService>();
      final library = context.read<LibraryStore>();
      final track = player.current;
      if (track == null) return;
      library.toggleFavorite(track);
      MediaService.instance?.sync(player, force: true);
    };

    // 收藏状态变化后刷新通知栏爱心图标（任何入口的收藏都覆盖）
    final library = context.read<LibraryStore>();
    _library = library;
    library.addListener(_onLibraryChanged);

    unawaited(_initBackup());
  }

  void _onLibraryChanged() {
    if (!mounted) return;
    final player = context.read<PlayerService>();
    MediaService.instance?.sync(player, force: true);
  }

  /// 备份：存储键全部缺失时先用自动备份兜底恢复，再按需自动备份。
  Future<void> _initBackup() async {
    try {
      final settings = context.read<SettingsStore>();
      final library = context.read<LibraryStore>();
      final player = context.read<PlayerService>();
      await BackupService.instance.init();
      await settings.ready;
      await library.ready;
      // 记忆播放开关同步到播放器（备份恢复可能改过设置，再同步一次）
      player.rememberPosition = settings.rememberPlay;
      // 自动跳过 / 歌词状态栏开关同步
      player.autoSkip = settings.autoSkip;
      player.preloadNext = settings.preloadNext;
      player.crossfade = settings.crossfade;
      player.seamlessSwitch = settings.seamlessSwitch;
      if (!mounted) return;
      final crossManager = context.read<PluginManager>();
      crossManager.crossSourceEnabled = settings.crossSource;
      crossManager.crossSourceOrder = settings.crossSourceOrder;
      MediaService.lyricStatusBar = settings.lyricStatusBar;
      // 音质恢复：按**当前这首歌所属平台**取它自己的档位（各平台独立）。
      // 以前统一灌全局音质，等于把别的平台的设置覆盖掉。
      final curTrack = player.current;
      player.setQuality(
        curTrack == null
            ? settings.quality
            : settings.qualityFor(SettingsStore.qualityKeyOf(curTrack.source)),
      );
      // 默认不与其他应用一同播放（不抢占音频焦点）
      unawaited(player.setShareAudio(settings.shareAudio));
      // 恢复上次选择的声效预设 + SP 引擎与品牌调音
      unawaited(player.applySoundEffect(settings.soundEffect));
      unawaited(
        player.applyAudioEngine(
          enabled: settings.engineEnabled,
          gainDb: settings.engineGain,
        ),
      );
      unawaited(player.applyHxTuning(settings.hxTuning, settings.hxStrength));
      if (!settings.autoBackup) return;
      // 有自动备份且比本地更全时，启动直接加载最新那份
      try {
        final restored = await BackupService.instance.restoreLatestIfHasMore(
          library,
          settings,
        );
        if (restored && mounted) {
          // 1.51d：静默恢复，不再弹 SnackBar 打扰（「进软件就弹提醒」来源之一）。
          debugPrint('已静默加载最新自动备份');
        }
      } catch (_) {}
      if (!library.loadedFromStorage) {
        final restored = await BackupService.instance.restoreLatestAutoIfEmpty(
          library,
          settings,
        );
        if (restored && mounted) {
          // 静默恢复：不再弹「检测到音乐库丢失」提示，
          // 避免每次冷启动打断用户。
          debugPrint('音乐库为空，已静默从自动备份恢复');
          // 刚恢复的数据已在备份文件中，跳过当天重复备份
          return;
        }
      }
      await BackupService.instance.runAutoBackup(library, settings);
    } catch (e) {
      debugPrint('备份初始化失败：$e');
    }
  }

  Timer? _updateWatch;
  bool _updateDialogOpen = false;
  int _promptedVersion = 0;

  /// 已推送过的「全版本一次性推送」批次号（落盘，跨重启 / 覆盖安装保留）。
  int _lastPushNotified = 0;

  /// 已推送批次读取任务。启动检查 / 轮询必须等它完成再判断，
  /// 否则慢设备上 SharedPreferences 还没读回来，新批次会被误判为
  /// 「没见过」而重复弹窗（点过稍后重启又推）。
  Future<void>? _pushBatchReady;

  /// 读取已推送批次。加载期间若已经弹过推送，以内存值为准，不被旧落盘值覆盖。
  ///
  /// 全程兜底：本地存储插件异常（如覆盖安装后插件 ABI 不匹配）绝不允许
  /// 冒泡到全局错误出口，否则整个启动会变成「启动失败」红屏。
  Future<void> _loadPushBatch() async {
    try {
      final stored = await readPushNotifiedBatch();
      if (!mounted) return;
      if (stored > _lastPushNotified) _lastPushNotified = stored;
    } catch (e) {
      debugPrint('读取推送批次失败：$e');
    }
  }

  /// 在线实时更新：前台每隔 20 秒拉一次版本号，
  /// 服务端一改配置，用户不退出 App 也能收到更新弹窗。
  void _startUpdateWatcher() {
    _updateWatch?.cancel();
    // 1.51d：彻底移除应用内的更新提醒弹窗 / 轮询。
    // 「进入软件弹窗提醒」的主要来源就是 3s 后的更新检测与 120s 轮询。
    // 保留 _checkUpdateOnStart 里的「版本停用」判定（用户被停用仍会被拦截），
    // 但不再主动弹「有新版本」对话框，也不再定时轮询打扰。
    // 需要更新时用户可从设置页手动检查。
  }

  Future<void> _pollUpdate() async {
    // APK 更新通道已关闭：不再轮询、不再弹任何更新 / 推送通知。
    if (!AppConfig.apkUpdateEnabled) return;
    // 四端（手机 / 平板 / TV / 车机）都接同一条更新通道：
    // 请求里带 form 参数，服务端返回**对应端**的安装包，不会串包。
    if (!DeviceForm.supportsInAppUpdate) return;
    // 自动弹窗统一走「有新版本才提醒、已最新静默」，可点「稍后」关掉。
    if (!mounted || _updateDialogOpen) return;
    if (_pushBatchReady != null) await _pushBatchReady; // 等批次读取完成再判断
    if (!mounted || _updateDialogOpen) return; // await 后复检：context 只给活着的界面用
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.detached) {
      return;
    }
    UpdateInfo? info;
    try {
      info = await context.read<UpdateService>().checkAll(_endpoints());
    } catch (_) {
      return;
    }
    if (info == null || !mounted) return;
    if (info.blocked) {
      _applyBlock(info);
      return;
    }
    // 已是最新版本：在线使用期间也不推任何 APK 通知。
    if (!info.hasNewer) return;
    // 有新版本：在线用着也能收到提醒（同版本 24 小时内只弹一次）。
    if (!await shouldPromptUpdate(info.versionCode)) return;
    if (!mounted || _updateDialogOpen) return;
    await markUpdatePrompted(info.versionCode);
    if (!mounted) return;
    unawaited(_showUpdate(info));
  }

  List<String> _endpoints() {
    final configured = context.read<SettingsStore>().updateUrl.trim();
    // 主通道带 form：服务端据此下发对应端的安装包（phone / pad / tv / car）。
    return [AppConfig.updateEndpoint, if (configured.isNotEmpty) configured];
  }

  Future<void> _checkUpdateOnStart() async {
    // 1.51d：启动检查只保留「版本停用」拦截，不再弹任何更新对话框。
    // 服务端点名停用（deprecated）时仍要拦住旧版本，这是运营底线，必须保留；
    // 「有新版本」的自愿更新提醒一律不弹。
    if (!AppConfig.apkUpdateEnabled) return;
    if (!DeviceForm.supportsInAppUpdate) return;
    if (!mounted) return;
    final service = context.read<UpdateService>();

    UpdateInfo? info;
    try {
      info = await service.checkAll(_endpoints());
    } catch (_) {
      return; // 网络失败静默，不弹、不拦截（避免弱网误伤）
    }
    if (info == null || !mounted) return;
    // 仅处理停用；有新版也完全静默。
    if (info.blocked) _applyBlock(info);
  }

  void _applyBlock(UpdateInfo info) {
    if (!mounted) return;
    setState(() => _blocked = info);
    // 停用状态下不允许继续播放
    try {
      context.read<PlayerService>().pause();
    } catch (_) {}
  }

  Future<void> _recheckBlocked() async {
    if (!AppConfig.apkUpdateEnabled) return;
    if (_rechecking) return;
    setState(() => _rechecking = true);
    UpdateInfo? info;
    try {
      info = await context.read<UpdateService>().checkAll(_endpoints());
    } catch (_) {
      info = null;
    }
    if (!mounted) return;
    setState(() => _rechecking = false);
    if (info != null && info.blocked) {
      setState(() => _blocked = info);
    } else {
      // 服务端已解除停用（或停用线配置已修正）
      setState(() => _blocked = null);
    }
  }

  Future<void> _showUpdate(
    UpdateInfo info, {
    bool broadcast = false,
    Future<void> Function()? onLater,
    Future<void> Function()? onUpdate,
  }) async {
    if (_updateDialogOpen) return;
    _updateDialogOpen = true;
    _promptedVersion = math.max(_promptedVersion, info.versionCode);
    try {
      await showUpdateDialog(
        context,
        info,
        broadcast: broadcast,
        onLater: onLater,
        onUpdate: onUpdate,
      );
    } catch (e) {
      // 弹窗失败（上下文已销毁 / 导航未就绪）不能拖垮启动流程
      debugPrint('更新弹窗失败：$e');
    } finally {
      _updateDialogOpen = false;
    }
  }

  /// 卡密状态变化：未激活时把皮肤 / 方向 / 锁屏收回默认档。
  /// 到期不再弹任何提示（体验卡到期 / 未激活都不打扰用户），
  /// 需要激活的入口在这些页面里直接隐藏。
  void _onLicenseChanged() {
    if (!mounted) return;
    _applyLicenseDefaults();
  }

  bool? _portraitLocked;

  void _applyLicenseDefaults() {
    final license = LicenseService.instance;
    if (!license.ready) return;
    final premium = license.premium;
    // 订阅徽标 / 锁屏这类「一次性修复」只在激活后跑，避免免费用户被误开。
    if (premium) {
      try {
        unawaited(
          LockScreen.instance.restoreAfterUpgrade(
            context.read<PlayerService>(),
          ),
        );
      } catch (_) {}
    }
    // 未激活：播放页皮肤只能停在「流光」，沉浸式锁屏收回，
    // 手机端不允许横屏（横屏播放是激活功能）。
    if (!premium) {
      try {
        final player = context.read<PlayerService>();
        if (player.skin != PlayerService.freeSkin && player.skin != 'car') {
          player.setSkin(PlayerService.freeSkin);
        }
        // 横屏专属（光波）是会员功能：入口已隐藏，存档里残留的横屏模式
        // 也要收回，避免未激活用户一进播放页就被锁在横屏。
        if (player.landscapeOn) player.setLandscapeMode(null);
        if (LockScreen.instance.enabled.value) {
          unawaited(LockScreen.instance.setEnabled(false, player));
        }
        // 会员功能：未激活只放行标准音质，启动时把档位拉回最低档，
        // 避免存档里留着上次的高音质继续按会员档取流。
        if (player.quality != '128k') {
          player.setQuality('128k');
        }
      } catch (_) {}
    }
    if (DeviceForm.current == AppForm.phone) {
      final lock = !premium;
      if (_portraitLocked == lock) return;
      _portraitLocked = lock;
      unawaited(
        SystemChrome.setPreferredOrientations(
          lock
              ? const [
                  DeviceOrientation.portraitUp,
                  DeviceOrientation.portraitDown,
                ]
              : const [],
        ),
      );
    }
  }

  void _openSearch(String source) {
    // 首页搜索入口传空字符串：默认落到第一个可用音源，避免无选中源导致搜不到
    var initial = source;
    if (initial.isEmpty) {
      final options = context.read<PluginManager>().searchableSources;
      initial = options.isNotEmpty ? options.first.id : 'wy';
    }
    Navigator.of(context).push(
      searchRoute<void>(
        SearchPage(key: _searchKey, initialSource: initial, autofocus: true),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: LicenseService.instance,
      // 1.51c：把 content 放进 child 缓存——license 高频 notify（启动校验、
      // 到期、激活各回调）时只重建外层门控 Stack，不再重建整个首页/播放条。
      child: _buildContent(context),
      builder: (context, content) {
        content = content ?? _buildContent(context);
        final blocked = _blocked;
        final license = LicenseService.instance;

        // 首次启动卡密门（1121 之后按需求加）：校验完成（ready）且未激活时，
        // 压一层关不掉的激活门，必须输入有效卡密才能进入。
        // 已激活（含 3 天离线宽限内的老用户）不受影响，直接放行。
        // ready 之前先渲染内容，避免校验那几百毫秒白屏。
        // 优先级低于版本停用门：版本被停用时先走更新，不再叠激活门。
        final needActivate =
            license.ready && !license.activated && blocked == null;

        // 版本被停用：界面照常渲染（用户能看到首页已经加载好），
        // 上面再压一层蒙层——点背景 / 返回键都关不掉，只有「更新」一条路。
        if (blocked != null) {
          return Stack(
            children: [
              Positioned.fill(child: content),
              Positioned.fill(
                child: ForceUpdateGate(
                  info: blocked,
                  onRecheck: _recheckBlocked,
                  rechecking: _rechecking,
                ),
              ),
            ],
          );
        }
        if (needActivate) {
          return Stack(
            children: [
              Positioned.fill(child: content),
              const Positioned.fill(child: ActivateGate()),
            ],
          );
        }
        // 到期不压门：仍可继续使用默认功能，只弹一次可关闭的续费提醒
        //（见 _onLicenseChanged），需要激活的功能入口在各自页面隐藏。
        return content;
      },
    );
  }

  Widget _buildContent(BuildContext context) {
    final pages = [
      HomePage(onSearch: _openSearch, onScrollActive: _onHomeScrollActive),
      const LocalMusicPage(),
      const LibraryPage(),
      const SettingsPage(),
    ];

    // 非手机形态：交给对应的外壳（平板 / TV / 车机 / 桌面）。
    // 业务逻辑仍全部留在本 State 里，外壳只负责导航与播放条排布。
    final form = DeviceForm.current;
    if (form != AppForm.phone) {
      return _largeScreenShell(form, pages);
    }

    // 用原生 Scaffold + Stack 自己铺底栏：
    // MiuixScaffold 的 bottomBar 会占据布局空间，做不出真正的悬浮效果
    // （上一版仍被内容区裁切/跟随滚动，所以看起来「没修好」）。
    return Scaffold(
      // 与页面内容同色（#FAFAFA / #0F1712）：状态栏区域由这层铺底，
      // 色值不一致时顶部会看到一条「没布满」的色带。
      backgroundColor: settingsPageBackground(context),
      body: Stack(
        children: [
          Positioned.fill(
            child: SafeArea(
              top: false,
              bottom: false,
              child: Material(
                type: MaterialType.transparency,
                // 统一监听纵向滚动：首页 / 本地音乐 / 音乐库 / 设置
                // 都会驱动底栏向左收缩，不再只靠首页自己的回调。
                child: NotificationListener<ScrollNotification>(
                  onNotification: _onAnyScroll,
                  // 1.51f：首帧只构建当前页，其余页签切到时才建，消除
                  // 「首次进入首页先把四个页面全 build 一遍」造成的卡顿。
                  child: LazyIndexedStack(index: _index, children: pages),
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: MediaQuery.removePadding(
              context: context,
              removeBottom: true,
              // 只有这一小块订阅「底栏收起」状态：滚动时不会再重建四个页面。
              child: ValueListenableBuilder<bool>(
                valueListenable: _miniVisible,
                builder: (context, miniVisible, _) => _FloatingDock(
                  bottomInset: MediaQuery.of(context).padding.bottom,
                  // 静止：播放条 + 4 个页签 + 搜索圆
                  // 列表滚动：四个页签向左收成一个圆，播放条滑到右下与它同排，
                  // 搜索圆同时隐藏（给播放条腾位置）。
                  // 「不缩小底栏」开关优先：开了就永远保持展开态。
                  // 滚动：四个页签向左收成一枚圆，播放条滑到右下同排，
                  // 搜索圆隐藏；停手 0.9 秒自动展开。首页 / 本地音乐一致。
                  // 设置里开了「不缩小底栏」则永远保持展开。
                  // 用 select 而不是 watch：PlayerService 播放中每 200ms 推一次
                  // 进度，watch 会让整棵外壳（含 IndexedStack 里的四个页面）
                  // 跟着重建——这是「放着歌不动也耗电、切页发涩」的大头。
                  collapsed:
                      !miniVisible &&
                      !context.select((SettingsStore s) => s.dockNoShrink),
                  index: _index,
                  icons: _navIcons,
                  labels: _navLabels,
                  onTap: _selectTab,
                  onSearch: () => _openSearch(''),
                  // 迷你播放栏只在「首页 / 本地音乐」两个页签出现，
                  // 切到音乐库、设置自动隐藏（整块不存在，不留空位）。
                  // 有歌才出现；滚动只把底栏收成圆，不整条消失。
                  showMini:
                      (_index == 0 || _index == 1) &&
                      context.select((PlayerService p) => p.hasPlayback),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 大屏外壳分发。播放器按键（遥控器 / 键盘 / 媒体键）统一在这里挂。
  Widget _largeScreenShell(AppForm form, List<Widget> pages) {
    final player = context.read<PlayerService>();
    final a = Adaptive.of(context);
    // 1.51f：迷你播放条只在「真的点过歌 / 加载过音源」后出现。冷启动恢复
    // 上次歌曲只显示歌名（hasPlayback=false），此时首页不出现迷你条——
    // 按需求「播放歌曲时才出现，不播放不出现」。用 select 订阅，取流成功
    // 那一刻外壳自动重建显示，无需手动 setState。
    final hasPlayback = context.select<PlayerService, bool>((p) => p.hasPlayback);

    Widget shell;
    switch (form) {
      case AppForm.pad:
        // 平板首页换成大屏版（大封面 + 推荐 / 最近 / 本地 / 榜单 / 新碟），
        // 其余页签（本地音乐、音乐库、设置）继续复用手机版页面。
        // 横屏回到 b2191 的「左控制台 + 页签 + 手机版首页」，
        // 竖屏侧栏仍用大屏首页。
        shell = PadShell(
          pages: pages,
          padHome: const PadHomePage(),
          index: _index,
          onSelect: _selectTab,
          showMini: hasPlayback,
        );
        break;
      case AppForm.tv:
        // TV 首页换成 10 英尺版式（大卡 + 横轨），其余页签复用手机版页面。
        shell = TvShell(
          pages: <Widget>[
            TvHomePage(onSearch: () => _openSearch('')),
            ...pages.skip(1),
          ],
          index: _index,
          onSelect: _selectTab,
          showMini: hasPlayback,
        );
        break;
      case AppForm.car:
        // 车机只保留 3 个页签，首页换成大卡片版，其余复用手机版页面
        shell = CarShell(
          pages: <Widget>[const CarHomePage(), pages[2], pages[3]],
          index: CarShell.tabIndexes.indexOf(_index).clamp(0, 2),
          onSelect: (i) => _selectTab(CarShell.tabIndexes[i]),
          showMini: hasPlayback,
        );
        break;
      case AppForm.desktop:
        shell = DesktopShell(
          pages: pages,
          index: _index,
          onSelect: _selectTab,
          showMini: hasPlayback,
          title: DeviceForm.displayName,
        );
        break;
      case AppForm.phone:
        shell = const SizedBox.shrink();
        break;
    }

    // 车机只保留 3 个页签，_index 可能是本地页（1）——外壳里没有对应入口，
    // 直接把内容切回「发现」避免空白页。
    if (form == AppForm.car && !CarShell.tabIndexes.contains(_index)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _selectTab(0);
      });
    }

    return PlaybackKeyBindings(
      onPlayPause: player.toggle,
      onNext: () => player.next(),
      onPrevious: () => player.previous(),
      onSeek: (delta) => player.seek(player.position + delta),
      onToggleQueue: () => Navigator.of(context).push(queueRoute<void>()),
      child: a.form == AppForm.desktop
          ? TvFocusScope(autofocus: false, child: shell)
          : shell,
    );
  }

  static const List<IconData> _navIcons = <IconData>[
    Icons.home_rounded,
    Icons.library_music_rounded,
    Icons.queue_music_rounded,
    Icons.settings_rounded,
  ];

  /// 页签文字：顺序与 _navIcons 一一对应（首页 → 媒体库 → 音乐库 → 设置）。
  static const List<String> _navLabels = <String>['首页', '媒体库', '音乐库', '设置'];

  /// 底栏形态：true=展开（页签 4 格），false=收起（页签缩成一枚圆）。
  ///
  /// 用 ValueNotifier 而不是 setState：滚动开始 / 结束各触发一次，setState
  /// 会把 IndexedStack 里的四个页面整棵重建（首页十几个区块、几十张网络图
  /// 全部重跑 build），滑动起止那一帧必然掉帧 —— 这就是「往下滑再往上滑
  /// 卡一下 / 画面跳一下」。改成只通知底栏自己重绘。
  final ValueNotifier<bool> _miniVisible = ValueNotifier<bool>(true);
  Timer? _miniTimer;
  bool _booted = false;

  /// 切换底部 tab：切回时恢复展开。
  void _selectTab(int index) {
    if (_index == index) return;
    _miniTimer?.cancel();
    _miniVisible.value = true;
    setState(() => _index = index);
  }

  /// 纵向滚动 → 底栏收起（四个按钮向左变圆）；停手立刻展开。
  /// 首页 / 本地音乐 / 音乐库 / 设置 完全同一套语义、同一个 320ms 曲线，
  /// 所以「播放条滑到右下」「四个按钮向左收圆」的速率与手感在所有页签一致。
  bool _onAnyScroll(ScrollNotification n) {
    if (!_booted) return false; // 启动瞬间不收缩，避免首帧误收
    if (n.metrics.axis != Axis.vertical) return false;
    if (n is ScrollStartNotification || n is ScrollUpdateNotification) {
      _miniTimer?.cancel();
      // 跟手：手指一动立刻收，不等任何延时
      if (_miniVisible.value && mounted) _miniVisible.value = false;
      // 兜底：ScrollEnd 被手势竞争打断时，320ms 后自动展开
      _miniTimer = Timer(const Duration(milliseconds: 320), () {
        if (mounted && !_miniVisible.value) _miniVisible.value = true;
      });
    } else if (n is ScrollEndNotification) {
      _miniTimer?.cancel();
      if (!_miniVisible.value && mounted) _miniVisible.value = true;
    }
    return false;
  }

  /// 首页滚动状态：与统一监听保持一致（收起 / 展开）。
  void _onHomeScrollActive(bool scrolling) {
    if (!_booted) return;
    if (scrolling == !_miniVisible.value) return;
    _miniTimer?.cancel();
    if (!mounted) return;
    _miniVisible.value = !scrolling;
  }
}

/// 液态玻璃悬浮底栏。
///
/// 结构（自下而上）：底部一行 = 页签胶囊 + 搜索圆；上方 = 播放条胶囊。
///
/// 两态：
/// - 静止：页签胶囊展开成 4 个「图标 + 文字」格子，选中项垫圆形气泡；
/// - 滚动：页签胶囊向左收成一颗只显示当前页签的圆，
///   播放条与搜索圆始终留在原位——播放中永远不会「看不到播放栏」。
class _FloatingDock extends StatelessWidget {
  const _FloatingDock({
    required this.bottomInset,
    required this.collapsed,
    required this.index,
    required this.icons,
    required this.labels,
    required this.onTap,
    required this.onSearch,
    required this.showMini,
  });

  /// 系统手势条高度：只在底栏内部补一次，避免和导航栏自带的 padding 叠加。
  final double bottomInset;
  final bool collapsed;
  final int index;
  final List<IconData> icons;

  /// 页签文字：首页 / 媒体库 / 音乐库 / 设置。
  final List<String> labels;
  final ValueChanged<int> onTap;
  final VoidCallback onSearch;

  /// 当前页签是否显示迷你播放栏（首页 / 本地音乐）。
  final bool showMini;

  static const double _barHeight = 64;

  /// 搜索圆钮直径：与左侧底栏同高，视觉上「一模一样大」。
  static const double _search = 64;
  static const double _gap = 10;

  /// 迷你播放栏高度（展开态）：与 MiniPlayer 内部 58 的高度对齐。
  static const double _miniHeight = 60;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;

    // 三块玻璃共享一个 backdrop key，见 _glass 里的说明。
    return BackdropGroup(
      child: Padding(
        padding: EdgeInsets.fromLTRB(12, 0, 12, bottomInset + 10),
        child: LayoutBuilder(
          builder: (context, c) {
            // 两种形态：
            //  展开  播放条单独一行浮在底栏上方（整宽），底栏 = 4 页签 + 搜索圆
            //  收起  4 页签向左缩成一枚圆，播放条滑到右下与它同排，搜索圆隐藏
            final miniOn = showMini;
            final totalH = miniOn && !collapsed
                ? _barHeight + _gap + _miniHeight
                : _barHeight;
            final searchW = collapsed ? 0.0 : _search + _gap;
            final leftW = collapsed ? _barHeight : c.maxWidth - searchW;

            return AnimatedContainer(
              // 320 → 240ms：底栏收缩时，玻璃每变一次尺寸就要重做一遍模糊，
              // 缩到 240ms 既跟手又少掉 1/4 的过渡帧。
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              height: totalH,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // 迷你播放栏
                  if (miniOn)
                    AnimatedPositioned(
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeOutCubic,
                      left: collapsed ? _barHeight + _gap : 0,
                      right: 0,
                      bottom: collapsed ? 0 : _barHeight + _gap,
                      height: collapsed ? _barHeight : _miniHeight,
                      child: _glass(
                        dark: dark,
                        radius: collapsed ? _barHeight / 2 : 26,
                        scrolling: collapsed,
                        child: const MiniPlayer(),
                      ),
                    ),
                  // 底栏：页签胶囊 + 搜索圆
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: _barHeight,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          width: leftW,
                          height: _barHeight,
                          child: _glass(
                            dark: dark,
                            radius: collapsed ? _barHeight / 2 : 30,
                            scrolling: collapsed,
                            child: _tabStack(context, collapsed),
                          ),
                        ),
                        const Spacer(),
                        // 收起时搜索圆让位给播放条：淡出且不接手势。
                        IgnorePointer(
                          ignoring: collapsed,
                          child: AnimatedOpacity(
                            duration: const Duration(milliseconds: 200),
                            opacity: collapsed ? 0 : 1,
                            child: _searchButton(context, _search),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// 页签区：展开层（4 个「图标 + 文字」）与收起层（只留当前图标）
  /// 交叉淡入淡出。
  Widget _tabStack(BuildContext context, bool collapsed) {
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            ignoring: collapsed,
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 180),
              opacity: collapsed ? 0 : 1,
              child: Row(
                children: [
                  for (var i = 0; i < icons.length; i++)
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onTap(i),
                        child: _tabItem(
                          context,
                          icons[i],
                          i < labels.length ? labels[i] : '',
                          index == i,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            ignoring: !collapsed,
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 180),
              opacity: collapsed ? 1 : 0,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onTap(index),
                child: Center(
                  child: _tabBubble(
                    context,
                    icons[index],
                    selected: true,
                    size: 46,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 选中态圆形气泡：实心浅色圆 + 主色图标（对齐设计稿里那颗圆底）。
  Widget _tabBubble(
    BuildContext context,
    IconData icon, {
    required bool selected,
    double size = 46,
  }) {
    final colors = MiuixTheme.of(context).colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected
            ? colors.primary.withValues(alpha: dark ? 0.26 : 0.16)
            : Colors.transparent,
      ),
      child: Icon(
        icon,
        size: 26,
        color: selected ? colors.primary : colors.onSurface,
      ),
    );
  }

  /// 单个页签：上图标（选中带圆形气泡）+ 下文字。
  Widget _tabItem(
    BuildContext context,
    IconData icon,
    String label,
    bool selected,
  ) {
    final colors = MiuixTheme.of(context).colors;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _tabBubble(context, icon, selected: selected),
        const SizedBox(height: 1),
        AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 180),
          style: TextStyle(
            fontSize: 11.5,
            height: 1.1,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? colors.primary : colors.onSurfaceVariantSummary,
          ),
          child: Text(label, maxLines: 1, softWrap: false),
        ),
      ],
    );
  }

  /// 右侧独立搜索圆钮：与左侧页签胶囊同高，滚动时位置与大小都不变。
  Widget _searchButton(BuildContext context, double size) {
    final colors = MiuixTheme.of(context).colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onSearch,
      child: SizedBox(
        width: size,
        height: size,
        child: _glass(
          dark: dark,
          radius: size / 2,
          child: Center(
            child: Icon(
              Icons.search_rounded,
              size: size * 0.46,
              color: colors.onSurface,
            ),
          ),
        ),
      ),
    );
  }

  /// 统一玻璃底片：模糊 + 半透明白（深色半透明黑）+ 细亮边 + 外阴影。
  Widget _glass({
    required bool dark,
    required double radius,
    required Widget child,
    EdgeInsets? padding,
    // 滚动（底栏收起）期间把模糊半径再压一档、底色再压实一档：
    // 列表在动 → 玻璃后面每一帧都是新画面，BackdropFilter 必须整块重采样。
    // 8→5 的视觉差别几乎看不出来，但每帧少一次大范围高斯卷积。
    bool scrolling = false,
  }) {
    final r = BorderRadius.circular(radius);
    return RepaintBoundary(
      child: Container(
        decoration: BoxDecoration(
          borderRadius: r,
          border: Border.all(
            color: Colors.white.withValues(alpha: dark ? 0.14 : 0.75),
            width: 0.8,
          ),
          // 阴影也是要单独光栅化的：blurRadius 22 / 三块玻璃各一份，
          // 低端机每帧都要重新糊一遍。降到 14 视觉几乎无差。
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: dark ? 0.45 : 0.12),
              blurRadius: 14,
              spreadRadius: -5,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: r,
          // 滚动中不再做实时模糊，直接上实色底：
          // 列表在动时玻璃后面的画面每帧都变，BackdropFilter 就必须每帧
          // 整块重新高斯采样（底栏是最贵的常驻图层）。收起态只是一条窄
          // 胶囊，实色底几乎看不出差别，但每帧省掉一次大范围模糊 ——
          // 上下滑动时那点规律性的顿感主要就来自这里。
          // 静止时仍是原来的玻璃质感（三块共用同一份背景快照）。
          child: ColoredBox(
            color: (dark ? Colors.black : Colors.white).withValues(
              alpha: scrolling ? (dark ? 0.82 : 0.92) : (dark ? 0.60 : 0.72),
            ),
            child: scrolling
                ? _glassContent(padding, child)
                : BackdropFilter.grouped(
                    filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                    child: _glassContent(padding, child),
                  ),
          ),
        ),
      ),
    );
  }

  /// 玻璃内层：内容独立成 layer —— 迷你播放条的进度每秒都在推进，
  /// 没有这层边界的话每次刷新都会把整块底栏拖着重绘。
  Widget _glassContent(EdgeInsets? padding, Widget child) {
    return RepaintBoundary(
      child: padding == null ? child : Padding(padding: padding, child: child),
    );
  }
}

/// 打开 App 时从左侧轻轻飘出来的一句暖心小字。
///
/// 为什么不是 SnackBar：SnackBar 属于「提示」，会和更新/授权提示抢位置；
/// 这里要的是氛围感——不拦点击、不抢焦点、四秒多自己散掉。
