import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../core/theme_palette.dart';

/// 播放页「进去」的页面统一套一层深色主题。
///
/// 从播放页点出去的页面（SP 音频输出 / 栖音调音 Pro / 播放队列 / 歌词页…）
/// 本来会跟着系统明暗走浅色底，和播放页的沉浸感断开。这里把 Material 与
/// Miuix 两套主题同时切到深色，并且底色用的就是当前歌曲封面的深色版本，
/// 页面自己不用改一行代码。
class DeepTheme extends StatelessWidget {
  final Widget child;

  const DeepTheme({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final palette = ThemePalette.instance;
    final seed = palette.seed;
    final base = Theme.of(context);
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: Brightness.dark,
    );
    // 底色不是纯黑：是「封面主色的暗版本」，和播放页弹层、播放页本身同一套颜色，
    // 只是压得更深，保证二级页面还是这支 MV 的颜色而不是一块灰黑。
    final bg = Color.lerp(seed, const Color(0xFF05050A), 0.70)!;
    final card = Color.lerp(seed, const Color(0xFF0B0B12), 0.80)!;
    final container = Color.lerp(seed, const Color(0xFF12121A), 0.74)!;
    final colors = miuixColorsFromSeed(seed: seed, dark: true).copy(
      primary: Color.lerp(seed, Colors.white, 0.38),
      primaryVariant: Color.lerp(seed, Colors.white, 0.20),
      background: bg,
      surface: bg,
      surfaceVariant: card,
      surfaceContainer: card,
      surfaceContainerHigh: container,
      surfaceContainerHighest: container,
      tertiaryContainer: container,
      tertiaryContainerVariant: container,
    );
    return Theme(
      data: base.copyWith(
        brightness: Brightness.dark,
        colorScheme: scheme,
        scaffoldBackgroundColor: bg,
        canvasColor: bg,
      ),
      child: MiuixTheme(
        data: MiuixThemeData.dark(colors: colors),
        child: child,
      ),
    );
  }
}
