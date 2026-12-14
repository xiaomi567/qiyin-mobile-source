import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../widgets/auto_image.dart';
import '../widgets/premium_gate.dart';
import '../../services/license_service.dart';
import '../widgets/aurora_flow.dart';
import '../widgets/deep_theme.dart';
import '../../core/cover_palette.dart';
import '../../core/theme_palette.dart';
import '../../models/music_track.dart';
import '../../models/music_sheet.dart';
import '../../services/library_store.dart';
import '../../services/lyric_service.dart';
import '../../plugins/plugin_manager.dart';
import '../../services/download_service.dart';
import '../../services/player_service.dart';
import '../../services/settings_store.dart';
import '../widgets/download_sheet.dart';
import '../widgets/quality_sheet.dart';
import '../widgets/slide_route.dart';
import 'audio_engine_page.dart';
import 'hx_audio_pro_page.dart';
import '../widgets/player_detail_route.dart';
import '../widgets/track_cover.dart';
import '../widgets/wave_lyric_stage.dart';
import 'lyric_settings_page.dart';
import 'lyrics_page.dart';
import 'queue_page.dart';
import '../../core/net_image.dart';
import '../../platform/app_form.dart';
import 'car_player_page.dart';

/// 歌名 + 「网易云兜底」行内标签。
///
/// 只有播放器确实走了内置网易云接续（短片段换整首）时才出现，用
/// `context.select` 精准订阅，不影响其它皮肤的刷新。做成 Text.rich +
/// WidgetSpan 而不是外面套 Row：各皮肤原来的 maxLines / ellipsis / 对齐
/// 全部原样保留，不会因为多一层 Row 挤坏版式。
Widget songTitleWithFallbackBadge(
  BuildContext context, {
  required String text,
  required TextStyle style,
  int maxLines = 1,
  TextOverflow overflow = TextOverflow.ellipsis,
}) {
  // 酷狗 / 网易云兜底已按需求取消，恒不显示兜底标签。
  const active = false;
  if (!active) {
    return Text(text, maxLines: maxLines, overflow: overflow, style: style);
  }
  final badgeSize = ((style.fontSize ?? 16) * 0.5).clamp(9.0, 11.0);
  return Text.rich(
    TextSpan(
      style: style,
      children: [
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
            decoration: BoxDecoration(
              color: const Color(0xFF2F7BEA).withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: const Color(0xFF2F7BEA).withValues(alpha: 0.7),
                width: 0.6,
              ),
            ),
            child: Text(
              '酷狗兜底',
              style: TextStyle(
                color: const Color(0xFF6FA8FF),
                fontSize: badgeSize,
                fontWeight: FontWeight.w700,
                height: 1.1,
              ),
            ),
          ),
        ),
        const WidgetSpan(child: SizedBox(width: 6)),
        TextSpan(text: text),
      ],
    ),
    maxLines: maxLines,
    overflow: overflow,
  );
}

/// 按设备形态选播放页：车机端一律走车机横屏版式（CarPlay / 栖音Car / 澄光），
/// 不再把手机那套全量皮肤搬进车里；其它端仍是手机播放页。
Widget buildPlayerPage() => DeviceForm.current == AppForm.car
    ? const CarPlayerPage()
    : const PlayerPage();

/// 搜索 / 歌单点歌专用：车机端也进手机播放页（经典、Apple Music、流光、
/// 光波、澄光这几套已经做过横屏适配），其余入口仍走 [buildPlayerPage]。
Route<T> phonePlayerRoute<T>({bool roamToast = false}) =>
    _playerRoute<T>(() => PlayerPage(roamToast: roamToast));

/// 播放页二级页（歌词 / 播放列表）转场：见 player_detail_route.dart。
/// 封面位置 / 尺寸的变化由 Hero（tag: player-cover）完成。

/// 默认播放页路由：车机端进车机横屏版式，其它端进手机播放页。
Route<T> playerRoute<T>() => _playerRoute<T>(buildPlayerPage);

/// 播放页进出转场：封面放大 / 缩回 + 整页淡入。
///
/// 和参考视频一致：点迷你条时，左下角那枚 38 的小封面（Hero）一路长到
/// 播放页中间的大封面，同时页面内容淡入并轻微上浮；退出时同一段倒放，
/// 封面缩回迷你条原位。不再整页从屏幕下沿推上来。
///
/// 为什么是路由级而不是皮肤级：皮肤只决定「播放页里面长什么样」，
/// 只要所有入口都走这里，各套皮肤拿到的进出动画就是同一份。
/// 车机端仍是原来的 [slideUpRoute]（横屏整页位移，且车机不做圆角）。
Route<T> _playerRoute<T>(Widget Function() build) {
  if (DeviceForm.current == AppForm.car) {
    return slideUpRoute<T>((_) => build());
  }
  return PageRouteBuilder<T>(
    opaque: true,
    barrierColor: Colors.transparent,
    // 340/280：比原来的 380/320 略快，进出更利落；封面飞行仍由 Hero 补足
    // 空间感，页面不再拖长整体节奏。
    transitionDuration: const Duration(milliseconds: 340),
    reverseTransitionDuration: const Duration(milliseconds: 280),
    pageBuilder: (_, __, ___) => build(),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          // 只上浮 3.5% 屏高：封面靠 Hero 放大，页面再整块上移会显得「跳」。
          position: Tween<Offset>(
            begin: const Offset(0, 0.035),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        ),
      );
    },
  );
}

/// 搜索页转场：背后先做一次磨砂（首页糊掉），搜索页再自下往上 40px
/// 淡入到位——和「点一下搜索框，首页退成背景、搜索页浮上来」一致。
///
/// 磨砂层只在过渡期间存在（t 到 1 就整块摘掉），动画结束后不再有
/// 全屏 BackdropFilter 常驻，功耗和静止时完全一样。
Route<T> searchRoute<T>(Widget child) {
  return PageRouteBuilder<T>(
    opaque: true,
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 300),
    reverseTransitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (_, __, ___) => child,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return AnimatedBuilder(
        animation: curved,
        child: child,
        builder: (context, child) {
          final t = curved.value.clamp(0.0, 1.0);
          return Stack(
            children: [
              if (t < 0.999)
                Positioned.fill(
                  child: IgnorePointer(
                    child: BackdropFilter(
                      filter: ui.ImageFilter.blur(
                        sigmaX: 16 * t,
                        sigmaY: 16 * t,
                      ),
                      child: ColoredBox(
                        color: Colors.black.withOpacity(0.16 * t),
                      ),
                    ),
                  ),
                ),
              Positioned.fill(
                child: Opacity(
                  opacity: t,
                  child: Transform.translate(
                    offset: Offset(0, 40 * (1 - t)),
                    child: child,
                  ),
                ),
              ),
            ],
          );
        },
      );
    },
  );
}

/// 通用苹果转场：全 App 页面统一使用（设置页除外）。
/// 与 playerRoute 同一套动效：淡入 + 轻微上移，420ms 进 / 320ms 退。
Route<T> appleRoute<T>(Widget child) {
  return PageRouteBuilder<T>(
    // opaque:true：整页不透明，Flutter 不需要把下层页面一起合成。
    // 原来 opaque:false + 420ms 淡入 + 上移，等于每次进页面都把两棵
    // 页面树同时画 420ms，这是「软件整体发卡」的元凶之一。
    opaque: true,
    barrierColor: Colors.black,
    transitionDuration: const Duration(milliseconds: 170),
    reverseTransitionDuration: const Duration(milliseconds: 150),
    pageBuilder: (_, __, ___) => child,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      return FadeTransition(
        opacity: CurvedAnimation(
          parent: animation,
          curve: Curves.easeOut,
          reverseCurve: Curves.easeIn,
        ),
        child: child,
      );
    },
  );
}

