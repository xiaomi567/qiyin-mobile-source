import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb, kReleaseMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import 'app.dart';
import 'core/app_config.dart';
import 'ui/pages/player_page.dart';
import 'core/safe_mode.dart';
import 'core/theme_palette.dart';
import 'models/music_track.dart';
import 'platform/app_form.dart';
import 'core/startup_trace.dart';
import 'core/exception_reporter.dart';
import 'plugins/plugin_manager.dart';
import 'services/account_service.dart';
import 'services/actual_quality_store.dart';
import 'services/library_sync_service.dart';
import 'services/listen_time.dart';
import 'services/play_log.dart';
import 'services/play_history.dart';
import 'services/download_service.dart';
import 'services/download_settings.dart';
import 'services/xiaoai_service.dart';
import 'services/http_service.dart';
import 'services/local_music_service.dart';
import 'services/library_store.dart';
import 'services/log_service.dart';
import 'services/lyric_service.dart';
import 'services/lock_screen.dart';
import 'services/media_service.dart';
import 'services/monitor_service.dart';
import 'services/rank_service.dart';
import 'services/update_service.dart';
import 'services/player_service.dart';
import 'services/huawei_api.dart';
import 'services/apple_gd_api.dart';
import 'services/gd_api.dart';
import 'services/settings_store.dart';
import 'ui/safe_mode_app.dart';

