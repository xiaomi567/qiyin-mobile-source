import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import 'services/app_guard.dart';
import 'services/player_service.dart';
import 'services/settings_store.dart';
import 'core/guazi_tone.dart';
import 'core/theme_palette.dart';
import 'core/startup_trace.dart';
import 'platform/app_form.dart';
import 'ui/shell.dart';
import 'ui/theme/tv_theme.dart';

/// 全局横屏边缘返回手势：竖屏信任系统滑动返回（Cupertino 转场自带），
/// 横屏下系统在宽屏通常不触发边缘返回，这里手动补一个——从屏幕最左边缘
/// 向右滑即可返回上一层。用 translucent 的 Listener 透传，不影响页面内交互。
/// 全局导航键：锁屏上滑「一镜到底」落到播放页时要用。
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

class LandscapeEdgeBack extends StatefulWidget {
  final Widget child;
  final GlobalKey<NavigatorState> navigatorKey;
  const LandscapeEdgeBack({
    super.key,
    required this.child,
    required this.navigatorKey,
  });
  @override
  State<LandscapeEdgeBack> createState() => _LandscapeEdgeBackState();
}

class _LandscapeEdgeBackState extends State<LandscapeEdgeBack> {
  double? _startX;
  @override
  Widget build(BuildContext context) {
    final landscape =
        MediaQuery.of(context).orientation == Orientation.landscape;
    return Stack(
      children: [
        widget.child,
        if (landscape)
          Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (e) {
                _startX = e.position.dx < 32 ? e.position.dx : null;
              },
              onPointerMove: (e) {
                if (_startX != null && e.position.dx - _startX! > 56) {
                  _startX = null;
                  // 横屏播放（光波）开着时，边缘右滑 = 退出横屏回到竖屏播放页，
                  // 而不是把整个播放页 pop 掉回首页。
                  if (!_exitLandscapePlay()) {
                    widget.navigatorKey.currentState?.maybePop();
                  }
                }
              },
              onPointerUp: (_) => _startX = null,
              onPointerCancel: (_) => _startX = null,
              child: const SizedBox.expand(),
            ),
          ),
      ],
    );
  }

  /// 横屏专属播放（光波）开着就关掉它，并返回 true 表示已消费这次手势。
  bool _exitLandscapePlay() {
    try {
      final player = context.read<PlayerService>();
      if (!player.landscapeOn) return false;
      player.setLandscapeMode(null);
      return true;
    } catch (_) {
      return false;
    }
  }
}

class MiuMusicApp extends StatelessWidget {
  const MiuMusicApp({super.key});