class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, this.roamToast = false});

  /// 从「音乐漫游」点场景进来时置 true：页面出现后在下方弹一条
  /// 「已切换到音乐漫游」的胶囊提示，1.9 秒后自动淡出。
  final bool roamToast;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage>
    with SingleTickerProviderStateMixin {
  /// 歌词渲染用的行列表。
  ///
  /// 开启「逐行歌词支持翻译」后，双语歌词会折叠成「原文 + 小字译文」：
  /// 行数变了，所以所有渲染 / 高亮都必须走这里取，否则索引会错位
  /// （表现就是高亮跳行、歌词对不上）。
  /// 在「屏幕实际渲染的行」里找当前行。
  ///
  /// 不能直接用 `Lyrics.indexAt`：开启翻译后译文行会折叠，行数和
  /// 原始行列表不一致，用原索引去取会错位（高亮跳行 / 歌词串行）。
  static int _lyricIndex(List<LyricLine> lines, Duration position) {
    if (lines.isEmpty) return -1;
    var low = 0;
    var high = lines.length - 1;
    var result = -1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (lines[mid].time <= position) {
        result = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return result;
  }

  List<LyricLine> _viewLines(Lyrics? lyrics) {
    if (lyrics == null || lyrics.isEmpty) return const <LyricLine>[];
    final settings = context.read<SettingsStore>();
    if (!settings.lyricTranslation) return lyrics.lines;
    return lyrics.displayLines(withTranslation: true);
  }

  Color _accent = const Color(0xFF51607A);
  String? _accentSource;
  double? _dragSeconds;
  Lyrics? _lyrics;
  String? _lyricUid;

  // Pad 播放页：左封面 + 右歌词；歌词行高固定，靠 scrollController 居中当前行
  int _padLyricIndex = -2;
  final ScrollController _padLyricScroll = ScrollController();

  /// 浮光上下滑切歌：跟手位移（ValueNotifier 局部重建，避免整页 setState 卡顿）+ 松手回弹。
  final ValueNotifier<double> _swipe = ValueNotifier<double>(0);
  late final AnimationController _swipeCtrl;
  double _swipeFrom = 0;

  /// 横竖屏切换后的短暂降载窗口：此期间光波只画静态层。
  bool _settling = false;
  bool _wasLandscape = false;
  Timer? _settleTimer;

  /// 上一次做过方向决策的皮肤：光波 = 强制横屏，其它 = 放开方向。
  /// null 表示还没决策过，进页面时不会主动改方向（尊重用户当前朝向）。
  String? _orientationSkin;

  /// 光波横屏里「左边缘右滑」累计位移，用于判定是否够格退出横屏。
  double _waveSwipeDx = 0;

  /// 切歌方向：1 = 下一首（新内容自下方滑入），-1 = 上一首（自上方滑入）。
  int _swipeDir = 1;

  /// 浮光皮肤的进度条：初始是短条，点一下就拉长到整行；
  /// [_glowSeek] 是拖动中的本地值（松手才真正 seek，避免拖动卡顿）。
  bool _glowBarOpen = false;
  double? _glowSeek;

  /// 「已切换到音乐漫游」提示：进入播放页后短暂露出再淡出。
  bool _roamToastOn = false;
  Timer? _roamToastTimer;

  @override
  void initState() {
    super.initState();
    _swipeCtrl =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 240),
        )..addListener(() {
          _swipe.value =
              _swipeFrom *
              (1 - Curves.easeOutCubic.transform(_swipeCtrl.value));
        });
    if (widget.roamToast) {
      // 等页面真正落位再弹：跟路由淡入错开，不会糊在一块。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _roamToastOn = true);
        _roamToastTimer?.cancel();
        _roamToastTimer = Timer(const Duration(milliseconds: 1900), () {
          if (mounted) setState(() => _roamToastOn = false);
        });
      });
    }
  }

  @override
  void dispose() {
    _roamToastTimer?.cancel();
    _settleTimer?.cancel();
    // 光波强制横屏是「播放页专属」的：离开页面就把方向放开，
    // 否则回到首页 / 歌单整个 App 都被按在横屏。
    if (_orientationSkin == 'wave') {
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    }
    _padLyricScroll.dispose();
    _swipeCtrl.dispose();
    _swipe.dispose();
    super.dispose();
  }

  /// 皮肤驱动的方向锁：光波是横屏专属版式，选中即锁横屏；
  /// 换回竖屏皮肤 / 离开播放页时放开。
  /// 平板、车机、TV 的方向由 [DeviceForm.applyWindowChrome] 统一管，这里不插手。
  void _syncSkinOrientation(String skin) {
    if (DeviceForm.current != AppForm.phone) return;
    if (_orientationSkin == skin) return;
    final firstDecision = _orientationSkin == null;
    _orientationSkin = skin;
    // 进页面时本来就不是光波：什么都不做，别把用户正常的竖屏锁死。
    if (firstDecision && skin != 'wave') return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _orientationSkin != skin) return;
      if (skin == 'wave') {
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      } else if (!firstDecision) {
        // 从横屏皮肤退出来：先强锁竖屏，保证用户看到的一定是竖屏播放页，
        // 不会因为手机还横着而继续停在横向版式里。过一会儿再放开方向，
        // 避免影响后续正常使用。
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
          DeviceOrientation.portraitDown,
        ]);
        Future<void>.delayed(const Duration(milliseconds: 700), () {
          if (!mounted || _orientationSkin == 'wave') return;
          SystemChrome.setPreferredOrientations(DeviceOrientation.values);
        });
      } else {
        SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      }
    });
  }

  void _swipeBack() {
    if (_swipe.value.abs() < 0.5) {
      _swipe.value = 0;
      return;
    }
    _swipeFrom = _swipe.value;
    _swipeCtrl.forward(from: 0);
  }

  /// 歌词去重键：网盘曲目在后台识别完成后 uid 不变、但匹配 id 变了，
  /// 只比对 uid 会一直用「没歌词」的旧结果。
  String _lyricKeyOf(MusicTrack t) =>
      '${t.uid}|${t.extra['matchSource'] ?? ''}|${t.extra['matchId'] ?? ''}';

  /// 歌词缓存：播放页是每次新开的（路由销毁重建），没有缓存的话
  /// 每次进页面都要走一遍「内置接口 + JS 沙箱取歌词」——QuickJS 求值是
  /// 同步的，正好卡在入场动画上，用户看到的就是「进播放页卡一下」。
  static final Map<String, Lyrics> _lyricCache = <String, Lyrics>{};

  /// 把「非起播必需」的动作（歌词 / 封面取色）推到起播完成之后。
  ///
  /// 歌单点歌后播放页和取流是同时开始的：歌词走 JS 沙箱、取色要下封面，
  /// 以前 280ms / 80ms 就发出去，正好和「取流 + 首包缓冲」抢沙箱与连接，
  /// 就是播放页一直转圈的那几秒。现在先让音频跑起来，再补这些装饰。
  void _deferUntilStarted(void Function() action, {int attempt = 0}) {
    Future<void>.delayed(Duration(milliseconds: attempt == 0 ? 900 : 600), () {
      if (!mounted) return;
      bool loading = false;
      try {
        loading = context.read<PlayerService>().isLoading;
      } catch (_) {}
      if (loading && attempt < 2) {
        _deferUntilStarted(action, attempt: attempt + 1);
        return;
      }
      action();
    });
  }

  void _maybeLoadLyrics(MusicTrack track) {
    final key = _lyricKeyOf(track);
    if (_lyricUid == key) return;
    _lyricUid = key;
    final cached = _lyricCache[key];
    if (cached != null) {
      _lyrics = cached;
      return;
    }
    _lyrics = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _deferUntilStarted(() {
        if (!mounted || _lyricUid != key) return;
        _loadLyrics(track);
      });
    });
  }

  Future<void> _loadLyrics(MusicTrack track) async {
    final key = _lyricKeyOf(track);
    // 构建期演示（--dart-define=MIU_DEMO=1）：给演示曲塞一份假歌词，
    // 方便在没有曲库的构建机上校对播放页排版；发布包该分支恒不成立。
    if (const bool.fromEnvironment('MIU_DEMO') && track.id == 'demo') {
      if (!mounted || _lyricUid != key) return;
      setState(() => _lyrics = _demoLyrics());
      return;
    }
    final manager = context.read<PluginManager>();
    final service = context.read<LyricService>();
    final preferTtml = context.read<SettingsStore>().preferTtml;
    Lyrics? result;
    try {
      result = await service.fetchOnline(
        track,
        preferTtml: preferTtml,
        pluginLyric: () => manager.lyric(track),
      );
    } catch (_) {}
    if (!mounted || _lyricUid != key) return;
    if (result != null && !result.isEmpty) {
      // 只缓存有内容的歌词：空结果下次进页面再试（可能只是当时网络抖了）
      if (_lyricCache.length > 40) _lyricCache.remove(_lyricCache.keys.first);
      _lyricCache[key] = result;
    }
    setState(() => _lyrics = result);
  }

  /// 仅演示用：和参考图一致的歌词排版校验数据。
  static Lyrics _demoLyrics() {
    const raw = <String>[
      '照片裡的我和你 那段日子過得很',
      '從沒憂慮',
      '你笑臉還比個 yeah 小漁港混了一天',
      '這濕熱的季節 海風靜靜吹',
      '是一個眼 那些年',
      '照片裡的我和你 一段故事悄悄藏',
      '在回憶裡',
      '沒有什麼改變 只是被動又重複',
      '照片裡的我和你 那段日子過得很',
      '從沒憂慮',
      '你笑臉還比個 yeah 小漁港混了一天',
      '這濕熱的季節 海風靜靜吹',
      '是一個眼 那些年',
    ];
    return Lyrics(<LyricLine>[
      for (var i = 0; i < raw.length; i++)
        LyricLine(Duration(seconds: i * 6), raw[i]),
    ]);
  }

  /// 本次切歌是否由「上下滑」触发。
  ///
  /// 只为滑动手势播放苹果式整页推入动画：点上一首 / 下一首按钮、
  /// 通知栏、耳机线控、播完自动下一首这些**都不该有翻页动画**
  /// （快速连点时会觉得整页在抖）。
  bool _slideSwitch = false;

  /// 上一次渲染的曲目 uid，用来判断「刚刚真的换歌了」。
  String _shownUid = '';

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    // 光波选上就自动横屏，换成别的皮肤再放开（见 _syncSkinOrientation）。
    _syncSkinOrientation(player.effectiveSkin);
    final track = player.current;
    final inner = _buildInner(context);
    if (track == null) return inner;

    // 换歌后（不管是滑动还是按钮）把「滑动标记」复位，
    // 这样下一次按钮切歌就不会再带整页推入动画。
    if (track.uid != _shownUid) {
      _shownUid = track.uid;
      if (_slideSwitch) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _slideSwitch) setState(() => _slideSwitch = false);
        });
      }
    }

    // 任何皮肤都支持上下滑切歌：
    //   上滑 → 下一首，下滑 → 上一首（带苹果那种「整页上/下推入」的动画）。
    final page = GestureDetector(
      behavior: HitTestBehavior.translucent,
      onVerticalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        if (v < -220) {
          // 上滑：下一首
          setState(() => _slideSwitch = true);
          player.next();
        } else if (v > 220) {
          // 下滑：上一首
          setState(() => _slideSwitch = true);
          player.previous();
        }
      },
      child: AnimatedSwitcher(
        // 换歌只做「内容交叉淡入」：中间那颗播放按钮原地不动，
        // 不会跟着整页一起滑走（对齐 MeloX 的切歌观感 —— 封面 / 歌名 /
        // 进度条换掉，底部控制栏纹丝不动）。
        duration: _slideSwitch
            ? const Duration(milliseconds: 180)
            : Duration.zero,
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeIn,
        layoutBuilder: (current, previous) => Stack(
          fit: StackFit.expand,
          children: <Widget>[...previous, if (current != null) current],
        ),
        transitionBuilder: (child, animation) {
          // 只做淡入淡出，位移恒为 0：上一版是整页上下推（320ms），
          // 快连点下一首时整页抖、中间按钮跟着跑，手感发飘。
          return FadeTransition(
            opacity: CurvedAnimation(
              parent: animation,
              curve: Curves.easeOut,
              reverseCurve: Curves.easeIn,
            ),
            child: RepaintBoundary(child: child),
          );
        },
        child: KeyedSubtree(
          key: ValueKey<String>('v-${track.uid}'),
          child: inner,
        ),
      ),
    );

    // 漫游提示挂在页面最外层：不挑皮肤，各套版式都能看见。
    return Stack(
      children: [
        page,
        if (widget.roamToast)
          Positioned(
            left: 0,
            right: 0,
            bottom: 118 + MediaQuery.of(context).padding.bottom * 0.2,
            child: IgnorePointer(
              child: Center(
                child: AnimatedOpacity(
                  opacity: _roamToastOn ? 1 : 0,
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  child: AnimatedSlide(
                    offset: _roamToastOn ? Offset.zero : const Offset(0, 0.35),
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    child: _roamToast(),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 「已切换到音乐漫游」胶囊：深色半透明 + 一颗漫游星标。
  Widget _roamToast() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.auto_awesome_rounded,
            size: 15,
            color: Colors.white70,
          ),
          const SizedBox(width: 7),
          Text(
            '已切换到音乐漫游',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.94),
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInner(BuildContext context) {
    final player = context.watch<PlayerService>();
    final library = context.watch<LibraryStore>();
    final track = player.current;
    final apple = player.skin == 'apple';

    if (track == null) {
      return const Scaffold(
        backgroundColor: Color(0xFF0B0B0D),
        body: Center(
          child: Text('暂无播放', style: TextStyle(color: Colors.white54)),
        ),
      );
    }

    if (track.cover != _accentSource) {
      _accentSource = track.cover;
      // 取色要解一遍封面（解码 + 直方图），放在 build 里就是进场第一帧
      // 直接卡一下。改成首帧渲染完再取，页面先把封面 / 歌名画出来。
      final coverForAccent = track.cover;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _deferUntilStarted(() {
          if (!mounted) return;
          if (_accentSource != coverForAccent) return;
          _loadAccent(coverForAccent);
        });
      });
    }

    // 光波：横屏专属皮肤，竖屏时给出旋转提示
    final size = MediaQuery.of(context).size;
    final landscape = size.width > size.height;
    // 横竖屏切换的 260ms 内先暂停光波动画：避免与整页重建抢帧。
    if (landscape != _wasLandscape) {
      _wasLandscape = landscape;
      _settling = true;
      _settleTimer?.cancel();
      _settleTimer = Timer(const Duration(milliseconds: 260), () {
        if (mounted) setState(() => _settling = false);
      });
    }
    if (player.effectiveSkin == 'wave') {
      _maybeLoadLyrics(track);
      if (landscape) {
        return _buildWaveLandscape(context, player, track);
      }
      return _buildWaveLocked(context, player);
    }

    // 横屏（平板/手机横屏）：默认「左方封面 + 右满列歌词」。
    if (size.width > size.height) {
      // 车机端：搜索 / 歌单点歌进的就是手机播放页，皮肤按手机横屏版式渲染
      // （经典 / Apple Music / 流光 / 浮光 / 星澜 / 光波 / 澄光）。
      final carForm = DeviceForm.current == AppForm.car;
      final skin = carForm && (player.skin == 'carplay' || player.skin == 'car')
          ? 'apple'
          : player.skin;
      if (skin == 'clear') {
        // 手机横屏单独一版（左封面 + 封面下炫光进度条 + 右侧歌名歌词），
        // 平板横屏保持原来那一套，互不影响。车机跟手机同一版。
        if (carForm || DeviceForm.current == AppForm.phone) {
          return _buildPhoneClear(context, player, track, library);
        }
        return _buildPadClear(context, player, track, library);
      }
      // 手机横屏：经典 / Apple Music / 流光 / 浮光 / 星澜 回到手机自己的
      // 横版版式（左封面 + 右信息列）。平板那套横屏版式只给平板 / TV 用。
      // 车机搜索 / 歌单点播同样走这一套，版式与手机横屏一致。
      if ((carForm || DeviceForm.current == AppForm.phone) &&
          const {'classic', 'apple', 'flow', 'glow', 'star'}.contains(skin)) {
        final flowSkin = skin == 'flow';
        return _buildLandscape(
          context,
          player,
          track,
          library,
          light: flowSkin,
          flowStyle: flowSkin,
          showFavorite: skin != 'apple',
        );
      }
      // 黑胶皮肤已下线：老用户存档里还是 'vinyl' 时回退到横屏默认皮肤，
      // 不至于开出一个已经不存在的版式。
      if (player.skin == 'vinyl') {
        if (carForm || DeviceForm.current == AppForm.phone) {
          return _buildLandscape(
            context,
            player,
            track,
            library,
            light: false,
            flowStyle: false,
          );
        }
        return _buildPadApple(context, player, track, library);
      }
      return _buildPadApple(context, player, track, library);
    }

    // 澄光：竖屏也有自己的一套（暖橙到深蓝的柔光 + 方封面 + 单行歌词）
    if (player.skin == 'clear') {
      _maybeLoadLyrics(track);
      return _buildClearPortrait(context, player, track, library);
    }

    if (player.skin == 'flow') {
      _maybeLoadLyrics(track);
      return _buildFlow(context, player, track);
    }
    if (player.skin == 'glow') {
      _maybeLoadLyrics(track);
      return _buildGlow(context, player, track);
    }
    if (player.skin == 'star') {
      return _buildStar(context, player, track, library);
    }

    final duration = player.duration.inMilliseconds > 0
        ? player.duration
        : (track.duration ?? Duration.zero);
    final maxSeconds = duration.inSeconds <= 0
        ? 1.0
        : duration.inSeconds.toDouble();
    final positionSeconds =
        (_dragSeconds ?? player.position.inSeconds.toDouble())
            .clamp(0.0, maxSeconds)
            .toDouble();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF0B0B0D),
        body: Stack(
          fit: StackFit.expand,
          children: [
            _background(track.cover, apple: apple),
            if (apple)
              // 整屏封面没有独立控件可以点，这里放一个透明热区：
              // 点上半屏 = 打开歌词（和经典皮肤的封面点击行为一致）。
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: MediaQuery.of(context).size.height * 0.5,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _openLyrics(context),
                ),
              ),
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  // Apple 皮肤的压暗已经做在 _background 里了，
                  // 这里不能再叠一层，否则封面会被二次压灰、和下半屏又不协调。
                  colors: apple
                      ? const [
                          Colors.transparent,
                          Colors.transparent,
                          Colors.transparent,
                          Colors.transparent,
                        ]
                      : [
                          _accent.withValues(alpha: 0.42),
                          _accent.withValues(alpha: 0.76),
                          const Color(0xFF0B0B0D),
                        ],
                  stops: apple
                      ? const [0.0, 0.4, 0.7, 1.0]
                      : const [0.0, 0.55, 1.0],
                ),
              ),
            ),
            SafeArea(
              child: Column(
                children: [
                  if (!apple) ...[
                    const SizedBox(height: 6),
                    Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.28),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ] else
                    const SizedBox(height: 8),
                  if (apple)
                    // 封面已铺在上屏背景里（见 _background），这里只留弹性空白，
                    // 把信息区推到封面下沿之下。
                    const Spacer()
                  else
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final side = math.max(
                            80.0,
                            math.min(
                              constraints.maxWidth - (apple ? 20 : 56),
                              constraints.maxHeight - (apple ? 26 : 12),
                            ),
                          );
                          return Center(
                            child: Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(
                                  apple ? 6 : 28,
                                ),
                                boxShadow: apple
                                    ? null
                                    : [
                                        BoxShadow(
                                          color: Colors.black.withValues(
                                            alpha: 0.22,
                                          ),
                                          blurRadius: 48,
                                          spreadRadius: 2,
                                          offset: const Offset(0, 10),
                                        ),
                                      ],
                              ),
                              child: GestureDetector(
                                onTap: () => _openLyrics(context),
                                child: Hero(
                                  tag: 'player-cover',
                                  createRectTween: (begin, end) =>
                                      MaterialRectArcTween(
                                        begin: begin,
                                        end: end,
                                      ),
                                  child: AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 320),
                                    switchInCurve: Curves.easeOutCubic,
                                    switchOutCurve: Curves.easeInCubic,
                                    transitionBuilder: (child, anim) =>
                                        FadeTransition(
                                          opacity: anim,
                                          child: ScaleTransition(
                                            scale: Tween<double>(
                                              begin: 0.96,
                                              end: 1,
                                            ).animate(anim),
                                            child: child,
                                          ),
                                        ),
                                    child: TrackCover(
                                      key: ValueKey(track.uid),
                                      url: track.cover,
                                      size: side,
                                      radius: apple ? 6 : 28,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(28, 22, 24, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              songTitleWithFallbackBadge(
                                context,
                                text: track.title,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 27,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                track.artist.isEmpty ? '未知歌手' : track.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.62),
                                  fontSize: 16,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _CircleButton(
                          icon: library.isFavorite(track)
                              ? (apple
                                    ? Icons.star_rounded
                                    : Icons.favorite_rounded)
                              : (apple
                                    ? Icons.star_border_rounded
                                    : Icons.favorite_border_rounded),
                          color: library.isFavorite(track)
                              ? const Color(0xFFFF5A6E)
                              : Colors.white,
                          onTap: () => _toggleFav(track),
                        ),
                        const SizedBox(width: 10),
                        _CircleButton(
                          icon: Icons.more_horiz_rounded,
                          color: Colors.white,
                          onTap: () => _showMore(context, track),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
                    child: _progress(player, positionSeconds, maxSeconds),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(28, 0, 28, 0),
                    child: Row(
                      children: [
                        Text(
                          _format(Duration(seconds: positionSeconds.round())),
                          style: _timeStyle,
                        ),
                        Expanded(
                          child: Center(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => showQualitySheet(
                                context,
                                track,
                                accent: _accent,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    // 音质行只留文字：平台图标统一收进音质
                                    // 选择面板顶部，这里再放一个图标会让
                                    // 「无损 · Lossless」显得拥挤。
                                    QualityChipText(
                                      track: track,
                                      quality: player.effectiveQuality,
                                      source: player.effectiveSource,
                                      style: TextStyle(
                                        color: Colors.white.withValues(
                                          alpha: 0.62,
                                        ),
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        Text(_format(duration), style: _timeStyle),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        IconButton(
                          onPressed: () => player.previous(),
                          icon: const Icon(Icons.skip_previous_rounded),
                          iconSize: 40,
                          color: Colors.white,
                        ),
                        SizedBox(
                          width: 76,
                          height: 76,
                          child: player.isLoading
                              ? const Center(
                                  // 切歌 / 取流中：中间按钮自动「关闭」成静态播放键 ▶，停止转动；
                                  // 取流成功出声后自动切回暂停键 ‖（播放状态）。
                                  child: Icon(
                                    Icons.play_arrow_rounded,
                                    size: 62,
                                    color: Colors.white,
                                  ),
                                )
                              : IconButton(
                                  onPressed: player.toggle,
                                  icon: Icon(
                                    player.isPlaying
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                  ),
                                  iconSize: 62,
                                  color: Colors.white,
                                ),
                        ),
                        IconButton(
                          onPressed: () => player.next(),
                          icon: const Icon(Icons.skip_next_rounded),
                          iconSize: 40,
                          color: Colors.white,
                        ),
                      ],
                    ),
                  ),
                  // 底栏不放音量条：左右喇叭 + 白色滑块那条是 Apple Music
                  // 手机客户端的做法，这里两个皮肤统一收掉，只留「播放控制 +
                  // 歌词 / 投屏 / 队列」三图标，底栏更干净。
                  // 音量交给侧键和系统音量面板。
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(44, 0, 44, 12),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        _BottomAction(
                          icon: Icons.lyrics_outlined,
                          onTap: () => _openLyrics(context),
                        ),
                        _BottomAction(
                          icon: Icons.airplay_rounded,
                          badge: true,
                          onTap: () => _toast(context, '投屏功能开发中'),
                        ),
                        _BottomAction(
                          icon: Icons.queue_music_rounded,
                          onTap: () => _openQueue(context),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // 星澜皮肤（大封面 + 取色纯色区 + 居中控制）
  // ------------------------------------------------------------------
  Widget _buildStar(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
    LibraryStore library,
  ) {
    final accent = _accent;
    final bg = Color.alphaBlend(Colors.black.withValues(alpha: 0.12), accent);
    final duration = player.duration.inMilliseconds > 0
        ? player.duration
        : (track.duration ?? Duration.zero);
    final maxSeconds = duration.inSeconds <= 0
        ? 1.0
        : duration.inSeconds.toDouble();
    final positionSeconds =
        (_dragSeconds ?? player.position.inSeconds.toDouble())
            .clamp(0.0, maxSeconds)
            .toDouble();
    final favorite = library.isFavorite(track);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: bg,
        body: Column(
          children: [
            Expanded(
              flex: 60,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // 大头像 = 整屏封面：点它进歌词页，封面用 Hero 从整屏
                  // 缩成左上角小图；进播放列表时是同一段收缩动画。
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _openLyrics(context),
                      child: Hero(
                        tag: 'player-cover',
                        createRectTween: (begin, end) =>
                            MaterialRectArcTween(begin: begin, end: end),
                        child: track.cover != null && track.cover!.isNotEmpty
                            ? AutoImage(
                                imageUrl: track.cover!,
                                httpHeaders: imageHeaders(track.cover!),
                                fit: BoxFit.cover,
                                errorWidget: (_, __, ___) =>
                                    Container(color: bg),
                              )
                            : Container(color: bg),
                      ),
                    ),
                  ),
                  // 底部柔和过渡，和纯色区无缝衔接
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(
                      height: 90,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [bg.withValues(alpha: 0), bg],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              flex: 40,
              child: Container(
                width: double.infinity,
                color: bg,
                padding: const EdgeInsets.fromLTRB(24, 10, 24, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => _openLyrics(context),
                                child: songTitleWithFallbackBadge(
                                  context,
                                  text: track.title,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 22,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.2,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                track.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xCCFFFFFF),
                                  fontSize: 15,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _StarButton(
                          icon: favorite
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          onTap: () => _toggleFav(track),
                        ),
                        const SizedBox(width: 10),
                        _StarButton(
                          icon: Icons.more_vert_rounded,
                          onTap: () => _showMore(context, track),
                        ),
                      ],
                    ),
                    const Spacer(),
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        activeTrackColor: Colors.white,
                        inactiveTrackColor: const Color(0x40FFFFFF),
                        thumbColor: Colors.white,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 5,
                        ),
                        overlayShape: SliderComponentShape.noOverlay,
                      ),
                      child: Slider(
                        min: 0,
                        max: maxSeconds,
                        value: positionSeconds,
                        onChanged: (value) =>
                            setState(() => _dragSeconds = value),
                        onChangeEnd: (value) {
                          player.seek(Duration(seconds: value.round()));
                          setState(() => _dragSeconds = null);
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Row(
                        children: [
                          Text(
                            _format(Duration(seconds: positionSeconds.round())),
                            style: const TextStyle(
                              color: Color(0xB3FFFFFF),
                              fontSize: 11.5,
                            ),
                          ),
                          const Spacer(),
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => showQualitySheet(
                              context,
                              track,
                              accent: _accent,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              child: const SizedBox.shrink(),
                            ),
                          ),
                          const Spacer(),
                          Text(
                            '-${_format(duration - Duration(seconds: positionSeconds.round()))}',
                            style: const TextStyle(
                              color: Color(0xB3FFFFFF),
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Spacer(),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        IconButton(
                          onPressed: () => player.previous(),
                          iconSize: 34,
                          color: Colors.white,
                          icon: const Icon(Icons.skip_previous_rounded),
                        ),
                        player.isLoading
                            ? const SizedBox(
                                width: 34,
                                height: 34,
                                child: Center(
                                  child: Icon(
                                    Icons.play_arrow_rounded,
                                    size: 30,
                                    color: Colors.white,
                                  ),
                                ),
                              )
                            : IconButton(
                                onPressed: () => player.toggle(),
                                iconSize: 56,
                                color: Colors.white,
                                icon: Icon(
                                  player.isPlaying
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                ),
                              ),
                        IconButton(
                          onPressed: () => player.next(),
                          iconSize: 34,
                          color: Colors.white,
                          icon: const Icon(Icons.skip_next_rounded),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // 浮光皮肤（全屏封面 + 歌词浮层，极简控制）
  // ------------------------------------------------------------------
  Widget _buildGlow(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
  ) {
    final lyricScale = context.watch<SettingsStore>().lyricScale;
    final all = _viewLines(_lyrics);
    final index = _lyricIndex(all, player.position);
    final start = index <= 0 ? 0 : index - 1;
    final visible = all.skip(start).take(9).toList();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: AnimatedSwitcher(
          duration: const Duration(milliseconds: 320),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) {
            final begin = Offset(_swipeDir >= 0 ? 0.08 : -0.08, 0);
            return FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: begin,
                  end: Offset.zero,
                ).animate(animation),
                child: child,
              ),
            );
          },
          child: KeyedSubtree(
            key: ValueKey<String>(track.uid),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (track.cover != null && track.cover!.isNotEmpty)
                  AutoImage(
                    imageUrl: track.cover!,
                    httpHeaders: imageHeaders(track.cover!),
                    fit: BoxFit.cover,
                    // 整屏背景，上面还压着渐变遮罩：360px 足够，省解码内存。
                    memCacheWidth: 360,
                    errorWidget: (_, __, ___) => const SizedBox.expand(),
                  ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        _accent.withValues(alpha: 0.18),
                        _accent.withValues(alpha: 0.72),
                        _accent.withValues(alpha: 0.94),
                        const Color(0xFF000000),
                      ],
                      stops: const [0.0, 0.36, 0.66, 1.0],
                    ),
                  ),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(26, 12, 26, 10),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => player.toggle(),
                      onDoubleTap: () => _openLyrics(context),
                      onLongPress: () => _showMore(context, track),
                      onHorizontalDragStart: (_) => _swipeCtrl.stop(),
                      onHorizontalDragUpdate: (d) {
                        _swipe.value = (_swipe.value + d.delta.dx * 0.75).clamp(
                          -150.0,
                          150.0,
                        );
                      },
                      onHorizontalDragEnd: (d) {
                        final v = d.primaryVelocity ?? 0;
                        final dx = _swipe.value;
                        _swipeBack();
                        // 左右滑切歌：右滑 → 下一首；左滑 → 上一首
                        if (v > 260 || dx > 80) {
                          _swipeDir = 1;
                          player.next();
                        } else if (v < -260 || dx < -80) {
                          _swipeDir = -1;
                          player.previous();
                        }
                      },
                      child: AnimatedBuilder(
                        animation: _swipe,
                        builder: (context, child) => Transform.translate(
                          offset: Offset(_swipe.value, 0),
                          child: Opacity(
                            opacity: (1 - _swipe.value.abs() / 400).clamp(
                              0.5,
                              1.0,
                            ),
                            child: child,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Spacer(flex: 5),
                            Row(
                              children: [
                                Expanded(
                                  child: songTitleWithFallbackBadge(
                                    context,
                                    text: track.title,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 20,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                _glowIconButton(
                                  icon: player.isPlaying && !player.isLoading
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  onTap: player.toggle,
                                ),
                                const SizedBox(width: 2),
                                _glowIconButton(
                                  icon: Icons.queue_music_rounded,
                                  onTap: () => Navigator.of(
                                    context,
                                  ).push(queueRoute<void>(deepTheme: true)),
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    track.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xB3FFFFFF),
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                const Icon(
                                  Icons.favorite_border_rounded,
                                  size: 14,
                                  color: Color(0xB3FFFFFF),
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    track.album,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0x88FFFFFF),
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 22),
                            Expanded(
                              flex: 14,
                              child: ListView.builder(
                                physics: const NeverScrollableScrollPhysics(),
                                padding: EdgeInsets.zero,
                                itemCount: visible.length,
                                itemBuilder: (context, i) {
                                  final active = start + i == index;
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 10),
                                    child: Text(
                                      visible[i].text,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: active
                                            ? Colors.white
                                            : Colors.white.withValues(
                                                alpha: 0.30,
                                              ),
                                        fontSize:
                                            (active ? 19 : 17) * lyricScale,
                                        height: 1.35,
                                        fontWeight: active
                                            ? FontWeight.w600
                                            : FontWeight.w400,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                            const SizedBox(height: 6),
                            Center(child: _glowProgress(context, player)),
                            const SizedBox(height: 10),
                          ],
                        ),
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

  /// 浮光里的小圆钮（暂停 / 播放列表）。
  Widget _glowIconButton({
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.14),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 18, color: Colors.white),
      ),
    );
  }

  /// 浮光进度条：默认短条（88），点一下展开整行，可拖动调进度。
  Widget _glowProgress(BuildContext context, PlayerService player) {
    final total = player.duration.inMilliseconds.toDouble();
    final raw = _glowSeek ?? player.position.inMilliseconds.toDouble();
    final value = total <= 0 ? 0.0 : raw.clamp(0.0, total);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (!_glowBarOpen) setState(() => _glowBarOpen = true);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
        width: _glowBarOpen ? MediaQuery.sizeOf(context).width - 52 : 88,
        height: 30,
        alignment: Alignment.center,
        child: SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 2.4,
            activeTrackColor: Colors.white,
            inactiveTrackColor: Colors.white.withValues(alpha: 0.26),
            thumbColor: Colors.white,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            overlayColor: Colors.white.withValues(alpha: 0.14),
            trackShape: const RoundedRectSliderTrackShape(),
          ),
          child: Slider(
            value: value,
            min: 0,
            max: total <= 0 ? 1 : total,
            onChanged: total <= 0 ? null : (v) => setState(() => _glowSeek = v),
            onChangeEnd: total <= 0
                ? null
                : (v) async {
                    await player.seek(Duration(milliseconds: v.round()));
                    if (mounted) setState(() => _glowSeek = null);
                  },
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // 流光皮肤（浅色：模糊封面 + 白色蒙层 + 歌词预览）
  // ------------------------------------------------------------------
  Widget _buildFlow(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
  ) {
    const ink = Color(0xFF1C1C1E);
    const sub = Color(0xFF8A8A8E);
    final lyricScale = context.watch<SettingsStore>().lyricScale;
    final duration = player.duration.inMilliseconds > 0
        ? player.duration
        : (track.duration ?? Duration.zero);
    final maxSeconds = duration.inSeconds <= 0
        ? 1.0
        : duration.inSeconds.toDouble();
    final positionSeconds =
        (_dragSeconds ?? player.position.inSeconds.toDouble())
            .clamp(0.0, maxSeconds)
            .toDouble();

    final all = _viewLines(_lyrics);
    final index = _lyricIndex(all, player.position);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: Colors.white,
        body: Stack(
          fit: StackFit.expand,
          children: [
            _background(track.cover),
            // 流光：跟着音乐律动的彩带（与锁屏同一套参数）
            const Positioned.fill(
              child: AuroraFlow(dark: false, intensity: 0.95),
            ),
            Container(color: Colors.white.withValues(alpha: 0.74)),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 6),
                        songTitleWithFallbackBadge(
                          context,
                          text: track.title,
                          style: const TextStyle(
                            color: ink,
                            fontSize: 28,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          track.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: sub, fontSize: 15),
                        ),
                        const SizedBox(height: 14),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Transform.translate(
                            offset: const Offset(-2, 0),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: GestureDetector(
                                onTap: () => _openLyrics(context),
                                child: TrackCover(
                                  url: track.cover,
                                  // 宽度取 屏宽-44：左边距 22（对齐歌词），
                                  // 右边距也是 22，左右严格相等。
                                  // 注意 constraints.maxWidth 已被外层
                                  // 24px 内边距扣减，等于屏宽-48，
                                  // 因此这里要用屏幕宽度而不是 maxWidth
                                  size: math.min(
                                    MediaQuery.of(context).size.width - 44,
                                    constraints.maxHeight * 0.52,
                                  ),
                                  radius: 10,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Expanded(
                          child: all.isEmpty
                              ? Center(
                                  child: Text(
                                    _lyrics == null ? '' : '暂无歌词',
                                    style: const TextStyle(
                                      color: sub,
                                      fontSize: 14,
                                    ),
                                  ),
                                )
                              : Align(
                                  alignment: Alignment.centerLeft,
                                  child: Transform.translate(
                                    offset: const Offset(-2, 0),
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: List.generate(5, (slot) {
                                          final base = index < 0 ? 0 : index;
                                          final lineIndex = base - 2 + slot;
                                          final active = lineIndex == base;
                                          final valid =
                                              lineIndex >= 0 &&
                                              lineIndex < all.length;
                                          return SizedBox(
                                            height: 46.0 * lyricScale,
                                            child: Align(
                                              alignment: Alignment.centerLeft,
                                              child: Text(
                                                valid
                                                    ? all[lineIndex].text
                                                    : '',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: active ? ink : sub,
                                                  fontSize:
                                                      (active ? 21 : 17) *
                                                      lyricScale,
                                                  fontWeight: active
                                                      ? FontWeight.w700
                                                      : FontWeight.w400,
                                                  height: 1.2,
                                                ),
                                              ),
                                            ),
                                          );
                                        }),
                                      ),
                                    ),
                                  ),
                                ),
                        ),
                        SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            activeTrackColor: ink,
                            inactiveTrackColor: const Color(0x33000000),
                            thumbColor: ink,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 5,
                            ),
                            overlayShape: SliderComponentShape.noOverlay,
                          ),
                          child: Slider(
                            min: 0,
                            max: maxSeconds,
                            value: positionSeconds,
                            onChanged: (value) =>
                                setState(() => _dragSeconds = value),
                            onChangeEnd: (value) {
                              player.seek(Duration(seconds: value.round()));
                              setState(() => _dragSeconds = null);
                            },
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Row(
                            children: [
                              Text(
                                _format(
                                  Duration(seconds: positionSeconds.round()),
                                ),
                                style: const TextStyle(
                                  color: sub,
                                  fontSize: 11.5,
                                ),
                              ),
                              const Spacer(),
                              Text(
                                _format(duration),
                                style: const TextStyle(
                                  color: sub,
                                  fontSize: 11.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              onPressed: () => player.previous(),
                              iconSize: 34,
                              color: ink,
                              icon: const Icon(Icons.skip_previous_rounded),
                            ),
                            const SizedBox(width: 24),
                            player.isLoading
                                ? Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    child: SizedBox(
                                      width: 32,
                                      height: 32,
                                      child: Center(
                                        child: Icon(
                                          Icons.play_arrow_rounded,
                                          size: 28,
                                          color: ink,
                                        ),
                                      ),
                                    ),
                                  )
                                : IconButton(
                                    onPressed: () => player.toggle(),
                                    iconSize: 52,
                                    color: ink,
                                    icon: Icon(
                                      player.isPlaying
                                          ? Icons.pause_rounded
                                          : Icons.play_arrow_rounded,
                                    ),
                                  ),
                            const SizedBox(width: 24),
                            IconButton(
                              onPressed: () => player.next(),
                              iconSize: 34,
                              color: ink,
                              icon: const Icon(Icons.skip_next_rounded),
                            ),
                          ],
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            IconButton(
                              onPressed: player.toggleShuffle,
                              iconSize: 21,
                              color: player.shuffle
                                  ? const Color(0xFF3482FF)
                                  : ink,
                              icon: const Icon(Icons.shuffle_rounded),
                            ),
                            IconButton(
                              onPressed: () => _showSleepSheet(context),
                              iconSize: 21,
                              color: player.sleepAt != null
                                  ? const Color(0xFF3482FF)
                                  : ink,
                              icon: const Icon(Icons.timer_outlined),
                            ),
                            IconButton(
                              onPressed: () => _openQueue(context),
                              iconSize: 21,
                              color: ink,
                              icon: const Icon(Icons.queue_music_rounded),
                            ),
                            IconButton(
                              onPressed: () => _showMore(context, track),
                              iconSize: 21,
                              color: ink,
                              icon: const Icon(Icons.more_horiz_rounded),
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _background(String? cover, {bool apple = false}) {
    // 全屏取色（Apple Music 同款思路）：
    //   以封面主色为基准，做一整屏的竖向渐变 —— 顶部略亮、中部本色、
    //   底部压暗到近黑，保证歌词/控件无论是浅封面色还是深封面色都可读。
    //   封面的模糊图只留 22% 透明度做纹理，不再整屏糊一层（那样取色等于白做）。
    // Apple 皮肤：封面只铺**上屏**，不再覆盖整屏。
    //   满宽贴边（左 0 / 右 0 / 顶 0），无框、无留白、无圆角、无模糊底衬，
    //   也没有第二层色块——封面底部用 ShaderMask 直接渐隐到深色底，
    //   过渡是"图像变淡"而不是"色块拼接"，看不出分界线。
    //   整体取景按 95% 比例（高度 = 屏高 × 0.95 × 0.6），比上一版 90% 更满一点。
    if (apple) {
      return RepaintBoundary(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final coverHeight = constraints.maxHeight * 0.95 * 0.6;
            // 下半屏（播放框那一整块）用封面主色铺底：
            // 封面底部是渐隐透明的，露出来的正好是同色系底色，
            // 所以整块看起来是"封面颜色延伸下来"，而不是贴了一块色板。
            final panelTop = Color.lerp(
              _accent,
              const Color(0xFF0B0B0D),
              0.46,
            )!;
            final panelMid = Color.lerp(
              _accent,
              const Color(0xFF0B0B0D),
              0.58,
            )!;
            final panelBottom = Color.lerp(
              _accent,
              const Color(0xFF0B0B0D),
              0.72,
            )!;
            return Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [panelTop, panelMid, panelMid, panelBottom],
                      stops: const [0.0, 0.55, 0.74, 1.0],
                    ),
                  ),
                ),
                if (cover != null && cover.isNotEmpty)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    height: coverHeight,
                    child: ShaderMask(
                      blendMode: BlendMode.dstIn,
                      shaderCallback: (rect) => const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.white,
                          Colors.white,
                          Colors.transparent,
                        ],
                        stops: [0.0, 0.78, 1.0],
                      ).createShader(rect),
                      child: AutoImage(
                        imageUrl: cover,
                        httpHeaders: imageHeaders(cover),
                        fit: BoxFit.cover,
                        alignment: Alignment.topCenter,
                        memCacheWidth: 480,
                        errorWidget: (_, __, ___) => const SizedBox.expand(),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      );
    }

    final base = _accent;
    final top = Color.lerp(base, Colors.white, 0.14)!;
    final mid = base;
    final deep = Color.lerp(base, Colors.black, 0.62)!;
    // 注意：渐变层与「模糊封面」必须是兄弟节点，不能把模糊图塞进
    // AnimatedContainer 里。以前整个 Stack 都挂在 AnimatedContainer 下，
    // 380ms 的取色过渡每帧都要重跑一次全屏高斯模糊（sigma 28），
    // 页面一进场就是肉眼可见的掉帧。现在模糊图独立 RepaintBoundary，
    // 只在切歌换封面时栅格化一次。
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 380),
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [top, mid, deep, const Color(0xFF07070A)],
                stops: const [0, 0.34, 0.76, 1],
              ),
            ),
          ),
          if (cover != null && cover.isNotEmpty)
            RepaintBoundary(
              child: Opacity(
                opacity: 0.22,
                child: ImageFiltered(
                  // sigma 从 28 降到 16：22% 透明度下几乎看不出差别，
                  // 但栅格化耗时直接砍掉一半以上。
                  imageFilter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                  child: AutoImage(
                    imageUrl: cover,
                    httpHeaders: imageHeaders(cover),
                    fit: BoxFit.cover,
                    // 铺满全屏还要再糊一次，没必要解原图
                    memCacheWidth: 480,
                    errorWidget: (_, __, ___) => const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          // 上下压暗，保证顶部状态栏与底部控制区的对比度
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x33000000),
                  Color(0x00000000),
                  Color(0x00000000),
                  Color(0x66000000),
                ],
                stops: [0, 0.22, 0.72, 1],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _progress(
    PlayerService player,
    double positionSeconds,
    double maxSeconds,
  ) {
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 3,
        activeTrackColor: Colors.white.withValues(alpha: 0.9),
        inactiveTrackColor: Colors.white.withValues(alpha: 0.22),
        thumbColor: Colors.white,
        overlayColor: Colors.white.withValues(alpha: 0.12),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
      ),
      child: Slider(
        value: positionSeconds,
        max: maxSeconds,
        onChanged: (value) => setState(() => _dragSeconds = value),
        onChangeEnd: (value) {
          player.seek(Duration(seconds: value.round()));
          setState(() => _dragSeconds = null);
        },
      ),
    );
  }

  TextStyle get _timeStyle => TextStyle(
    color: Colors.white.withValues(alpha: 0.5),
    fontSize: 12,
    fontFeatures: const [ui.FontFeature.tabularFigures()],
  );

  Future<void> _loadAccent(String? url) async {
    final color = await CoverPalette.of(url);
    if (!mounted || _accentSource != url) return;
    setState(() => _accent = color);
  }

  String _format(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  void _toast(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  // ---------------- 光波（横屏专属皮肤） ----------------

  /// 退出光波横屏（回播放页）：换回进横屏前那套竖屏皮肤，
  /// 方向由 [_syncSkinOrientation] 自动放开，页面本身仍留在播放页。
  /// 三个入口共用：左上角圆形按钮、左边缘右滑、系统返回键 / 侧滑返回。
  void _exitWaveLandscape() {
    final player = context.read<PlayerService>();
    if (!player.landscapeOn) return;
    // 只关横屏开关，不动皮肤：退回来就是用户自己的「当前播放皮肤」，
    // 未激活的用户 _skin 恒为流光，自然退回流光。
    player.setLandscapeMode(null);
    _toast(context, '已退出横屏');
  }

  Widget _buildWaveLandscape(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
  ) {
    final library = context.watch<LibraryStore>();
    final lyricScale = context.watch<SettingsStore>().lyricScale;
    final lines = _viewLines(_lyrics);
    final index = _lyricIndex(lines, player.position);
    final duration = player.duration.inMilliseconds > 0
        ? player.duration
        : (track.duration ?? Duration.zero);
    final maxSeconds = duration.inSeconds <= 0
        ? 1.0
        : duration.inSeconds.toDouble();
    final positionSeconds =
        (_dragSeconds ?? player.position.inSeconds.toDouble())
            .clamp(0.0, maxSeconds)
            .toDouble();
    final progress = (positionSeconds / maxSeconds).clamp(0.0, 1.0);
    final playing = player.isPlaying;
    final favorite = library.isFavorite(track);

    // 系统返回键也走「退出横屏」：先回播放页，别一下把播放页关掉。
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exitWaveLandscape();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              // 整屏取色 + 同心光波 + 居中歌词
              WaveLyricStage(
                accent: _accent,
                lines: lines,
                index: index,
                lyricScale: lyricScale,
                playing: playing && !_settling,
              ),
              // 左边缘右滑返回：横屏没有系统侧滑手势，这里补一条自己的。
              // 只吃左边缘 26px 内的水平拖动，不挡歌词点击。
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 26,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragStart: (_) => _waveSwipeDx = 0,
                  onHorizontalDragUpdate: (d) {
                    if (d.delta.dx > 0) _waveSwipeDx += d.delta.dx;
                  },
                  onHorizontalDragEnd: (_) {
                    if (_waveSwipeDx > 42) _exitWaveLandscape();
                    _waveSwipeDx = 0;
                  },
                ),
              ),
              // 返回手势的可视入口：点一下也能回播放页
              Positioned(
                top: 6,
                left: 8,
                child: SafeArea(
                  child: Material(
                    color: Colors.white.withValues(alpha: 0.08),
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: _exitWaveLandscape,
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 22,
                          color: Colors.white.withValues(alpha: 0.82),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              // 底部极细进度线
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: SizedBox(
                  height: 2.5,
                  child: Stack(
                    children: [
                      Container(color: Colors.white.withValues(alpha: 0.12)),
                      FractionallySizedBox(
                        widthFactor: progress,
                        child: Container(
                          color: Colors.white.withValues(alpha: 0.85),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 10),
                  child: Column(
                    children: [
                      const Spacer(),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: TrackCover(
                              url: track.cover,
                              size: 48,
                              radius: 10,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                songTitleWithFallbackBadge(
                                  context,
                                  text: track.title,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  track.artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.72),
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            onPressed: () => player.previous(),
                            iconSize: 26,
                            icon: const Icon(
                              Icons.skip_previous_rounded,
                              color: Colors.white70,
                            ),
                          ),
                          GestureDetector(
                            onTap: () => player.toggle(),
                            behavior: HitTestBehavior.opaque,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: Icon(
                                playing && !player.isLoading
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: 40,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () => player.next(),
                            iconSize: 26,
                            icon: const Icon(
                              Icons.skip_next_rounded,
                              color: Colors.white70,
                            ),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            onPressed: () => _toggleFav(track),
                            iconSize: 22,
                            icon: Icon(
                              favorite
                                  ? Icons.favorite_rounded
                                  : Icons.favorite_border_rounded,
                              color: favorite
                                  ? const Color(0xFFFF4D6D)
                                  : Colors.white70,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 竖屏时的光波提示：该皮肤只在横屏下渲染。
  Widget _buildWaveLocked(BuildContext context, PlayerService player) {
    return Scaffold(
      backgroundColor: const Color(0xFF08090C),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 竖屏提示页只铺静态取色，不跑光波动画（切屏瞬间更顺滑）
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[
                  Color.lerp(_accent, Colors.white, 0.55)!,
                  _accent,
                  Color.lerp(_accent, Colors.black, 0.34)!,
                ],
              ),
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8, top: 4),
                    child: IconButton(
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: const Icon(
                        Icons.keyboard_arrow_down_rounded,
                        color: Colors.white70,
                        size: 28,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 74,
                          height: 74,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.white.withValues(alpha: 0.06),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.10),
                            ),
                          ),
                          child: const Icon(
                            Icons.screen_rotation_rounded,
                            color: Colors.white70,
                            size: 34,
                          ),
                        ),
                        const SizedBox(height: 18),
                        const Text(
                          '光波',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '横屏专属皮肤，把手机横过来即可体验光波歌词',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.55),
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 22),
                        OutlinedButton(
                          onPressed: () => _showSkinSheet(context),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.24),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(22),
                            ),
                          ),
                          child: const Text('换个皮肤'),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------- 横屏（经典 / Apple / 流光共用） ----------------
  // ────────────────────────────────────────────────────────────────
  // Pad / 横屏播放页：左侧大封面 + 右侧滚动词（对齐 Apple Music iPad）
  //
  // 左边：封面 → 曲目 / 收藏 / 更多（三个点）→ 进度（中间音质可点切换）→
  //       随机 / 上一首 / 播放 / 下一首 / 循环 → 音量；底部 队列 / 皮肤 / 加入歌单
  // 右边：当前行白色大字、其余行按距离渐隐，点击任意行跳转播放位置
  // ────────────────────────────────────────────────────────────────
  // ══════════════════════════════════════════════════════════════════
  // 平板 / 横屏播放页：三套皮肤 = 三套版式，切换皮肤会真正重排页面
  //   apple   : 左方封面 / 右滚动词（对齐 iPad 版式，封面右沿对齐三个点）
  //   classic : 左封面 + 封面下两行歌词预览 / 右侧玻璃控制卡
  //   flow    : 顶部小封面 + 居中大歌词 + 底部毛玻璃控制条
  // ══════════════════════════════════════════════════════════════════

  static double _fit(double v, double lo, double hi) =>
      hi <= lo ? lo : v.clamp(lo, hi);

  double _padPos(PlayerService player) {
    final maxS = _padMax(player);
    return (_dragSeconds ?? player.position.inSeconds.toDouble())
        .clamp(0.0, maxS)
        .toDouble();
  }

  double _padMax(PlayerService player) {
    final d = player.duration.inMilliseconds > 0
        ? player.duration
        : (player.current?.duration ?? Duration.zero);
    return d.inSeconds <= 0 ? 1.0 : d.inSeconds.toDouble();
  }

  /// 剩余时长用「总时长 - 已拖到」，避免拖动时数字乱跳
  Duration _padRemain(PlayerService player) {
    final maxS = _padMax(player);
    final pos = _padPos(player);
    return Duration(seconds: (maxS - pos).round());
  }

  Widget _padSongLine(
    MusicTrack track,
    Color fg, {
    required double titleSize,
    required double subSize,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        songTitleWithFallbackBadge(
          context,
          text: track.title,
          style: TextStyle(
            color: fg,
            fontSize: titleSize,
            height: 1.2,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          track.artist.isEmpty ? '未知艺术家' : track.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: fg.withValues(alpha: 0.52),
            fontSize: subSize,
            height: 1.2,
          ),
        ),
      ],
    );
  }

  Widget _padStarDots(
    BuildContext context,
    MusicTrack track,
    LibraryStore library,
    Color fg, {
    double size = 24,
  }) {
    final favorite = library.isFavorite(track);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _padBareIcon(
          favorite ? Icons.star_rounded : Icons.star_border_rounded,
          () async {
            await library.toggleFavorite(track);
            if (mounted) setState(() {});
          },
          active: favorite,
          fg: fg,
          size: size,
        ),
        _padBareIcon(
          Icons.more_vert_rounded,
          () => _showMore(context, track, showSkin: false),
          fg: fg,
          size: size,
        ),
      ],
    );
  }

  /// 音质胶囊：点一下切 320k / 无损 / Hi-Res
  Widget _padQualityChip(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
    Color fg,
  ) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => showQualitySheet(context, track, accent: fg),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: fg.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 同手机播放页：音质标签不再带平台图标，保持纯文字。
            QualityChipText(
              track: track,
              quality: player.effectiveQuality,
              source: player.effectiveSource,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: fg.withValues(alpha: 0.78),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _padProgress(
    PlayerService player,
    Color fg, {
    required double width,
    required double trackHeight,
  }) {
    final maxS = _padMax(player);
    return SizedBox(
      width: width,
      child: SliderTheme(
        data: SliderThemeData(
          trackHeight: trackHeight,
          activeTrackColor: fg.withValues(alpha: 0.92),
          inactiveTrackColor: fg.withValues(alpha: 0.20),
          thumbColor: fg,
          overlayColor: fg.withValues(alpha: 0.08),
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 4),
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
          trackShape: const RoundedRectSliderTrackShape(),
        ),
        child: Slider(
          value: _padPos(player).clamp(0.0, maxS),
          max: maxS,
          onChanged: (v) => setState(() => _dragSeconds = v),
          onChangeEnd: (v) {
            player.seek(Duration(milliseconds: (v * 1000).round()));
            setState(() => _dragSeconds = null);
          },
        ),
      ),
    );
  }

  /// 随机 / 上一首 / 播放 / 下一首 / 循环
  Widget _padControlRow(
    PlayerService player,
    Color fg, {
    required double width,
    required double iconSize,
    required double playSize,
  }) {
    return SizedBox(
      width: width,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _padBareIcon(
            Icons.shuffle_rounded,
            () {
              player.toggleShuffle();
              setState(() {});
            },
            active: player.shuffle,
            fg: fg,
            size: iconSize,
          ),
          _padBareIcon(
            Icons.skip_previous_rounded,
            () => player.previous(),
            fg: fg,
            size: iconSize * 1.6,
          ),
          // 实心白色圆形播放键（对齐参考图）
          SizedBox(
            width: playSize,
            height: playSize,
            child: player.isLoading
                ? Center(
                    child: Icon(Icons.play_arrow_rounded, size: 26, color: fg),
                  )
                : Material(
                    color: fg.withValues(alpha: 0.94),
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => player.toggle(),
                      child: Icon(
                        player.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        size: playSize * 0.62,
                        color: const Color(0xFF141416),
                      ),
                    ),
                  ),
          ),
          _padBareIcon(
            Icons.skip_next_rounded,
            () => player.next(),
            fg: fg,
            size: iconSize * 1.6,
          ),
          _padBareIcon(
            player.repeat ? Icons.repeat_one_rounded : Icons.repeat_rounded,
            () {
              player.toggleRepeat();
              setState(() {});
            },
            active: player.repeat,
            fg: fg,
            size: iconSize,
          ),
        ],
      ),
    );
  }

  Widget _padTimeText(Color fg, {required bool left, required Duration value}) {
    return Text(
      left ? _format(value) : '-${_format(value)}',
      style: TextStyle(
        color: fg.withValues(alpha: 0.55),
        fontSize: 11.5,
        fontFeatures: const [ui.FontFeature.tabularFigures()],
      ),
    );
  }

  // ─────────────────────────── 平板横屏版式 ───────────────────────────
  //
  // 参考图：左侧方封面 + 信息区（封面右沿与「三个点」对齐、整列不溢出），
  // 右侧歌词铺满整列（当前行放大、其余行景深模糊）。横屏所有皮肤统一走这一版式。

  // ─────────────────────────── 澄光 ───────────────────────────
  //
  // 参考图：左上暖橙 → 右下深蓝的柔光渐变；左侧方封面 + 细进度条，
  // 右侧「歌名 - 歌手」大字 + 从最上面起跳的歌词，底部时间与上一首 / 播放 / 下一首。
  // 手机竖屏、平板 / 车机 / TV 横屏共用同一套配色，只是排版不同。

  /// 澄光背景：由封面主色推出的「暖端 → 中间 → 冷端」斜向渐变，
  /// 叠两块同色系的柔光，再压一层很淡的暗角，保证白字在任何封面上都读得清。
  Widget _clearBackdrop(String? cover) {
    final ramp = CoverPalette.clearRamp(_accent);
    final warm = ramp[0];
    final mid = ramp[1];
    final cool = ramp[2];
    final warmGlow = Color.lerp(warm, Colors.white, 0.42)!;
    final coolGlow = Color.lerp(cool, Colors.white, 0.34)!;
    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [warm, mid, cool],
              stops: const [0, 0.36, 1],
            ),
          ),
        ),
        // 右半屏压一层更实的冷色，避免中间过渡发灰发紫
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [
                cool.withValues(alpha: 0),
                cool.withValues(alpha: 0),
                cool.withValues(alpha: 0.62),
              ],
              stops: const [0, 0.34, 1],
            ),
          ),
        ),
        // 左上暖光
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(-0.92, -1.0),
              radius: 1.15,
              colors: [warmGlow.withValues(alpha: 0.40), Colors.transparent],
            ),
          ),
        ),
        // 右下冷光
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(1.0, 1.0),
              radius: 1.20,
              colors: [coolGlow.withValues(alpha: 0.24), Colors.transparent],
            ),
          ),
        ),
        // 封面主色很淡的一层，让中间过渡带上这张专辑的颜色
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(0.1, 0.15),
              radius: 1.3,
              colors: [_accent.withValues(alpha: 0.14), Colors.transparent],
            ),
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.black.withValues(alpha: 0.06),
                Colors.transparent,
                Colors.black.withValues(alpha: 0.12),
              ],
              stops: const [0, 0.55, 1],
            ),
          ),
        ),
      ],
    );
  }

  /// 澄光（手机横屏）：左边方封面，封面正下方一条会发光的进度条；
  /// 右边「歌名 - 歌手」大字、整列歌词，右下角时间 + 上一首 / 播放 / 下一首。
  Widget _buildPhoneClear(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
    LibraryStore library,
  ) {
    _maybeLoadLyrics(track);
    final size = MediaQuery.sizeOf(context);
    const fg = Colors.white;
    final lyrics = _lyrics;
    final lines = _viewLines(lyrics);
    final index = _lyricIndex(lines, player.position);
    final rowH = (size.height * 0.088).clamp(28.0, 40.0);
    _padScrollTo(index, row: rowH);

    final edgeX = (size.width * 0.055).clamp(16.0, 46.0);
    final edgeY = (size.height * 0.048).clamp(8.0, 24.0);
    final leftW = (size.width * 0.405).clamp(140.0, 520.0);
    final gap = (size.width * 0.045).clamp(14.0, 54.0);
    final barH = (size.height * 0.115).clamp(40.0, 56.0);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: CoverPalette.clearRamp(_accent)[2],
        body: Stack(
          fit: StackFit.expand,
          children: [
            _clearBackdrop(track.cover),
            SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(edgeX, edgeY, edgeX, edgeY * 0.7),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: leftW,
                      child: Column(
                        children: [
                          Expanded(
                            child: LayoutBuilder(
                              builder: (context, cons) {
                                final side = math.min(leftW, cons.maxHeight);
                                return Align(
                                  alignment: Alignment.topCenter,
                                  child: SizedBox(
                                    width: side,
                                    height: side,
                                    child: GestureDetector(
                                      onTap: () => _openLyrics(context),
                                      child: Hero(
                                        tag: 'player-cover',
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(
                                            14,
                                          ),
                                          child: TrackCover(
                                            url: track.cover,
                                            size: (side * 1.4).clamp(
                                              320.0,
                                              1200.0,
                                            ),
                                            radius: 14,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                          SizedBox(height: barH * 0.18),
                          SizedBox(
                            height: barH,
                            child: Align(
                              alignment: Alignment.center,
                              child: _clearGlowBar(
                                player,
                                fg,
                                height: 26,
                                trackH: 2.2,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(width: gap),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: songTitleWithFallbackBadge(
                                    context,
                                    text: track.artist.isEmpty
                                        ? track.title
                                        : '${track.title} - ${track.artist}',
                                    maxLines: 2,
                                    style: TextStyle(
                                      color: fg,
                                      fontSize: (size.height * 0.072).clamp(
                                        21.0,
                                        32.0,
                                      ),
                                      height: 1.2,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.6,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              _padStarDots(
                                context,
                                track,
                                library,
                                fg,
                                size: 18,
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Expanded(
                            child: _clearLyrics(
                              context,
                              player,
                              lines,
                              index,
                              rowH: rowH,
                              fg: fg,
                              compact: true,
                            ),
                          ),
                          SizedBox(
                            height: barH,
                            child: Row(
                              children: [
                                Text(
                                  '${_clearClock(Duration(milliseconds: (_padPos(player) * 1000).round()))}'
                                  '/${_clearClock(Duration(seconds: _padMax(player).round()))}',
                                  style: TextStyle(
                                    color: fg.withValues(alpha: 0.80),
                                    fontSize: (size.height * 0.034).clamp(
                                      12.0,
                                      16.0,
                                    ),
                                    fontWeight: FontWeight.w500,
                                    fontFeatures: const [
                                      ui.FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                const Spacer(),
                                _clearControls(
                                  player,
                                  fg,
                                  compact: size.height < 420,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 澄光炫光进度条：细白线 + 拖尾光晕 + 光点，未播放区是一排渐隐的小点。
  /// 点击跳转、左右拖动实时预览，松手落盘。
  Widget _clearGlowBar(
    PlayerService player,
    Color fg, {
    required double height,
    double trackH = 2.2,
  }) {
    final maxS = math.max(1.0, _padMax(player));
    return LayoutBuilder(
      builder: (context, cons) {
        final w = math.max(1.0, cons.maxWidth);
        double posOf(double dx) => (dx / w).clamp(0.0, 1.0).toDouble() * maxS;
        final ratio = (_padPos(player) / maxS).clamp(0.0, 1.0).toDouble();
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) {
            final v = posOf(d.localPosition.dx);
            player.seek(Duration(milliseconds: (v * 1000).round()));
          },
          onHorizontalDragStart: (d) =>
              setState(() => _dragSeconds = posOf(d.localPosition.dx)),
          onHorizontalDragUpdate: (d) =>
              setState(() => _dragSeconds = posOf(d.localPosition.dx)),
          onHorizontalDragEnd: (d) {
            final v = _dragSeconds ?? _padPos(player);
            player.seek(Duration(milliseconds: (v * 1000).round()));
            setState(() => _dragSeconds = null);
          },
          child: SizedBox(
            height: height,
            width: w,
            child: CustomPaint(
              painter: _GlowBarPainter(ratio: ratio, color: fg, trackH: trackH),
            ),
          ),
        );
      },
    );
  }

  /// 澄光（平板横屏）：左方封面，右侧大字歌名 + 整列歌词，底部一整条控制。
  Widget _buildPadClear(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
    LibraryStore library,
  ) {
    _maybeLoadLyrics(track);
    final size = MediaQuery.sizeOf(context);
    final compact = size.height < 720;
    const fg = Colors.white;
    final lyrics = _lyrics;
    final lines = _viewLines(lyrics);
    final index = _lyricIndex(lines, player.position);
    final rowH = compact ? 42.0 : 50.0;
    _padScrollTo(index, row: rowH);

    final edge = (size.width * 0.036).clamp(18.0, 52.0);
    final gap = (size.width * 0.040).clamp(22.0, 60.0);
    final bottomH = compact ? 64.0 : 78.0;
    final contentH = math.max(160.0, size.height - edge * 2 - bottomH);
    final leftW = _fit(
      math.min(size.width * 0.30, contentH * 0.80),
      132,
      size.width * 0.40,
    );
    final coverSide = math.min(leftW, contentH * 0.88);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: CoverPalette.clearRamp(_accent)[2],
        body: Stack(
          fit: StackFit.expand,
          children: [
            _clearBackdrop(track.cover),
            SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  edge,
                  edge * 0.7,
                  edge,
                  edge * 0.5,
                ),
                child: Column(
                  children: [
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: leftW,
                            child: Column(
                              children: [
                                SizedBox(
                                  width: coverSide,
                                  height: coverSide,
                                  child: GestureDetector(
                                    onTap: () => _openLyrics(context),
                                    child: Hero(
                                      tag: 'player-cover',
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(12),
                                        child: TrackCover(
                                          url: track.cover,
                                          size: (coverSide * 1.4).clamp(
                                            320.0,
                                            1200.0,
                                          ),
                                          radius: 12,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const Spacer(),
                              ],
                            ),
                          ),
                          SizedBox(width: gap),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: songTitleWithFallbackBadge(
                                          context,
                                          text: track.artist.isEmpty
                                              ? track.title
                                              : '${track.title} - ${track.artist}',
                                          maxLines: 2,
                                          style: TextStyle(
                                            color: fg,
                                            fontSize: compact ? 25 : 32,
                                            height: 1.22,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: -0.6,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    _padStarDots(
                                      context,
                                      track,
                                      library,
                                      fg,
                                      size: compact ? 20 : 22,
                                    ),
                                  ],
                                ),
                                SizedBox(height: compact ? 6 : 12),
                                Expanded(
                                  child: _clearLyrics(
                                    context,
                                    player,
                                    lines,
                                    index,
                                    rowH: rowH,
                                    fg: fg,
                                    compact: compact,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(height: compact ? 4 : 10),
                    _clearBottomBar(
                      context,
                      player,
                      fg,
                      width: leftW,
                      compact: compact,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 澄光底部：进度条（宽度与封面一致）+ 「00:01 / 04:13」+ 上一首 / 播放 / 下一首。
  Widget _clearBottomBar(
    BuildContext context,
    PlayerService player,
    Color fg, {
    required double width,
    required bool compact,
  }) {
    final total = Duration(seconds: _padMax(player).round());
    final pos = Duration(milliseconds: (_padPos(player) * 1000).round());
    return SizedBox(
      height: compact ? 56 : 66,
      child: Row(
        children: [
          SizedBox(
            width: width,
            height: 30,
            child: _padProgress(player, fg, width: width, trackHeight: 2.6),
          ),
          SizedBox(width: compact ? 14 : 20),
          Text(
            '${_clearClock(pos)} / ${_clearClock(total)}',
            style: TextStyle(
              color: fg.withValues(alpha: 0.82),
              fontSize: compact ? 13 : 15,
              fontWeight: FontWeight.w500,
              fontFeatures: const [ui.FontFeature.tabularFigures()],
            ),
          ),
          const Spacer(),
          _clearControls(player, fg, compact: compact),
        ],
      ),
    );
  }

  /// 上一首 / 播放 / 下一首：纯白图标，播放键是实心方块里的三角（对齐参考图）。
  Widget _clearControls(
    PlayerService player,
    Color fg, {
    required bool compact,
  }) {
    final side = compact ? 42.0 : 50.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _clearIcon(
          Icons.skip_previous_rounded,
          () => player.previous(),
          fg,
          size: compact ? 30 : 36,
        ),
        SizedBox(width: compact ? 18 : 26),
        SizedBox(
          width: side,
          height: side,
          child: player.isLoading
              ? Center(
                  child: Icon(Icons.play_arrow_rounded, size: 24, color: fg),
                )
              : InkWell(
                  onTap: () => player.toggle(),
                  borderRadius: BorderRadius.circular(10),
                  child: Icon(
                    player.isPlaying
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: side * 0.96,
                    color: fg,
                  ),
                ),
        ),
        SizedBox(width: compact ? 18 : 26),
        _clearIcon(
          Icons.skip_next_rounded,
          () => player.next(),
          fg,
          size: compact ? 30 : 36,
        ),
      ],
    );
  }

  Widget _clearIcon(
    IconData icon,
    VoidCallback onTap,
    Color fg, {
    required double size,
  }) {
    return InkResponse(
      onTap: onTap,
      radius: size,
      child: Icon(icon, size: size, color: fg),
    );
  }

  /// 澄光歌词：从最上面开始，当前行白色加粗，往下逐行变淡（不模糊、不居中）。
  Widget _clearLyrics(
    BuildContext context,
    PlayerService player,
    List<LyricLine> lines,
    int index, {
    required double rowH,
    required Color fg,
    required bool compact,
  }) {
    if (lines.isEmpty) {
      return Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            '暂无歌词',
            style: TextStyle(color: fg.withValues(alpha: 0.5), fontSize: 15),
          ),
        ),
      );
    }
    final base = (MediaQuery.sizeOf(context).width * 0.022).clamp(17.0, 27.0);
    return LayoutBuilder(
      builder: (context, cons) {
        final topPad = (cons.maxHeight * 0.05).clamp(6.0, 26.0);
        final pad = math.max(0.0, cons.maxHeight - rowH - topPad);
        return ShaderMask(
          shaderCallback: (rect) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.black, Colors.black, Colors.transparent],
            stops: [0, 0.80, 1],
          ).createShader(rect),
          blendMode: BlendMode.dstIn,
          child: ListView.builder(
            controller: _padLyricScroll,
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.only(top: topPad, bottom: pad),
            itemCount: lines.length,
            itemBuilder: (context, i) {
              final active = i == index;
              final dist = (i - index).abs();
              final alpha = active
                  ? 1.0
                  : (0.66 - dist * 0.11).clamp(0.20, 0.66);
              return InkWell(
                onTap: () => player.seek(lines[i].time),
                child: SizedBox(
                  height: rowH,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 240),
                        curve: Curves.easeOut,
                        style: TextStyle(
                          fontSize: active ? base : base * 0.86,
                          height: 1.25,
                          fontWeight: active
                              ? FontWeight.w700
                              : FontWeight.w500,
                          letterSpacing: -0.2,
                          color: fg.withValues(alpha: alpha),
                        ),
                        child: Text(
                          lines[i].text.trim().isEmpty
                              ? '· · ·'
                              : lines[i].text,
                          maxLines: 1,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  /// 澄光（竖屏）：方封面居中，下面歌名 / 当前歌词 / 进度 / 三个键。
  Widget _buildClearPortrait(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
    LibraryStore library,
  ) {
    _maybeLoadLyrics(track);
    const fg = Colors.white;
    final lyrics = _lyrics;
    final lines = _viewLines(lyrics);
    final index = _lyricIndex(lines, player.position);
    final current = index >= 0 && index < lines.length
        ? lines[index].text
        : '暂无歌词';

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: CoverPalette.clearRamp(_accent)[2],
        body: Stack(
          fit: StackFit.expand,
          children: [
            _clearBackdrop(track.cover),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 2, 22, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        IconButton(
                          onPressed: () => Navigator.of(context).maybePop(),
                          icon: const Icon(
                            Icons.keyboard_arrow_down_rounded,
                            color: Colors.white,
                            size: 30,
                          ),
                        ),
                        const Spacer(),
                        _padBareIcon(
                          library.isFavorite(track)
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          () async {
                            await library.toggleFavorite(track);
                            if (mounted) setState(() {});
                          },
                          active: library.isFavorite(track),
                          fg: fg,
                          size: 22,
                        ),
                        _padBareIcon(
                          Icons.more_vert_rounded,
                          () => _showMore(context, track),
                          fg: fg,
                          size: 22,
                        ),
                      ],
                    ),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, cons) {
                          final side = math.min(cons.maxWidth, cons.maxHeight);
                          return Center(
                            child: SizedBox(
                              width: side,
                              height: side,
                              child: GestureDetector(
                                onTap: () => _openLyrics(context),
                                child: Hero(
                                  tag: 'player-cover',
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(14),
                                    child: TrackCover(
                                      url: track.cover,
                                      size: (side * 1.4).clamp(320.0, 1200.0),
                                      radius: 14,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 20),
                    songTitleWithFallbackBadge(
                      context,
                      text: track.title,
                      style: const TextStyle(
                        color: fg,
                        fontSize: 22,
                        height: 1.2,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      track.artist.isEmpty ? '未知艺术家' : track.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: fg.withValues(alpha: 0.66),
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      current,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: fg.withValues(alpha: 0.92),
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 26,
                      child: _clearGlowBar(player, fg, height: 26, trackH: 2.4),
                    ),
                    Row(
                      children: [
                        _padTimeText(
                          fg,
                          left: true,
                          value: Duration(
                            milliseconds: (_padPos(player) * 1000).round(),
                          ),
                        ),
                        const Spacer(),
                        _padTimeText(
                          fg,
                          left: false,
                          value: _padRemain(player),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Center(child: _clearControls(player, fg, compact: true)),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 00:01 这种零填充的分钟格式（参考图就是 mm:ss）。
  String _clearClock(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  /// 横屏专属「黑胶」皮肤：居中唱片 + 唱臂，背景由封面自动取色后压成蓝调，
  /// 右侧是整列歌词（当前行加粗，其余行不模糊、只降透明度）。
  Widget _buildPadVinyl(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
    LibraryStore library,
  ) {
    _maybeLoadLyrics(track);
    final size = MediaQuery.sizeOf(context);
    final compact = size.height < 720;
    const fg = Colors.white;
    final lyrics = _lyrics;
    final lines = _viewLines(lyrics);
    final index = _lyricIndex(lines, player.position);
    _padScrollTo(index);

    final edge = (size.width * 0.030).clamp(14.0, 44.0);
    final gap = (size.width * 0.026).clamp(16.0, 42.0);
    final topPad = compact ? 8.0 : 14.0;
    final bottomPad = compact ? 6.0 : 12.0;
    const barH = 36.0;
    // 左列加宽，唱片才有地方做大（原来 0.40 宽、直径还被 0.46 屏高卡住）。
    final leftW = _fit(size.width * 0.45, 320, size.width * 0.50);

    final info = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _padSongLine(
                track,
                fg,
                titleSize: compact ? 17 : 19,
                subSize: 13,
              ),
            ),
            _padStarDots(context, track, library, fg, size: 20),
          ],
        ),
        SizedBox(height: compact ? 6 : 10),
        SizedBox(
          height: 26,
          child: _padProgress(player, fg, width: leftW, trackHeight: 2.2),
        ),
        Row(
          children: [
            _padTimeText(
              fg,
              left: true,
              value: Duration(milliseconds: (_padPos(player) * 1000).round()),
            ),
            Expanded(
              child: Center(child: _padQualityChip(context, player, track, fg)),
            ),
            _padTimeText(fg, left: false, value: _padRemain(player)),
          ],
        ),
        SizedBox(height: compact ? 4 : 8),
        _padControlRow(
          player,
          fg,
          width: leftW,
          iconSize: compact ? 18 : 20,
          playSize: compact ? 46 : 52,
        ),
        const SizedBox(height: 8),
        // 底栏音量条已收掉（左右喇叭 + 滑块那条），这里只留纵向间距。
        const SizedBox(height: 8),
      ],
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF0C2548),
        body: Stack(
          fit: StackFit.expand,
          children: [
            _padVinylBackdrop(track.cover),
            SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(edge, topPad, edge, bottomPad),
                child: Stack(
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          width: leftW,
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: barH),
                            child: LayoutBuilder(
                              builder: (context, cons) {
                                // 唱片直径 = 整列可用高度 - 信息区固定高度；
                                // 极矮的屏幕交给 FittedBox 等比缩小兜底。
                                // 外圈只占列高的 44%，不要撑满整列；
                                // 视觉上的「大」交给里面的封面标签。
                                final disc = math.max(
                                  140.0,
                                  math.min(
                                    math.min(
                                      cons.maxWidth * 0.88,
                                      cons.maxHeight - (compact ? 172 : 196),
                                    ),
                                    cons.maxHeight * 0.48,
                                  ),
                                );
                                // 唱片贴顶、信息区贴底（按钮条上方），
                                // 留白集中在两者之间，左列不再头重脚轻。
                                return SizedBox(
                                  width: leftW,
                                  height: cons.maxHeight,
                                  child: Column(
                                    children: [
                                      const Spacer(flex: 2),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                        ),
                                        child: _vinylDisc(track.cover, disc),
                                      ),
                                      const Spacer(flex: 3),
                                      info,
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                        SizedBox(width: gap),
                        Expanded(
                          child: _padLyricsPanel(
                            context,
                            player,
                            lines,
                            index,
                            fg: fg,
                            compact: compact,
                            vinyl: true,
                          ),
                        ),
                      ],
                    ),
                    // 底部动作条：4 个入口四等分铺满左列，与音量条同宽
                    Positioned(
                      left: 0,
                      bottom: 0,
                      width: leftW,
                      child: _padActionBar(
                        context,
                        track,
                        library,
                        width: leftW,
                        height: barH - 2,
                        fg: fg,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 黑胶背景：封面取色 → 调成品牌蓝 → 左上亮、右下深的渐变，
  /// 再叠一层极淡的封面模糊和顶部柔光，整屏是一块有层次的蓝。
  Widget _padVinylBackdrop(String? cover) {
    final base = Color.lerp(_accent, const Color(0xFF2F6FD0), 0.74)!;
    final top = Color.lerp(base, Colors.white, 0.10)!;
    final bottom = Color.lerp(base, const Color(0xFF06122A), 0.66)!;
    final hasCover = cover != null && cover.isNotEmpty;
    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [top, base, bottom],
              stops: const [0, 0.48, 1],
            ),
          ),
        ),
        // 只留极淡的封面取色光晕，不铺整张封面（方形图会露出硬边）。
        if (hasCover)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.55, 0.65),
                  radius: 1.1,
                  colors: [_accent.withValues(alpha: 0.22), Colors.transparent],
                ),
              ),
            ),
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(-0.1, -0.8),
              radius: 1.25,
              colors: [
                Colors.white.withValues(alpha: 0.10),
                Colors.transparent,
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 黑胶唱片：黑色盘体 + 细密纹路 + 中间方形封面圆裁 + 中心轴孔 + 唱臂。
  /// 盘体整体放进 ClipOval，避免任何一层装饰把圆画成方块。
  Widget _vinylDisc(String? cover, double size) {
    final label = size * 0.58;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.42),
                  blurRadius: size * 0.16,
                  offset: Offset(0, size * 0.04),
                ),
              ],
            ),
          ),
          ClipOval(
            child: SizedBox(
              width: size,
              height: size,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        colors: [Color(0xFF2B2B31), Color(0xFF0B0B0E)],
                        stops: [0.30, 1],
                      ),
                    ),
                    child: SizedBox.expand(),
                  ),
                  for (final f in const [0.985, 0.91, 0.84, 0.77, 0.70, 0.62])
                    Container(
                      width: size * f,
                      height: size * f,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.05),
                          width: 1,
                        ),
                      ),
                    ),
                  // 盘面高光：左上到右下的斜向反光
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          Colors.white.withValues(alpha: 0.10),
                          Colors.transparent,
                          Colors.white.withValues(alpha: 0.03),
                        ],
                        stops: const [0, 0.45, 1],
                      ),
                    ),
                    child: SizedBox.expand(),
                  ),
                  ClipOval(
                    child: SizedBox(
                      width: label,
                      height: label,
                      child: cover != null && cover.isNotEmpty
                          ? TrackCover(url: cover, size: label, radius: 0)
                          : const ColoredBox(color: Color(0xFF1D3B63)),
                    ),
                  ),
                  Container(
                    width: size * 0.028,
                    height: size * 0.028,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: const Color(0xFF06060A),
                      border: Border.all(color: Colors.white24, width: 1),
                    ),
                  ),
                ],
              ),
            ),
          ),
          _vinylTonearm(size),
        ],
      ),
    );
  }

  /// 唱臂：从右上方压下来，顶端是配重盘，末端是唱头。
  Widget _vinylTonearm(double size) {
    return Positioned(
      top: size * 0.015,
      right: size * 0.055,
      child: Transform.rotate(
        angle: -0.40,
        alignment: Alignment.topCenter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: size * 0.085,
              height: size * 0.085,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFFEDEFF3),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.35),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
            ),
            Container(
              width: size * 0.016,
              height: size * 0.30,
              decoration: BoxDecoration(
                color: const Color(0xFFF2F4F8),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Transform.rotate(
              angle: 0.22,
              child: Container(
                width: size * 0.07,
                height: size * 0.05,
                decoration: BoxDecoration(
                  color: const Color(0xFFF2F4F8),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 左列底部动作条：歌词设置 / 歌词页 / 加入歌单 / 播放队列 四等分铺满，
  /// 宽度与音量条一致，左端对齐封面左沿。窄屏自动只留图标。
  Widget _padActionBar(
    BuildContext context,
    MusicTrack track,
    LibraryStore library, {
    required double width,
    required double height,
    required Color fg,
  }) {
    const gap = 10.0;
    final tileW = math.max(34.0, (width - gap * 3) / 4);
    final withLabel = tileW >= 88;

    Widget tile(IconData icon, String label, VoidCallback onTap) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(13),
        child: Container(
          width: tileW,
          height: height,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: withLabel ? 18 : 20,
                color: fg.withValues(alpha: 0.92),
              ),
              if (withLabel) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: fg.withValues(alpha: 0.92),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return SizedBox(
      width: width,
      height: height,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          tile(
            Icons.tune_rounded,
            '歌词设置',
            () => Navigator.of(
              context,
            ).push(appleRoute(const LyricSettingsPage())),
          ),
          tile(
            Icons.lyrics_rounded,
            '歌词',
            // 与其它皮肤统一：封面 Hero 收缩 + 歌词淡入上浮
            () => _openLyrics(context),
          ),
          tile(
            Icons.playlist_add_rounded,
            '歌单',
            () => _addToSheet(context, [track], library),
          ),
          tile(
            Icons.queue_music_rounded,
            '队列',
            () => Navigator.of(context).push(queueRoute<void>(deepTheme: true)),
          ),
        ],
      ),
    );
  }

  Widget _buildPadApple(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
    LibraryStore library,
  ) {
    _maybeLoadLyrics(track);
    final size = MediaQuery.sizeOf(context);
    final compact = size.height < 720;
    const fg = Colors.white;
    final lyrics = _lyrics;
    final lines = _viewLines(lyrics);
    final index = _lyricIndex(lines, player.position);
    _padScrollTo(index);

    final edge = (size.width * 0.030).clamp(14.0, 44.0);
    final gap = (size.width * 0.024).clamp(14.0, 38.0);
    final topPad = compact ? 10.0 : 18.0;
    final bottomPad = compact ? 8.0 : 14.0;
    const barH = 46.0;
    // 左侧整列可用高度（底部要给悬浮按钮条留位置）
    final contentH = size.height - topPad - bottomPad - barH;
    // 列宽 = 封面宽 + 8（三个点图标右侧内边距）；同时必须给下方的
    // 曲名 / 进度 / 控制留够固定高度，否则整列会顶出屏幕。
    // 底栏音量条已收掉，预留高度比原来的 178 / 194 少 32。
    final infoH = compact ? 146.0 : 162.0;
    final leftW = _fit(
      math.min(size.width * 0.43, contentH - infoH),
      150,
      size.width * 0.52,
    );

    final info = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: compact ? 8 : 12),
        Row(
          children: [
            Expanded(
              child: _padSongLine(
                track,
                fg,
                titleSize: compact ? 17 : 19,
                subSize: compact ? 13 : 13.5,
              ),
            ),
            const SizedBox(width: 8),
            _padStarDots(context, track, library, fg),
          ],
        ),
        SizedBox(height: compact ? 2 : 4),
        SizedBox(
          height: 28,
          child: _padProgress(player, fg, width: leftW, trackHeight: 2.5),
        ),
        Row(
          children: [
            _padTimeText(
              fg,
              left: true,
              value: Duration(milliseconds: (_padPos(player) * 1000).round()),
            ),
            Expanded(
              child: Center(child: _padQualityChip(context, player, track, fg)),
            ),
            _padTimeText(fg, left: false, value: _padRemain(player)),
          ],
        ),
        _padControlRow(
          player,
          fg,
          width: leftW,
          iconSize: compact ? 19 : 21,
          playSize: compact ? 48 : 54,
        ),
        // 底栏音量条已收掉（左右喇叭 + 滑块那条），这里只留纵向间距。
        const SizedBox(height: 8),
      ],
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF0A0A0C),
        body: Stack(
          fit: StackFit.expand,
          children: [
            _padAppleBackdrop(track.cover),
            SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(edge, topPad, edge, bottomPad),
                child: Stack(
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          width: leftW,
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: barH),
                            child: _padLeftColumn(
                              context: context,
                              track: track,
                              leftW: leftW,
                              contentH: contentH,
                              compact: compact,
                              info: info,
                            ),
                          ),
                        ),
                        SizedBox(width: gap),
                        Expanded(
                          child: _padLyricsPanel(
                            context,
                            player,
                            lines,
                            index,
                            fg: fg,
                            compact: compact,
                          ),
                        ),
                      ],
                    ),
                    // 底部动作条：4 个入口四等分铺满左列，与音量条同宽
                    Positioned(
                      left: 0,
                      bottom: 0,
                      width: leftW,
                      child: _padActionBar(
                        context,
                        track,
                        library,
                        width: leftW,
                        height: barH - 2,
                        fg: fg,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 左侧整列：方封面 + 信息区。
  ///
  /// 封面只用「整列高度 - 信息区高度」的剩余空间，因此任何尺寸都不会顶破版面；
  /// 屏幕过矮（手机横屏）时整列等比缩放，同样不会溢出。
  Widget _padLeftColumn({
    required BuildContext context,
    required MusicTrack track,
    required double leftW,
    required double contentH,
    required bool compact,
    required Widget info,
  }) {
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Flexible(
          fit: FlexFit.loose,
          child: LayoutBuilder(
            builder: (context, cons) {
              final side = _fit(
                math.min(leftW - 8, cons.maxHeight),
                96,
                leftW - 8,
              );
              return SizedBox(
                width: leftW - 8,
                height: side,
                child: GestureDetector(
                  onTap: () => _openLyrics(context),
                  child: Hero(
                    tag: 'player-cover',
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(5),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.50),
                            blurRadius: 46,
                            spreadRadius: -6,
                            offset: const Offset(0, 22),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(5),
                        child: TrackCover(
                          url: track.cover,
                          size: (side * 1.4).clamp(320.0, 1200.0),
                          radius: 5,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        info,
      ],
    );
    // 信息区固定高度不够时，整列按比例缩小（封面跟着缩），不会溢出到按钮条
    final need = leftW + (compact ? 146.0 : 162.0);
    if (contentH >= need) return column;
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.topLeft,
      child: SizedBox(width: leftW, height: need, child: column),
    );
  }

  Widget _padAppleBackdrop(String? cover) {
    final hasCover = cover != null && cover.isNotEmpty;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (hasCover)
          ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: 82, sigmaY: 82),
            child: FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                width: 560,
                height: 560,
                child: TrackCover(url: cover, size: 560, radius: 0),
              ),
            ),
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Colors.black.withValues(alpha: hasCover ? 0.32 : 0.88),
                Colors.black.withValues(alpha: hasCover ? 0.60 : 0.90),
                Color.lerp(
                  _accent,
                  Colors.black,
                  0.82,
                )!.withValues(alpha: 0.92),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ─────────────────────────── 公共零件 ───────────────────────────

  Widget _padLyricsPanel(
    BuildContext context,
    PlayerService player,
    List<LyricLine> lines,
    int index, {
    required Color fg,
    required bool compact,
    bool vinyl = false,
  }) {
    final empty = Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.lyrics_outlined,
            size: 34,
            color: fg.withValues(alpha: 0.22),
          ),
          const SizedBox(height: 12),
          Text(
            '暂无歌词',
            style: TextStyle(color: fg.withValues(alpha: 0.38), fontSize: 14),
          ),
        ],
      ),
    );

    // 字号跟屏宽走：1080 宽以上接近参考图（当前行 ~41sp），小屏自动收
    final activeSize = (MediaQuery.sizeOf(context).width * 0.032).clamp(
      24.0,
      42.0,
    );

    return LayoutBuilder(
      builder: (context, cons) {
        // 歌词从最上面开始：顶部只留一点呼吸位，当前行贴着顶部往下走；
        // 底部补足空白，保证最后一行也能滚到顶部。
        final topPad = (cons.maxHeight * 0.055).clamp(8.0, 44.0);
        final pad = math.max(0.0, cons.maxHeight - _padLyricRow - topPad);
        final list = ListView.builder(
          controller: _padLyricScroll,
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.only(top: topPad, bottom: pad),
          itemCount: lines.length,
          itemBuilder: (context, i) {
            final active = i == index;
            final dist = (i - index).abs();
            final alpha = active
                ? 1.0
                : vinyl
                ? (0.52 - dist * 0.045).clamp(0.16, 0.52)
                : (0.42 - dist * 0.05).clamp(0.10, 0.42);
            final row = SizedBox(
              height: _padLyricRow,
              child: Align(
                alignment: Alignment.centerLeft,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeOut,
                        style: TextStyle(
                          fontSize: active ? activeSize : activeSize * 0.72,
                          height: 1.30,
                          fontWeight: active
                              ? FontWeight.w800
                              : FontWeight.w500,
                          letterSpacing: active ? -0.6 : -0.2,
                          color: fg.withValues(alpha: alpha),
                        ),
                        child: Text(
                          lines[i].text.trim().isEmpty
                              ? '· · ·'
                              : lines[i].text,
                          maxLines: 1,
                        ),
                      ),
                      if ((lines[i].translation ?? '').isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            lines[i].translation!,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize:
                                  (active ? activeSize : activeSize * 0.72) *
                                  0.52,
                              height: 1.2,
                              fontWeight: FontWeight.w500,
                              letterSpacing: 0,
                              color: fg.withValues(alpha: alpha * 0.68),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
            return InkWell(
              onTap: () => player.seek(lines[i].time),
              child: active || vinyl
                  ? row
                  : ImageFiltered(
                      imageFilter: ui.ImageFilter.blur(
                        sigmaX: 2.0,
                        sigmaY: 2.0,
                      ),
                      child: row,
                    ),
            );
          },
        );

        return Stack(
          children: [
            Positioned.fill(
              child: lines.isEmpty
                  ? empty
                  : ShaderMask(
                      shaderCallback: (rect) => const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Colors.black,
                          Colors.black,
                          Colors.transparent,
                        ],
                        stops: [0, 0.09, 0.90, 1],
                      ).createShader(rect),
                      blendMode: BlendMode.dstIn,
                      child: list,
                    ),
            ),
            if (!vinyl)
              Positioned(
                top: 1,
                left: 2,
                child: Container(
                  width: 34,
                  height: 3,
                  decoration: BoxDecoration(
                    color: fg.withValues(alpha: 0.20),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  static const double _padLyricRow = 58;

  Widget _padBareIcon(
    IconData icon,
    VoidCallback onTap, {
    bool active = false,
    required Color fg,
    double size = 22,
  }) {
    return InkResponse(
      onTap: onTap,
      radius: size + 6,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Icon(
          icon,
          size: size,
          color: fg.withValues(alpha: active ? 1 : 0.62),
        ),
      ),
    );
  }

  /// 歌词滚动到当前行（居中）
  void _padScrollTo(
    int index, {
    bool enabled = true,
    double row = _padLyricRow,
  }) {
    if (!enabled || index < 0) return;
    if (index == _padLyricIndex) return;
    _padLyricIndex = index;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_padLyricScroll.hasClients) return;
      final p = _padLyricScroll.position;
      // 当前行滚到顶部（顶部留白由列表 padding 提供），而不是居中。
      final target = (index * row).clamp(0.0, p.maxScrollExtent);
      _padLyricScroll.animateTo(
        target,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
      );
    });
  }

  // ignore: unused_element
  Widget _buildLandscape(
    BuildContext context,
    PlayerService player,
    MusicTrack track,
    LibraryStore library, {
    required bool light,
    required bool flowStyle,
    bool showFavorite = true,
  }) {
    final duration = player.duration.inMilliseconds > 0
        ? player.duration
        : (track.duration ?? Duration.zero);
    final maxSeconds = duration.inSeconds <= 0
        ? 1.0
        : duration.inSeconds.toDouble();
    final positionSeconds =
        (_dragSeconds ?? player.position.inSeconds.toDouble())
            .clamp(0.0, maxSeconds)
            .toDouble();
    final size = MediaQuery.of(context).size;
    final coverSize = (size.height * 0.68).clamp(140.0, 330.0);
    final playing = player.isPlaying;
    final favorite = library.isFavorite(track);

    // 取色亮度对齐竖屏：以封面主色本身为基准（顶部略亮→本色→底部渐暗），
    // 不再整屏压黑，避免横屏比竖屏明显更暗。
    final bgColors = light
        ? <Color>[
            Color.lerp(_accent, Colors.white, 0.72)!,
            Color.lerp(_accent, Colors.white, 0.84)!,
            Color.lerp(_accent, Colors.white, 0.92)!,
          ]
        : <Color>[
            Color.lerp(_accent, Colors.white, 0.16)!,
            _accent,
            Color.lerp(_accent, Colors.black, 0.44)!,
          ];
    final fg = light ? const Color(0xFF14161C) : Colors.white;
    final sub = light
        ? const Color(0xFF14161C).withValues(alpha: 0.55)
        : Colors.white.withValues(alpha: 0.60);
    final iconColor = light
        ? const Color(0xFF14161C).withValues(alpha: 0.72)
        : Colors.white70;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: light ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: bgColors.last,
        body: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: bgColors,
              stops: const [0.0, 0.55, 1.0],
            ),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(30, 14, 30, 12),
              child: Row(
                children: [
                  // 统一走 TrackCover：它内部区分 http(s) 与本地文件
                  // （file:// 或 /storage/... 绝对路径）。之前这里用
                  // Image.network，本地音乐一进横屏就取不到封面，
                  // 只剩一个音符占位——这就是「竖屏有、横屏没有」的原因。
                  TrackCover(url: track.cover, size: coverSize, radius: 14),
                  const SizedBox(width: 34),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        // 车机没有系统返回手势，给一个明确的收起入口。
                        if (DeviceForm.current == AppForm.car)
                          GestureDetector(
                            onTap: () => Navigator.of(context).maybePop(),
                            behavior: HitTestBehavior.opaque,
                            child: Padding(
                              padding: const EdgeInsets.only(top: 2, bottom: 8),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.keyboard_arrow_down_rounded,
                                    color: fg,
                                    size: 24,
                                  ),
                                  Text(
                                    '收起',
                                    style: TextStyle(
                                      color: sub,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (!flowStyle)
                          Center(
                            child: Container(
                              width: 34,
                              height: 4,
                              decoration: BoxDecoration(
                                color: fg.withValues(alpha: 0.28),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        if (!flowStyle) const SizedBox(height: 14),
                        songTitleWithFallbackBadge(
                          context,
                          text: track.title,
                          style: TextStyle(
                            color: fg,
                            fontSize: 21,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.2,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          track.artist.isEmpty
                              ? track.album
                              : '${track.artist}${track.album.isEmpty ? '' : ' · ${track.album}'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: sub, fontSize: 15),
                        ),
                        const SizedBox(height: 16),
                        SizedBox(
                          height: 20,
                          child: SliderTheme(
                            data: SliderThemeData(
                              trackHeight: 3,
                              activeTrackColor: light
                                  ? const Color(0xFF14161C)
                                  : Colors.white,
                              inactiveTrackColor: fg.withValues(alpha: 0.20),
                              thumbColor: light
                                  ? const Color(0xFF14161C)
                                  : Colors.white,
                              overlayColor: fg.withValues(alpha: 0.10),
                              thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 5,
                              ),
                              overlayShape: const RoundSliderOverlayShape(
                                overlayRadius: 12,
                              ),
                            ),
                            child: Slider(
                              value: positionSeconds.clamp(0.0, maxSeconds),
                              max: maxSeconds,
                              onChanged: (v) =>
                                  setState(() => _dragSeconds = v),
                              onChangeEnd: (v) {
                                player.seek(Duration(seconds: v.round()));
                                setState(() => _dragSeconds = null);
                              },
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                _format(
                                  Duration(seconds: positionSeconds.round()),
                                ),
                                style: TextStyle(color: sub, fontSize: 12),
                              ),
                              Text(
                                _format(duration),
                                style: TextStyle(color: sub, fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              iconSize: 32,
                              onPressed: () => player.previous(),
                              icon: Icon(
                                Icons.skip_previous_rounded,
                                color: fg,
                              ),
                            ),
                            const SizedBox(width: 24),
                            GestureDetector(
                              onTap: () => player.toggle(),
                              child: Icon(
                                playing && !player.isLoading
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: 52,
                                color: fg,
                              ),
                            ),
                            const SizedBox(width: 24),
                            IconButton(
                              iconSize: 32,
                              onPressed: () => player.next(),
                              icon: Icon(Icons.skip_next_rounded, color: fg),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        if (flowStyle)
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              IconButton(
                                onPressed: () => player.toggleRepeat(),
                                icon: Icon(
                                  Icons.repeat_rounded,
                                  size: 21,
                                  color: player.repeat
                                      ? (light
                                            ? const Color(0xFF14161C)
                                            : Colors.white)
                                      : iconColor,
                                ),
                              ),
                              IconButton(
                                onPressed: () =>
                                    _pickSleepTimer(context, player),
                                icon: Icon(
                                  Icons.timer_outlined,
                                  size: 21,
                                  color: iconColor,
                                ),
                              ),
                              IconButton(
                                onPressed: () =>
                                    showQualitySheet(context, track),
                                icon: Icon(
                                  Icons.headphones_rounded,
                                  size: 21,
                                  color: iconColor,
                                ),
                              ),
                              IconButton(
                                onPressed: () => _openQueue(context),
                                icon: Icon(
                                  Icons.queue_music_rounded,
                                  size: 21,
                                  color: iconColor,
                                ),
                              ),
                              IconButton(
                                onPressed: () => _openLyrics(context),
                                icon: Icon(
                                  Icons.more_horiz_rounded,
                                  size: 22,
                                  color: iconColor,
                                ),
                              ),
                            ],
                          )
                        else
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              IconButton(
                                onPressed: () => _openLyrics(context),
                                icon: Icon(
                                  Icons.lyrics_outlined,
                                  size: 21,
                                  color: iconColor,
                                ),
                              ),
                              // 收藏：爱心（Apple 皮肤横屏不显示）
                              if (showFavorite)
                                IconButton(
                                  onPressed: () => _toggleFav(track),
                                  icon: Icon(
                                    favorite
                                        ? Icons.favorite_rounded
                                        : Icons.favorite_border_rounded,
                                    size: 21,
                                    color: favorite
                                        ? const Color(0xFFFF4D6D)
                                        : iconColor,
                                  ),
                                ),
                              IconButton(
                                onPressed: () =>
                                    showQualitySheet(context, track),
                                icon: Icon(
                                  Icons.graphic_eq_rounded,
                                  size: 21,
                                  color: iconColor,
                                ),
                              ),
                              IconButton(
                                onPressed: () => _openQueue(context),
                                icon: Icon(
                                  Icons.queue_music_rounded,
                                  size: 21,
                                  color: iconColor,
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 横屏定时关闭。
  Future<void> _pickSleepTimer(
    BuildContext context,
    PlayerService player,
  ) async {
    final minutes = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: _sheetColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final m in [15, 30, 60])
              ListTile(
                title: Text(
                  '$m 分钟后停止',
                  style: const TextStyle(color: Colors.white),
                ),
                onTap: () => Navigator.of(ctx).pop(m),
              ),
            ListTile(
              title: const Text(
                '关闭定时',
                style: TextStyle(color: Colors.white54),
              ),
              onTap: () => Navigator.of(ctx).pop(0),
            ),
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
    if (minutes == null) return;
    player.setSleepTimer(minutes == 0 ? null : Duration(minutes: minutes));
  }

  void _openLyrics(BuildContext context) {
    final scale = context.read<SettingsStore>().lyricScale;
    // Hero 把封面从大图缩成左上角小图，歌词内容淡入上浮。
    // 节奏按用户要求放慢：520ms 进 / 420ms 退，进出都用 easeInOutCubic
    // （两端都收得住，不再「点开一下就弹完」）。经典皮肤与 Apple Music
    // 皮肤点封面 / 点歌词区都走这里，两种皮肤的手感因此保持一致。
    Navigator.of(context).push(
      playerDetailRoute<void>(
        DeepTheme(child: LyricsPage(lyricScale: scale)),
        duration: const Duration(milliseconds: 520),
        reverseDuration: const Duration(milliseconds: 420),
        curve: Curves.easeInOutCubic,
        reverseCurve: Curves.easeInOutCubic,
        slideFrom: 0.05,
      ),
    );
  }

  void _openQueue(BuildContext context) {
    Navigator.of(context).push(queueRoute<void>(deepTheme: true));
  }

  /// 收藏切换：立刻给一句明确反馈。
  /// vivo / OriginOS 上爱心小图标变化不明显，用户会以为「点了没反应」。
  void _toggleFav(MusicTrack track) {
    final library = context.read<LibraryStore>();
    final willFavorite = !library.isFavorite(track);
    library.toggleFavorite(track);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(willFavorite ? '已收藏' : '已取消收藏'),
        duration: const Duration(milliseconds: 900),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// 加入歌单：选一个已有歌单，把当前歌曲追加进去（已在歌单里的自动跳过）。
  Future<void> _addToSheet(
    BuildContext context,
    List<MusicTrack> tracks,
    LibraryStore library,
  ) async {
    if (tracks.isEmpty) return;
    final sheets = library.sheets;
    if (sheets.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('还没有歌单，先去「我的歌单」新建一个')));
      }
      return;
    }
    final picked = await showModalBottomSheet<MusicSheet>(
      context: context,
      backgroundColor: _sheetColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(22, 16, 22, 6),
              child: Text(
                '添加到歌单',
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ),
            for (final sheet in sheets)
              ListTile(
                leading: const Icon(
                  Icons.queue_music_rounded,
                  color: Colors.white70,
                ),
                title: Text(
                  '${sheet.title}（${sheet.tracks.length} 首）',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 15),
                ),
                onTap: () => Navigator.of(ctx).pop(sheet),
              ),
          ],
        ),
      ),
    );
    if (picked == null) return;
    final exists = picked.tracks.map((e) => e.uid).toSet();
    final add = tracks.where((e) => !exists.contains(e.uid)).toList();
    if (add.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('这些歌已经在歌单里了')));
      }
      return;
    }
    await library.addSheet(
      MusicSheet(
        id: picked.id,
        title: picked.title,
        author: picked.author,
        cover: picked.cover,
        source: picked.source,
        tracks: [...picked.tracks, ...add],
      ),
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已加入「${picked.title}」 ${add.length} 首')),
      );
    }
  }

  /// 播放页所有弹层的统一底色：当前封面主色压深到接近黑。
  /// 换歌后弹层打开时自然就是这首曲子的颜色。
  Color get _sheetColor =>
      Color.lerp(ThemePalette.instance.seed, const Color(0xFF05050A), 0.62)!;

  void _showMore(
    BuildContext context,
    MusicTrack track, {
    bool showSkin = true,
  }) {
    final library = context.read<LibraryStore>();
    final player = context.read<PlayerService>();
    final sleep = player.sleepRemaining;
    // 车机端默认皮肤是 CarPlay / 栖音Car，播放页里按「Apple Music」横版渲染，
    // 选中态也要跟着走，否则列表会一款都不打勾。
    final currentSkin =
        DeviceForm.current == AppForm.car &&
            (player.skin == 'carplay' || player.skin == 'car')
        ? 'apple'
        : player.skin;
    // 面板跟着当前歌曲封面取色：底色是封面主色压深，选中项用提亮后的同色，
    // 比固定深灰更贴歌，也不会盖住白字。
    final seed = ThemePalette.instance.seed;
    final accent = Color.lerp(seed, Colors.white, 0.52)!;
    final sheetBg = Color.lerp(seed, const Color(0xFF0A0A0C), 0.78)!;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: sheetBg,
      constraints: const BoxConstraints(maxWidth: 460),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(sheetContext).size.height * 0.82,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            children: [
              ListTile(
                leading: Icon(
                  library.isFavorite(track)
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  color: Colors.white70,
                ),
                title: Text(
                  library.isFavorite(track) ? '取消收藏' : '收藏',
                  style: const TextStyle(color: Colors.white),
                ),
                onTap: () {
                  library.toggleFavorite(track);
                  Navigator.of(sheetContext).pop();
                },
              ),
              ListTile(
                leading: const Icon(
                  Icons.playlist_add_rounded,
                  color: Colors.white70,
                ),
                title: const Text(
                  '添加到歌单',
                  style: TextStyle(color: Colors.white),
                ),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _addToSheet(context, [track], library);
                },
              ),
              if (LicenseService.instance.canDownload)
                ListTile(
                  leading: const Icon(
                    Icons.download_rounded,
                    color: Colors.white70,
                  ),
                  title: const Text(
                    '下载',
                    style: TextStyle(color: Colors.white),
                  ),
                  trailing: Text(
                    ['128k', '320k', 'flac', 'hires'].any(
                          (q) =>
                              DownloadService.instance.isDownloaded(track, q),
                        )
                        ? '已下载'
                        : '全音质',
                    style: const TextStyle(color: Colors.white38, fontSize: 12),
                  ),
                  onTap: () async {
                    Navigator.of(sheetContext).pop();
                    if (!await ensurePremium(context, '下载歌曲')) return;
                    if (!context.mounted) return;
                    showDownloadSheet(context, track);
                  },
                ),
              // 平板 / 横屏：只列横屏版式（默认 / 黑胶 / 澄光），
              // 避免切到手机皮肤把左右分栏打乱。
              if (!showSkin) ...[
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 8, 20, 2),
                  child: Text(
                    '横屏版式',
                    style: TextStyle(
                      color: Colors.white38,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                for (final item
                    in (LicenseService.instance.premium
                        ? (DeviceForm.current == AppForm.car
                              ? const [
                                  (
                                    'classic',
                                    '经典',
                                    Icons.crop_landscape_rounded,
                                  ),
                                  (
                                    'apple',
                                    'Apple Music',
                                    Icons.crop_landscape_rounded,
                                  ),
                                  ('flow', '流光', Icons.auto_awesome_rounded),
                                  ('wave', '光波', Icons.graphic_eq_rounded),
                                  ('clear', '澄光', Icons.wb_twilight_rounded),
                                ]
                              : const [
                                  ('apple', '默认', Icons.crop_landscape_rounded),
                                  ('clear', '澄光', Icons.wb_twilight_rounded),
                                ])
                        : const [
                            ('flow', '流光', Icons.auto_awesome_rounded),
                          ]))
                  ListTile(
                    leading: Icon(
                      item.$3,
                      color: currentSkin == item.$1 ? accent : Colors.white70,
                    ),
                    title: Text(
                      item.$2,
                      style: TextStyle(
                        color: currentSkin == item.$1 ? accent : Colors.white,
                      ),
                    ),
                    trailing: currentSkin == item.$1
                        ? const Icon(
                            Icons.check_rounded,
                            color: Color(0xFF5B9CFF),
                            size: 18,
                          )
                        : null,
                    onTap: () async {
                      if (item.$1 != PlayerService.freeSkin &&
                          !await ensurePremium(sheetContext, '其它播放页皮肤')) {
                        return;
                      }
                      player.setSkin(item.$1);
                      if (sheetContext.mounted)
                        Navigator.of(sheetContext).pop();
                    },
                  ),
              ],
              // 横屏专属：独立入口放在「播放页皮肤」上方。光波这类必须横过来
              // 才有意义的版式不再混在竖屏皮肤列表里，选中即自动转横屏。
              // 横屏播放是会员功能：未激活整条入口不展示（不弹激活提示）。
              if (showSkin && LicenseService.instance.premium)
                ListTile(
                  leading: const Icon(
                    Icons.screen_rotation_rounded,
                    color: Colors.white70,
                  ),
                  title: const Text(
                    '横屏专属',
                    style: TextStyle(color: Colors.white),
                  ),
                  subtitle: const Text(
                    '开启后自动转为横屏播放',
                    style: TextStyle(color: Colors.white38, fontSize: 11),
                  ),
                  trailing: Text(
                    player.landscapeMode == 'wave' ? '光波 · 已开启' : '未开启',
                    style: TextStyle(
                      color: player.landscapeMode == 'wave'
                          ? accent
                          : Colors.white38,
                      fontSize: 12,
                    ),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _showLandscapeSkinSheet(context);
                  },
                ),
              if (showSkin)
                ListTile(
                  leading: const Icon(
                    Icons.palette_outlined,
                    color: Colors.white70,
                  ),
                  title: const Text(
                    '播放页皮肤',
                    style: TextStyle(color: Colors.white),
                  ),
                  trailing: Text(
                    const {
                          'classic': '经典',
                          'apple': 'Apple Music',
                          'flow': '流光',
                          'glow': '浮光',
                          'star': '星澜',
                          'wave': '光波',
                          'clear': '澄光',
                        }[player.skin] ??
                        '经典',
                    style: const TextStyle(color: Colors.white38, fontSize: 12),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _showSkinSheet(context);
                  },
                ),
              ListTile(
                leading: const Icon(
                  Icons.lyrics_outlined,
                  color: Colors.white70,
                ),
                title: const Text(
                  '歌词大小',
                  style: TextStyle(color: Colors.white),
                ),
                trailing: Text(
                  context.read<SettingsStore>().lyricSizeLabel,
                  style: const TextStyle(color: Colors.white38, fontSize: 12),
                ),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _showLyricSizeSheet(context);
                },
              ),
              if (LicenseService.instance.premium) ...[
                ListTile(
                  leading: const Icon(
                    Icons.memory_rounded,
                    color: Colors.white70,
                  ),
                  title: const Text(
                    'SP音频输出',
                    style: TextStyle(color: Colors.white),
                  ),
                  trailing: const Icon(
                    Icons.chevron_right_rounded,
                    color: Colors.white24,
                    size: 18,
                  ),
                  onTap: () async {
                    Navigator.of(sheetContext).pop();
                    if (!await ensurePremium(context, 'SP 音频输出')) return;
                    if (!context.mounted) return;
                    Navigator.of(context).push(
                      appleRoute(const DeepTheme(child: AudioEnginePage())),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.auto_awesome_rounded,
                    color: Colors.white70,
                  ),
                  title: const Text(
                    '栖音调音Pro',
                    style: TextStyle(color: Colors.white),
                  ),
                  trailing: const Icon(
                    Icons.chevron_right_rounded,
                    color: Colors.white24,
                    size: 18,
                  ),
                  onTap: () async {
                    Navigator.of(sheetContext).pop();
                    if (!await ensurePremium(context, '栖音调音Pro')) return;
                    if (!context.mounted) return;
                    Navigator.of(context).push(
                      appleRoute(const DeepTheme(child: HxAudioProPage())),
                    );
                  },
                ),
              ],
              ListTile(
                leading: const Icon(
                  Icons.bedtime_outlined,
                  color: Colors.white70,
                ),
                title: const Text(
                  '睡眠定时',
                  style: TextStyle(color: Colors.white),
                ),
                trailing: Text(
                  sleep == null ? '未开启' : '${sleep.inMinutes + 1} 分钟后停止',
                  style: const TextStyle(color: Colors.white38, fontSize: 12),
                ),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _showSleepSheet(context);
                },
              ),
              // 播放历史：会员专属，未激活不展示入口。
              if (LicenseService.instance.premium)
                ListTile(
                  leading: const Icon(
                    Icons.history_rounded,
                    color: Colors.white70,
                  ),
                  title: const Text(
                    '播放历史',
                    style: TextStyle(color: Colors.white),
                  ),
                  trailing: Text(
                    '${library.recent.length} 首',
                    style: const TextStyle(color: Colors.white38, fontSize: 12),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _showHistorySheet(context);
                  },
                ),
              const Divider(height: 1, color: Colors.white12),
              ListTile(
                leading: const Icon(
                  Icons.info_outline_rounded,
                  color: Colors.white70,
                ),
                title: Text(
                  '${track.album.isEmpty ? "未知专辑" : track.album} · '
                  '${context.read<PluginManager>().trackSourceName(track)}',
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  void _showSkinSheet(BuildContext context) {
    final player = context.read<PlayerService>();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _sheetColor,
      constraints: const BoxConstraints(maxWidth: 460),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '播放页皮肤',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            ...(LicenseService.instance.premium
                    ? const [
                        ('classic', '经典', '大圆角封面 + 取色重彩，平板横屏同款'),
                        ('apple', 'Apple Music', '暗色模糊封面 + 直角封面，平板左右分栏'),
                        ('flow', '流光', '浅色毛玻璃 + 律动彩带，平板歌词浮层'),
                        ('glow', '浮光', '全屏封面 + 歌词浮层，极简控制'),
                        ('star', '星澜', '大封面 + 取色纯色区，星标与音质显示'),
                        ('clear', '澄光', '暖橙到深蓝的柔光渐变，左封面 + 右歌词'),
                      ]
                    : const [('flow', '流光', '浅色毛玻璃 + 律动彩带，平板歌词浮层')])
                .map((item) {
                  final selected =
                      (DeviceForm.current == AppForm.car &&
                              (player.skin == 'carplay' || player.skin == 'car')
                          ? 'apple'
                          : player.skin) ==
                      item.$1;
                  return ListTile(
                    title: Text(
                      item.$2,
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                    ),
                    subtitle: Text(
                      item.$3,
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 11,
                      ),
                    ),
                    trailing: selected
                        ? const Icon(
                            Icons.check_rounded,
                            color: Color(0xFF31C27C),
                            size: 20,
                          )
                        : null,
                    onTap: () async {
                      if (item.$1 != PlayerService.freeSkin &&
                          !await ensurePremium(sheetContext, '其它播放页皮肤')) {
                        return;
                      }
                      player.setSkin(item.$1);
                      if (!sheetContext.mounted) return;
                      Navigator.of(sheetContext).pop();
                      // 从光波切回竖屏皮肤时，方向由 _syncSkinOrientation 自动放开。
                    },
                  );
                }),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// 横屏专属入口：只放「必须把手机横过来才有意义」的版式（目前是光波）。
  /// 选中即自动锁横屏；切走 / 退出播放页时由 [_syncSkinOrientation] 放开。
  void _showLandscapeSkinSheet(BuildContext context) {
    final player = context.read<PlayerService>();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _sheetColor,
      constraints: const BoxConstraints(maxWidth: 460),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 2),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '横屏专属',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 2, 20, 8),
              child: Text(
                '开启后自动转为横屏播放；换回竖屏皮肤或退出播放页即恢复',
                style: TextStyle(color: Colors.white38, fontSize: 11),
              ),
            ),
            ...(() {
              final on =
                  sheetContext.watch<PlayerService>().landscapeMode == 'wave';
              return [
                ListTile(
                  leading: Icon(
                    Icons.graphic_eq_rounded,
                    color: on ? const Color(0xFF31C27C) : Colors.white70,
                  ),
                  title: const Text(
                    '光波',
                    style: TextStyle(color: Colors.white, fontSize: 14),
                  ),
                  subtitle: const Text(
                    '同心光波随封面自动取色 · 居中歌词',
                    style: TextStyle(color: Colors.white38, fontSize: 11),
                  ),
                  trailing: on
                      ? const Icon(
                          Icons.check_rounded,
                          color: Color(0xFF31C27C),
                          size: 20,
                        )
                      : null,
                  onTap: () async {
                    if (!await ensurePremium(sheetContext, '光波横屏皮肤')) return;
                    player.setLandscapeMode('wave');
                    if (!sheetContext.mounted) return;
                    Navigator.of(sheetContext).pop();
                    _toast(context, '已开启光波 · 自动横屏');
                  },
                ),
                if (on)
                  ListTile(
                    leading: const Icon(
                      Icons.screen_lock_portrait_rounded,
                      color: Colors.white70,
                    ),
                    title: const Text(
                      '关闭横屏专属',
                      style: TextStyle(color: Colors.white, fontSize: 14),
                    ),
                    subtitle: Text(
                      '回到「${const {'classic': '经典', 'apple': 'Apple Music', 'flow': '流光', 'glow': '浮光', 'star': '星澜', 'clear': '澄光'}[sheetContext.watch<PlayerService>().skin] ?? '流光'}」竖屏版式',
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 11,
                      ),
                    ),
                    onTap: () {
                      // 和横屏里的返回手势同一条路径：只关横屏，不动皮肤
                      player.setLandscapeMode(null);
                      if (!sheetContext.mounted) return;
                      Navigator.of(sheetContext).pop();
                      _toast(context, '已关闭横屏专属');
                    },
                  ),
              ];
            }()),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// 歌词大小调节：小 / 中 / 大三档，实时预览当前档位歌词效果。
  void _showLyricSizeSheet(BuildContext context) {
    final settings = context.read<SettingsStore>();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _sheetColor,
      constraints: const BoxConstraints(maxWidth: 460),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) {
        // 必须用 sheetContext.watch：用外层 context 会把依赖注册到
        // 播放页元素上，弹窗自身收不到更新，还可能触发构建期异常。
        final scale = sheetContext.watch<SettingsStore>().lyricScale;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 16, 20, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '歌词大小',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(28, 8, 28, 4),
                child: Text(
                  '当前的歌词大小预览效果',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.35 * scale + 0.3),
                    fontSize: (19) * scale,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              for (final option in const [
                (0, '小', '紧凑显示，一屏更多歌词'),
                (1, '中', '默认大小，均衡阅读'),
                (2, '大', '更大字号，远看更清晰'),
              ])
                ListTile(
                  title: Text(
                    option.$2,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                  subtitle: Text(
                    option.$3,
                    style: const TextStyle(color: Colors.white38, fontSize: 11),
                  ),
                  trailing: settings.lyricSize == option.$1
                      ? const Icon(
                          Icons.check_rounded,
                          color: Color(0xFF31C27C),
                          size: 20,
                        )
                      : null,
                  onTap: () {
                    settings.setLyricSize(option.$1);
                    Navigator.of(sheetContext).pop();
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  void _showSleepSheet(BuildContext context) {
    final player = context.read<PlayerService>();
    final active = player.sleepAt != null;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _sheetColor,
      constraints: const BoxConstraints(maxWidth: 460),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '睡眠定时',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            for (final minutes in [15, 30, 60, 90])
              ListTile(
                title: Text(
                  '$minutes 分钟',
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
                onTap: () {
                  player.setSleepTimer(Duration(minutes: minutes));
                  Navigator.of(sheetContext).pop();
                  _toast(context, '将在 $minutes 分钟后停止播放');
                },
              ),
            ListTile(
              title: const Text(
                '自定义时间',
                style: TextStyle(color: Colors.white, fontSize: 14),
              ),
              trailing: const Icon(
                Icons.edit_rounded,
                size: 17,
                color: Colors.white38,
              ),
              onTap: () async {
                Navigator.of(sheetContext).pop();
                final controller = TextEditingController();
                final minutes = await showDialog<int>(
                  context: context,
                  builder: (dialogContext) => AlertDialog(
                    backgroundColor: const Color(0xFF232327),
                    title: const Text(
                      '自定义睡眠定时',
                      style: TextStyle(fontSize: 16, color: Colors.white),
                    ),
                    content: TextField(
                      controller: controller,
                      autofocus: true,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(color: Colors.white),
                      decoration: const InputDecoration(
                        hintText: '输入分钟数，例如 45',
                        hintStyle: TextStyle(color: Colors.white38),
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(dialogContext).pop(),
                        child: const Text('取消'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.of(
                          dialogContext,
                        ).pop(int.tryParse(controller.text.trim())),
                        child: const Text('确定'),
                      ),
                    ],
                  ),
                );
                if (minutes == null || minutes <= 0) return;
                player.setSleepTimer(Duration(minutes: minutes));
                _toast(context, '将在 $minutes 分钟后停止播放');
              },
            ),
            if (active)
              ListTile(
                title: const Text(
                  '关闭定时',
                  style: TextStyle(color: Color(0xFFFF8A80), fontSize: 14),
                ),
                onTap: () {
                  player.setSleepTimer(null);
                  Navigator.of(sheetContext).pop();
                  _toast(context, '已关闭睡眠定时');
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _showHistorySheet(BuildContext context) {
    final library = context.read<LibraryStore>();
    final player = context.read<PlayerService>();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _sheetColor,
      constraints: const BoxConstraints(maxWidth: 460),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      isScrollControlled: true,
      builder: (sheetContext) =>
          _HistorySheet(library: library, player: player),
    );
  }
}

/// 播放历史弹层：长按进入多选，可全选 / 删除所选。
class _HistorySheet extends StatefulWidget {
  const _HistorySheet({required this.library, required this.player});

  final LibraryStore library;
  final PlayerService player;

  @override
  State<_HistorySheet> createState() => _HistorySheetState();
}

class _HistorySheetState extends State<_HistorySheet> {
  final Set<String> _selected = <String>{};
  bool _selecting = false;

  void _toggleSelect(String uid) {
    setState(() {
      if (!_selected.add(uid)) _selected.remove(uid);
      if (_selected.isEmpty) _selecting = false;
    });
  }

  Future<void> _deleteSelected() async {
    await widget.library.removeRecentUids(_selected);
    if (!mounted) return;
    setState(() {
      _selected.clear();
      _selecting = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final library = widget.library;
    final player = widget.player;
    final recent = library.recent;
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.6,
        child: recent.isEmpty
            ? const Center(
                child: Text(
                  '还没有播放历史',
                  style: TextStyle(color: Colors.white54, fontSize: 13),
                ),
              )
            : Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                    child: Row(
                      children: [
                        if (_selecting) ...[
                          GestureDetector(
                            onTap: () => setState(() {
                              if (_selected.length == recent.length) {
                                _selected.clear();
                              } else {
                                _selected.addAll(recent.map((e) => e.uid));
                              }
                            }),
                            child: Text(
                              _selected.length == recent.length ? '取消全选' : '全选',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          const Spacer(),
                          GestureDetector(
                            onTap: _selected.isEmpty ? null : _deleteSelected,
                            child: Text(
                              '删除所选(${_selected.length})',
                              style: TextStyle(
                                color: _selected.isEmpty
                                    ? Colors.white24
                                    : const Color(0xFFFF3B30),
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          GestureDetector(
                            onTap: () => setState(() {
                              _selecting = false;
                              _selected.clear();
                            }),
                            child: const Text(
                              '取消',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ] else ...[
                          Text(
                            '播放历史 · ${recent.length} 首',
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                          const Spacer(),
                          GestureDetector(
                            onTap: () => setState(() => _selecting = true),
                            child: const Text(
                              '多选',
                              style: TextStyle(
                                color: Color(0xFF31C27C),
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 4),
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.only(top: 4, bottom: 12),
                      itemCount: recent.length,
                      itemBuilder: (_, index) {
                        final item = recent[index];
                        final checked = _selected.contains(item.uid);
                        return ListTile(
                          leading: _selecting
                              ? Checkbox(
                                  value: checked,
                                  activeColor: const Color(0xFF31C27C),
                                  onChanged: (v) => _toggleSelect(item.uid),
                                )
                              : TrackCover(
                                  url: item.cover,
                                  size: 42,
                                  radius: 8,
                                ),
                          title: Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                            ),
                          ),
                          subtitle: Text(
                            item.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white38,
                              fontSize: 11,
                            ),
                          ),
                          trailing: item.uid == player.current?.uid
                              ? const Icon(
                                  Icons.graphic_eq_rounded,
                                  color: Color(0xFF31C27C),
                                  size: 18,
                                )
                              : null,
                          onLongPress: () =>
                              setState(() => _toggleSelect(item.uid)),
                          onTap: () {
                            if (_selecting) {
                              _toggleSelect(item.uid);
                              return;
                            }
                            Navigator.of(context).pop();
                            player.playTrack(item, queue: recent);
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _CircleButton extends StatelessWidget {
  const _CircleButton({
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withValues(alpha: 0.12),
        ),
        child: Icon(icon, size: 21, color: color),
      ),
    );
  }
}

class _BottomAction extends StatelessWidget {
  const _BottomAction({
    required this.icon,
    required this.onTap,
    this.badge = false,
  });

  final IconData icon;
  final VoidCallback onTap;
  final bool badge;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Icon(icon, size: 24, color: Colors.white.withValues(alpha: 0.75)),
            if (badge)
              Positioned(
                right: -1,
                bottom: -1,
                child: Container(
                  width: 7,
                  height: 7,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: Color(0xFFFF4D5E),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _StarButton extends StatelessWidget {
  const _StarButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: 34,
        height: 34,
        decoration: const BoxDecoration(
          color: Color(0x33FFFFFF),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 18, color: Colors.white),
      ),
    );
  }
}

/// 澄光炫光进度条画笔：底轨 + 已播放高光 + 头部光点 + 未播放区的渐隐点阵。
class _GlowBarPainter extends CustomPainter {
  _GlowBarPainter({
    required this.ratio,
    required this.color,
    required this.trackH,
  });

  final double ratio;
  final Color color;
  final double trackH;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final cy = size.height / 2;
    final x = (w * ratio).clamp(0.0, w).toDouble();

    // 底轨
    final base = Paint()
      ..color = color.withValues(alpha: 0.14)
      ..strokeWidth = trackH
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(0, cy), Offset(w, cy), base);

    // 未播放区：一排渐隐的小点（越远越淡）
    final dot = Paint();
    final span = math.max(1.0, w - x);
    var dx = x + 10;
    while (dx < w - 2) {
      final t = ((dx - x) / span).clamp(0.0, 1.0);
      dot.color = color.withValues(alpha: 0.30 - t * 0.17);
      canvas.drawCircle(Offset(dx, cy), 1.15, dot);
      dx += 5.4;
    }

    if (x > 0.5) {
      // 已播放段的外发光
      final glow = Paint()
        ..color = color.withValues(alpha: 0.34)
        ..strokeWidth = trackH * 5
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
      canvas.drawLine(Offset(0, cy), Offset(x, cy), glow);
      final line = Paint()
        ..color = color.withValues(alpha: 0.96)
        ..strokeWidth = trackH
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(0, cy), Offset(x, cy), line);
    }

    // 头部光点 + 光环
    final halo = Paint()
      ..shader = RadialGradient(
        colors: [color.withValues(alpha: 0.50), color.withValues(alpha: 0)],
      ).createShader(Rect.fromCircle(center: Offset(x, cy), radius: 13));
    canvas.drawCircle(Offset(x, cy), 13, halo);
    canvas.drawCircle(Offset(x, cy), 3.4, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_GlowBarPainter old) =>
      old.ratio != ratio || old.color != color || old.trackH != trackH;
}