void main() {
  StartupTrace.instance.mark('main.enter');
  WidgetsFlutterBinding.ensureInitialized();
  // 图片解码缓存上限（唯一生效点，勿在多处重复设置）。
  // 1.51d 内存优化：160MB / 600 张是「防灰块」时期放大的上限，常驻占用过高。
  // 现在所有列表封面都已按显示尺寸解码（normalizeCoverUrl 把图压到 240px，
  // memCacheWidth ≤ 360），单张解码后仅几十 KB；112MB / 420 张足够留住
  // 首页两三屏内容，既不回退到「滑回来灰块闪一下」，常驻内存降低约 30%。
  PaintingBinding.instance.imageCache.maximumSizeBytes = 112 << 20;
  PaintingBinding.instance.imageCache.maximumSize = 420;
  unawaited(StartupTrace.instance.start());
  StartupTrace.instance.mark('main.binding');
  // 按形态设置屏幕方向 / 系统栏：
  // 手机·平板 edge-to-edge，TV·车机锁横屏并隐藏系统栏。
  unawaited(DeviceForm.applyWindowChrome());
  StartupTrace.instance.mark('main.edgeToEdge');

  // 桌面端音频后端（Linux/Windows 用 media_kit 驱动 just_audio）
  if (!kIsWeb && (Platform.isLinux || Platform.isWindows)) {
    JustAudioMediaKit.ensureInitialized(
      linux: Platform.isLinux,
      windows: Platform.isWindows,
    );
  }

  // 先接管全局错误出口（此时日志目录可能还没就绪，write 会安全跳过）
  LogService.instance.installGlobalHandlers();

  // 关键：首帧之前不做任何 await。
  // 之前 main() 里 await 了 SharedPreferences，一旦该插件在部分机型上卡住，
  // runApp 永远不会执行，表现就是「打开白屏 / 黑屏」。
  runZonedGuarded(
    () async {
      // Release 下 build 异常默认是灰块/空白；这里只给一句人话，
      // 不再把整段堆栈糊到界面上（之前点歌单会满屏 PlatformException）。
      ErrorWidget.builder = (details) {
        assert(() {
          debugPrint('WIDGET_ERROR: ${details.exceptionAsString()}');
          return true;
        }());
        // 渲染异常同步采集到管理后台（区别于运行期异步异常）
        ExceptionReporter.instance.report(
          'crash',
          '界面渲染异常：${details.exceptionAsString()}',
          stack: details.stack.toString(),
        );
        return Container(
          color: const Color(0xFF141414),
          padding: const EdgeInsets.all(20),
          alignment: Alignment.center,
          child: Text(
            kReleaseMode
                ? '这个页面出了点问题\n返回上一页重试即可'
                : '界面渲染异常\n${details.exceptionAsString()}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Color(0xFFBDBDBD), fontSize: 13),
          ),
        );
      };

      // 1.51f：日志目录初始化完全后台化——它不参与首帧渲染，写日志时
      // 目录没就绪会安全跳过。原来首帧前 await 它（500ms 超时）是
      // 「点开图标先卡半秒」的直接来源，现在一点都不等首帧。
      unawaited(() async {
        try {
          StartupTrace.instance.mark('main.logService.init.start');
          await LogService.instance.init();
          StartupTrace.instance.mark('main.logService.init.done');
          // 自动上传一次日志：方便远程排查通知栏等问题，失败静默
          unawaited(LogService.instance.upload());
        } catch (e) {
          StartupTrace.instance.fail('main.logService.init', e);
          debugPrint('日志初始化失败：$e');
        }
      }());

      Future<void> bootNormal() async {
        unawaited(SafeMode.arm());
        StartupTrace.instance.mark('main.zone.enter');
        // 1.51f：版本号绑定挪到首帧后台——更新弹窗已移除，版本号只在停用
        // 判定等低频路径用到，兜底常量与安装包一致，无需在首帧前等待 PackageInfo
        // 插件（个别机型首次调用会卡 1~2 秒，正是「点开先卡一下」的来源）。
        unawaited(
          AppConfig.bindInstalledVersion().catchError((Object _) {}),
        );
        StartupTrace.instance.mark('main.version.deferred');
        final http = HttpService();
        StartupTrace.instance.mark('main.ctor.http');
        final settings = SettingsStore();
        StartupTrace.instance.mark('main.ctor.settings');
        final library = LibraryStore();
        StartupTrace.instance.mark('main.ctor.library');
        final manager = PluginManager(http);
        // 云端音源开关（管理页可在线停用某个音源），后台拉取不阻塞启动。
        manager.startRemoteSources();
        StartupTrace.instance.mark('main.ctor.manager');
        final player = PlayerService(manager);
        // 仅截图调试用（--dart-define=MIU_DEMO=1 或运行期 MIU_DEMO=1），
        // 发布包里两个开关都不会被打开。
        if (const bool.fromEnvironment('MIU_DEMO') ||
            Platform.environment['MIU_DEMO'] == '1') {
          unawaited(
            Future<void>.delayed(const Duration(seconds: 5), () async {
              const t = MusicTrack(
                id: 'demo',
                source: 'local',
                title: '你笑臉還比個 yeah 小漁港混了一天',
                artist: '张震岳',
                album: '搬家',
                cover: 'file:///tmp/demo/cover.jpg',
                duration: Duration(minutes: 3, seconds: 20),
                extra: <String, dynamic>{'path': '/tmp/demo/demo.wav'},
              );
              // 截图脚本常要连着换皮肤，这里允许运行期用环境变量覆盖，
              // 免得每换一个皮肤就要重编一次（仅 MIU_DEMO 调试包生效）。
              const demoSkinDefine = String.fromEnvironment('MIU_DEMO_SKIN');
              final demoSkin = demoSkinDefine.isNotEmpty
                  ? demoSkinDefine
                  : (Platform.environment['MIU_DEMO_SKIN'] ?? '');
              if (demoSkin.isNotEmpty) player.setSkin(demoSkin);
              unawaited(player.playTrack(t));
              // 只有截图首页时才跳过跳转（--dart-define=MIU_DEMO_HOME=1）
              if (!const bool.fromEnvironment('MIU_DEMO_HOME') &&
                  Platform.environment['MIU_DEMO_HOME'] != '1') {
                // 首帧前 navigator 可能还没挂上，轮询等它就绪再推
                for (var i = 0; i < 80; i++) {
                  final nav = navigatorKey.currentState;
                  if (nav != null) {
                    nav.push(playerRoute<void>());
                    break;
                  }
                  await Future<void>.delayed(const Duration(milliseconds: 250));
                }
              }
            }),
          );
        }
        // 主题跟着当前播放歌曲的封面走：换歌 / 恢复上次播放都会同步一次。
        // PlayerService 通知很密集，ThemePalette.follow 内部按封面地址去重，
        // 同一首歌里不会重复解码图片。
        void syncCoverAccent() =>
            unawaited(ThemePalette.instance.follow(player.current?.cover));
        player.addListener(syncCoverAccent);
        // 首次取色要解码封面大图（几百毫秒），放在首帧前会直接拖慢启动，
        // 也会让进软件的第一下操作发涩。改为首帧后再补。
        WidgetsBinding.instance.addPostFrameCallback((_) => syncCoverAccent());
        // 每次真正开始播放都写入最近播放：推荐画像 / 去重都用全量听歌记录
        player.onTrackStarted = (track) {
          library.addRecent(track);
          // 听歌榜单：本地流水（今日 / 本周 / 本月 / 近 7 天 / 最常听）
          unawaited(PlayLog.instance.record(track));
          // 播放历史：整首快照 + 去重计数（设置 → 播放历史里的那页）
          unawaited(PlayHistory.instance.record(track));
        };
        StartupTrace.instance.mark('main.ctor.player');
        // 1.51f：恢复上次歌曲完全放到首帧后（shell 首帧回调里会调，
        // single-flight 保证只跑一次）。原来首帧前 await 它 150ms 会拖慢首帧，
        // 而它本身是读盘 IO——正属于「阻塞主线程」那一类，这里彻底让路。
        StartupTrace.instance.mark('main.restoreLast.deferred');
        // 预热下载索引：播放页「下载」项据此显示「已下载」
        // 以下这些「互不依赖的初始化」统一挪到首帧之后再错峰启动（见
        // runApp 之后的 _spread 队列）。以前它们在 runApp 之前就 unawaited
        // 发出去，读盘 / 建连的回调全落在首帧那几百毫秒里，用户看到的就是
        // 「点开图标后先卡两秒」。
        // 本地音乐删除文件后，同步让下载索引失效
        LocalMusicService.onDeleted = DownloadService.instance.forgetPath;

        // 后台加载，失败也不影响界面
        unawaited(
          settings
              .load()
              .then((_) {
                // 固定上次切换好的音质：退出软件再打开沿用用户选择，
                // 而不是回落到播放器默认的 320k。
                // 按平台取：恢复出来的歌属于哪个平台，就用那个平台自己的档位。
                final curTrack = player.current;
                final saved = curTrack == null
                    ? settings.quality
                    : settings.qualityFor(
                        SettingsStore.qualityKeyOf(curTrack.source),
                      );
                if (saved.isNotEmpty) {
                  unawaited(player.setQuality(saved));
                }
              })
              .catchError((Object error) {
                debugPrint('SettingsStore.load failed: $error');
              }),
        );
        // 华为音乐内置接口的开关（默认开）：挪到首帧后错峰读
        // Apple Music（GD 音乐台）取流开关：同上
        // GD 音乐台连接预热：启动 4 秒后建连，首次点歌不用再握手
        Future<void>.delayed(const Duration(seconds: 4), () {
          unawaited(GdApi.instance.warmUp());
        });
        unawaited(
          library.load().catchError((Object error) {
            debugPrint('LibraryStore.load failed: $error');
          }),
        );

        StartupTrace.instance.mark('main.runApp');
        _appStarted = true;
        runApp(
          MultiProvider(
            providers: [
              Provider<HttpService>.value(value: http),
              Provider<LyricService>(create: (_) => LyricService(http)),
              Provider<RankService>(create: (_) => RankService(http)),
              Provider<UpdateService>(create: (_) => UpdateService(http)),
              ChangeNotifierProvider<SettingsStore>.value(value: settings),
              ChangeNotifierProvider<LibraryStore>.value(value: library),
              ChangeNotifierProvider<PluginManager>.value(value: manager),
              ChangeNotifierProvider<PlayerService>.value(value: player),
              ChangeNotifierProvider<ThemePalette>.value(
                value: ThemePalette.instance,
              ),
            ],
            child: const MiuMusicApp(),
          ),
        );
        StartupTrace.instance.mark('main.runApp.done');

        // ── 首帧后的启动装配：统一错峰 ──────────────────────────────
        // 以前这里是十几个 unawaited 同时起跑（媒体服务 + 通知权限弹窗 +
        // 五个历史库读盘 + 下载索引 + 监测上报 + 跨设备同步 + 音质记忆），
        // 首帧后那 1~2 秒主 isolate 上全是 IO 回调与 JSON 解析，
        // 滑首页就能看到规律性掉帧。现在按 0/120/280/500/900ms 铺开，
        // 每一档只做一件事，首帧后的手感是连续的。

        // 0ms：太晚会影响首播（媒体会话要尽早挂在系统上）
        _spread(0, () => _initMediaAndPermission(player));
        // 120ms：播放历史三件套（都是本地 JSON，体量不大）
        _spread(120, () => PlayLog.instance.load());
        _spread(120, () => PlayHistory.instance.load());
        _spread(120, () => ListenTime.instance.load());
        // 280ms：账号 / 下载索引 / 音质记忆
        _spread(280, () => AccountService.instance.load());
        _spread(280, () => XiaoaiService.instance.load());
        _spread(280, ActualQualityStore.instance.load);
        _spread(280, () async {
          await DownloadSettings.instance.load();
          await DownloadService.instance.warmUp();
        });
        // 500ms：音源能力开关（只读一个 bool，但会触发网络探测）
        _spread(500, () => HuaweiApi.instance.loadEnabled());
        _spread(500, () => AppleGdApi.instance.loadEnabled());
        // 1.51d：彻底移除进软件后的通知权限弹窗。
        // 系统授权框会在用户刚进首页时突然盖上来，正是「进软件就弹窗」的观感来源。
        // 媒体会话 / 锁屏控制照常初始化；Android 13+ 通知栏图标是否显示取决于
        // 用户系统设置，不再主动申请打扰。（需要时可到系统设置里自行开启。）
        // _ensureNotificationPermission 保留但不再于启动期调用。
        // 900ms：上报类（监测 / 跨设备同步）——和界面无关，越晚越好
        _spread(900, () => MonitorService.instance.start());
        _spread(900, () => LibrarySyncService.instance.start());
      }

      // 1.51f：启动看门狗不再阻塞首帧。SafeMode.check 只读一个 SharedPreferences
      // 标记，原来首帧前 await 它（带 600ms 超时）是「点开图标先卡一下」的来源之一。
      // 改为：直接进入正常启动，把 check 挪到首帧后异步跑——若发现上次是白屏 / 秒退，
      // 下一次启动才会走安全模式（诊断结果本来就是给「下一次」用的，不影响本次）。
      unawaited(SafeMode.check().catchError((Object _) {}));
      await bootNormal();
    },
    (error, stack) {
      debugPrint('FATAL: $error\n$stack');
      StartupTrace.instance.fail('main.zone.fatal', error, stack);
      // 崩溃 / 闪退自动收集：写日志 + 写崩溃标记，下次启动提示
      LogService.instance.writeCrash(error, stack);
      // 使用异常上报到监测页
      MonitorService.instance.error('$error', stack: '$stack');
      // 管理后台异常采集：闪退 / 未捕获异常
      ExceptionReporter.instance.reportCrash(error, stack);
      // 界面已经在跑了：绝不能再把整屏换成「启动失败」红屏。
      // 以前一个插件 HTTP 回调报错（如 __httpDone 未定义）就会把用户
      // 正在用的播放页整个顶掉 —— 这是「用着用着突然红屏」的根源。
      // 现在只记录 + 轻提示，功能层各自有超时/降级兜底。
      if (_appStarted) {
        _showSoftError(error);
        return;
      }
      runApp(FatalErrorApp(error: error));
    },
  );
}