  @override
  Widget build(BuildContext context) {
    StartupTrace.instance.mark('app.build');
    final settings = context.watch<SettingsStore>();
    // 1.51c：只订阅 seed 本身（换封面取色才变），不再 watch 整个 ThemePalette
    // ——后者任何内部字段 notify 都会重建整个 MaterialApp / Navigator / 全部页面，
    // 是「换歌时页面隐现 / 跳一下」的观感来源。
    final seedColor = context.select<ThemePalette, Color>((p) => p.seed);
    final systemBrightness = View.of(
      context,
    ).platformDispatcher.platformBrightness;
    final form = DeviceForm.current;
    final isTv = form == AppForm.tv;
    // TV 与车机共用「主题蓝」：两者都是固定横屏、环境光复杂的场景，
    // 纯黑底看着发闷，蓝色渐变更有质感也更提神。
    final isCar = form == AppForm.car;
    final isBlue = isTv || isCar;
    // 车机 / TV 都用固定的「主题蓝」深色版式。
    final forceDark = isBlue;
    final Brightness brightness;
    if (forceDark) {
      brightness = Brightness.dark;
    } else if (settings.themeMode == ThemeMode.light) {
      brightness = Brightness.light;
    } else if (settings.themeMode == ThemeMode.dark) {
      brightness = Brightness.dark;
    } else {
      brightness = systemBrightness == Brightness.dark
          ? Brightness.dark
          : Brightness.light;
    }

    // TV / 车机强制深色：客厅与车内环境光复杂，深色底更稳、更省眼。
    final forced = forceDark;

    // 主题种子：TV / 车机固定品牌蓝（客厅与车内环境光复杂，不该跟着专辑封面色乱跳），
    // 手机 / 平板 / 桌面则用当前播放歌曲封面主色，没在播时回落品牌蓝。
    // 强调色：默认跟随当前歌曲封面动态取色；用户在「外观与显示」里
    // 选了自选色后固定用它（同样压到能撑住白字 / 深字的亮度区间）。
    final customAccent =
        settings.accentMode == 'custom' && settings.accentColor != 0;
    final seed = isBlue
        ? const Color(0xFF3482FF)
        : (customAccent
              ? ThemePalette.readable(Color(settings.accentColor))
              : seedColor);
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
    );
    // 页面底色也跟着种子走，而且是「深一档」的封面色：
    // 浅色模式不再是一张白纸，深色模式是压在黑上的浓色，整机观感统一。
    // 首页 / 音乐库 / 设置的页面底：固定中性灰，不再吃封面取色。
    // 封面色只留给播放页与强调色，内容区保持稳定（参考瓜子音乐的处理）。
    // 手机版走 CyShine 的中性表面体系（更冷、更深一档），其余形态保持原样。
    final isPhone = form == AppForm.phone;
    final lightBg = isBlue ? TvPalette.bgTop : GuaziTone.lightBg;
    final darkBg = isBlue
        ? TvPalette.bgMid
        : (isPhone ? const Color(0xFF0C0C0E) : GuaziTone.darkBg);
    // Miuix 组件（首页卡片 / 本地 / 音乐库 / 设置全部走它）用同一颗种子
    // 生成整套 27 个角色，再把背景 / 卡片 / 主色统一压深一档。
    final miuixLight = isBlue
        ? null
        : miuixColorsFromSeed(seed: seed, dark: false).copy(
            primary: Color.lerp(seed, Colors.black, 0.12),
            primaryVariant: Color.lerp(seed, Colors.black, 0.24),
            primaryContainer: Color.lerp(seed, Colors.white, 0.34),
            tertiaryContainer: GuaziTone.lightContainer,
            tertiaryContainerVariant: GuaziTone.lightContainer,
            background: GuaziTone.lightBg,
            surface: GuaziTone.lightBg,
            surfaceVariant: GuaziTone.lightCard,
            surfaceContainer: GuaziTone.lightCard,
            surfaceContainerHigh: GuaziTone.lightContainer,
            surfaceContainerHighest: GuaziTone.lightContainer,
          );
    // CyShine 中性表面（仅手机版）：比瓜子灰更冷、层次更分明。
    const phBg = Color(0xFF0C0C0E);
    const phCard = Color(0xFF17171A);
    const phContainer = Color(0xFF202024);
    const phHigh = Color(0xFF2A2A30);
    final miuixDark = isBlue
        ? TvPalette.miuixDark
        : miuixColorsFromSeed(seed: seed, dark: true).copy(
            primary: Color.lerp(seed, Colors.white, 0.32),
            primaryVariant: Color.lerp(seed, Colors.white, 0.18),
            tertiaryContainer: isPhone ? phContainer : GuaziTone.darkContainer,
            tertiaryContainerVariant:
                isPhone ? phContainer : GuaziTone.darkContainer,
            background: isPhone ? phBg : GuaziTone.darkBg,
            surface: isPhone ? phBg : GuaziTone.darkBg,
            surfaceVariant: isPhone ? phCard : GuaziTone.darkCard,
            surfaceContainer: isPhone ? phCard : GuaziTone.darkCard,
            surfaceContainerHigh: isPhone ? phContainer : GuaziTone.darkContainer,
            surfaceContainerHighest: isPhone ? phHigh : GuaziTone.darkContainer,
          );
    // TV 用固定的「主题蓝」配色：surface / 描边 / 文字全部带蓝调，
    // 不再走 fromSeed 生成的中性深灰（那套在客厅里看着就是黑）。
    final tvScheme = TvPalette.scheme;

