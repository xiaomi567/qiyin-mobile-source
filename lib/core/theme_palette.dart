import 'package:flutter/material.dart';

import 'cover_palette.dart';

/// 全局「跟随封面取色」。
///
/// 把当前播放歌曲封面的主色当作整台 App 的主题种子：首页、本地音乐、
/// 我的音乐库、设置、播放页弹层都从 [seed] 取色。换歌时异步解析新封面的
/// 主色并通知整棵树重建；没有在播歌曲时回落到默认的品牌蓝。
class ThemePalette extends ChangeNotifier {
  ThemePalette._();

  static final ThemePalette instance = ThemePalette._();

  /// 默认品牌蓝：没有封面 / 取色失败时用它，保证界面不会突然变成灰色。
  static const Color fallbackSeed = Color(0xFF3482FF);

  Color _seed = fallbackSeed;
  Color get seed => _seed;

  String? _source;

  /// 当前主题色是否来自封面（false 表示还是默认蓝）。
  bool get followsCover => _source != null && _source!.isNotEmpty;

  /// 跟着这首曲子的封面取色。封面地址没变就直接返回，避免重复解码图片。
  Future<void> follow(String? cover) async {
    final key = cover ?? '';
    if (key == _source) return;
    _source = key;
    if (key.isEmpty) {
      _seed = fallbackSeed;
      notifyListeners();
      return;
    }
    final color = await CoverPalette.of(key, fallback: fallbackSeed);
    // 解析期间又切歌了：丢弃这次结果。
    if (_source != key) return;
    _seed = readable(color);
    notifyListeners();
  }

  /// 把封面主色抬到「能当 UI 主色」的区间：
  /// 太灰会显得脏，太暗在浅色页面会糊成一团，太亮白字又看不清。
  static Color readable(Color c) {
    final hsl = HSLColor.fromColor(c);
    // 取色整体压深、提饱和：浅封面也要能撑住一块「有颜色」的界面，
    // 否则整机看着还是一张白纸。
    final saturation = hsl.saturation.clamp(0.64, 1.0);
    final lightness = hsl.lightness.clamp(0.20, 0.30);
    return hsl.withSaturation(saturation).withLightness(lightness).toColor();
  }

  /// 浅色页面底色：深一档的封面色（不是白底刷一点色），压到能看清黑字为止。
  Color get lightSurface =>
      Color.lerp(seed, const Color(0xFFF7F7F7), 0.46) ?? const Color(0xFFF7F7F7);

  /// 浅色页面里的卡片 / 列表底：比背景亮一档，层次还在。
  Color get lightCard => Color.lerp(seed, Colors.white, 0.60)!;

  /// 深色页面底色：更浓的封面色压在黑上。
  Color get darkSurface => Color.lerp(seed, const Color(0xFF050508), 0.55) ?? Colors.black;

  /// 深色页面里的卡片 / 列表底。
  Color get darkCard => Color.lerp(seed, const Color(0xFF0B0B10), 0.72)!;

  /// 浅色模式下的次级容器（标签底色 / 选中态底色）：明显吃封面色。
  Color get lightContainer => Color.lerp(seed, Colors.white, 0.40)!;

  /// 深色模式下的次级容器。
  Color get darkContainer => Color.lerp(seed, Colors.black, 0.40)!;
}