/// 首帧之后是否为运行中（用于区分「启动期致命错误」与「运行期可恢复异常」）。
bool _appStarted = false;

/// 运行期异常只做轻提示，不替换界面。
void _showSoftError(Object error) {
  try {
    final ctx = navigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return;
    final text = '$error';
    final short = text.length > 60 ? '${text.substring(0, 60)}…' : text;
    ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(
      SnackBar(
        content: Text('操作出了点小问题：$short'),
        duration: const Duration(seconds: 2),
      ),
    );
  } catch (_) {}
}

/// 首帧之后异步初始化：媒体通知（旁路，失败不影响播放）+ 通知权限。
/// 首帧之后按时间片铺开互不依赖的初始化（见 bootNormal 里的调用）。
///
/// 之所以要这个：`unawaited` 只表示「不等待」，任务本身还是立刻起跑；
/// 十几个任务同时起跑，主 isolate 在首帧后的几百毫秒里被读盘 / 建连 /
/// JSON 解析塞满，界面就一顿一顿的。这里给每个任务一个明确的起跑时刻。
void _spread(int ms, FutureOr<void> Function() task) {
  Future<void>.delayed(Duration(milliseconds: ms), () {
    try {
      unawaited(
        Future<void>.sync(task).catchError((Object e) {
          debugPrint('startup task failed: $e');
        }),
      );
    } catch (e) {
      debugPrint('startup task failed: $e');
    }
  });
}