    return MaterialApp(
      navigatorKey: navigatorKey,
      title: DeviceForm.displayName,
      debugShowCheckedModeBanner: false,
      theme: _tune(
        ThemeData(
          useMaterial3: true,
          brightness: Brightness.light,
          pageTransitionsTheme: const PageTransitionsTheme(
            builders: {
              // 安卓默认的整页左右滑动会把两棵页面树一起合成 300ms，
              // 低端机上就是明显的掉帧。改成最轻的淡入上移。
              TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
              TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
            },
          ),
          colorScheme: scheme.copyWith(brightness: Brightness.light),
          scaffoldBackgroundColor: lightBg,
        ),
      ),
      darkTheme: _tune(
        ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          pageTransitionsTheme: const PageTransitionsTheme(
            builders: {
              // 安卓默认的整页左右滑动会把两棵页面树一起合成 300ms，
              // 低端机上就是明显的掉帧。改成最轻的淡入上移。
              TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
              TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
            },
          ),
          colorScheme: isBlue
              ? tvScheme
              : scheme.copyWith(brightness: Brightness.dark),
          scaffoldBackgroundColor: darkBg,
        ),
      ),
      themeMode: forced ? ThemeMode.dark : settings.themeMode,
      builder: (context, child) {
        // 状态栏 / 导航栏图标反色：浅色主题用深色图标，深色主题用浅色图标。
        // 之前没有设置，浅色页面会出现「白底白字」的状态栏（图标看不见），
        // 深色页面又可能残留黑色图标。
        final overlay = brightness == Brightness.dark
            ? SystemUiOverlayStyle.light.copyWith(
                statusBarColor: Colors.transparent,
                statusBarIconBrightness: Brightness.light,
                statusBarBrightness: Brightness.dark,
                systemNavigationBarColor: Colors.transparent,
                systemNavigationBarDividerColor: Colors.transparent,
                systemNavigationBarIconBrightness: Brightness.light,
              )
            : SystemUiOverlayStyle.dark.copyWith(
                statusBarColor: Colors.transparent,
                statusBarIconBrightness: Brightness.dark,
                statusBarBrightness: Brightness.light,
                systemNavigationBarColor: Colors.transparent,
                systemNavigationBarDividerColor: Colors.transparent,
                systemNavigationBarIconBrightness: Brightness.dark,
              );
        SystemChrome.setSystemUIOverlayStyle(overlay);
        // 全局字号倍率：TV 离得远、车机要 glanceable。
        // 放在这里而不是各页面里，Navigator 推出的播放页 / 弹窗也能一起放大。
        final scale = form == AppForm.tv
            ? 1.24
            : form == AppForm.car
            ? 1.24
            : 1.0;
        final mq = MediaQuery.of(context);
        Widget body = MiuixTheme(
          data: brightness == Brightness.dark
              ? MiuixThemeData.dark(colors: miuixDark)
              : MiuixThemeData.light(colors: miuixLight),
          child: AnnotatedRegion<SystemUiOverlayStyle>(
            value: overlay,
            child: LandscapeEdgeBack(
              navigatorKey: navigatorKey,
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        );
        if (scale != 1.0) {
          body = MediaQuery(
            data: mq.copyWith(
              textScaler: TextScaler.linear(mq.textScaler.scale(1.0) * scale),
            ),
            child: body,
          );
        }
        return ColoredBox(
          // 整屏兜底底色：任何页面自身没铺底时，状态栏 / 导航栏区域也不会
          // 露出系统窗口色（表现为顶部一条发白的横带）。
          color: brightness == Brightness.dark ? darkBg : lightBg,
          child: body,
        );
      },
      home: const GuardGate(child: HomeShell()),
    );
  }
}

/// 按产品形态微调 Material 主题：
/// TV / 车机放大点击目标与焦点高亮（遥控器没有 hover，只能靠焦点环）。
ThemeData _tune(ThemeData base) {
  final form = DeviceForm.current;
  // 只有 TV / 车机需要放大点击目标；手机 / 平板 / 桌面保持 Material 默认，
  // 避免无意中缩小原有的触摸热区。
  if (form != AppForm.tv && form != AppForm.car) return base;
  final scheme = base.colorScheme;
  return base.copyWith(
    focusColor: scheme.primary.withValues(alpha: 0.28),
    hoverColor: scheme.primary.withValues(alpha: 0.08),
    visualDensity: VisualDensity.comfortable,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size.square(56),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
    ),
  );
}