Future<void> _initMediaAndPermission(PlayerService player) async {
  StartupTrace.instance.mark('media.init.start');
  try {
    await MediaService.init(player);
    // 沉浸式播放锁屏（系统允许的锁屏 Activity）：恢复开关并等首帧数据
    await LockScreen.instance.init(player);
    // 锁屏上滑 / 通知栏点击 → 落到播放页（App 在后台也要能接着显示）
    Future<void> openPlayerPage() async {
      for (var i = 0; i < 20; i++) {
        final nav = navigatorKey.currentState;
        if (nav != null) {
          nav.push(playerRoute<void>());
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
    }

    LockScreen.onEnter = () => unawaited(openPlayerPage());
    // 从媒体通知栏点进来的（冷启动）：直接落到播放页
    if (await LockScreen.instance.consumeOpenPlayer()) {
      unawaited(openPlayerPage());
    }
    StartupTrace.instance.mark('media.init.done');
  } catch (e) {
    StartupTrace.instance.fail('media.init', e);
    debugPrint('媒体通知初始化异常：$e');
  }
  // 通知权限不在这里申请：Android 13 的授权弹窗会盖住刚出来的首页，
  // 用户第一眼看到的是系统弹窗而不是界面。交给 bootNormal 的错峰队列。
}

/// Android 13+ 没有通知权限时媒体通知完全不显示；
/// 被永久拒绝（两次拒绝）后 request() 不再弹窗，需引导用户去系统设置。
Future<void> _ensureNotificationPermission() async {
  try {
    var status = await Permission.notification.status;
    if (status.isGranted || status.isRestricted || status.isLimited) return;
    if (status.isPermanentlyDenied) {
      await Permission.notification.request();
      status = await Permission.notification.status;
      if (!status.isGranted) {
        await openAppSettings();
      }
      return;
    }
    await Permission.notification.request();
  } catch (e) {
    debugPrint('通知权限申请失败：$e');
  }
}

/// 兜底错误页：任何未捕获异常都不会再让用户面对纯空白。
class FatalErrorApp extends StatelessWidget {
  const FatalErrorApp({super.key, required this.error});

  final Object error;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: const Color(0xFF141414),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '启动失败',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: SingleChildScrollView(
                    child: SelectableText(
                      '$error',
                      style: const TextStyle(
                        color: Color(0xFFFF8A80),
                        fontSize: 13,
                        height: 1.5,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
