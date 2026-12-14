import 'package:flutter/material.dart';

/// 固定页面底色（参考瓜子音乐那套「卡片浮在浅灰 / 深灰底上」的处理）。
///
/// 首页、我的音乐库、设置这三块不再跟着当前歌曲封面取色：封面千变万化，
/// 大块背景跟着变会显得脏、字也容易糊。这里给一套中性底色，
/// 让内容（封面、卡片、封面墙）自己出彩，页面本身保持稳定。
class GuaziTone {
  GuaziTone._();

  /// 浅色页面底：极浅冷灰，不是纯白，卡片才有浮起来的感觉。
  static const Color lightBg = Color(0xFFF4F5F7);

  /// 浅色卡片 / 列表底。
  static const Color lightCard = Color(0xFFFFFFFF);

  /// 浅色次级容器（标签、选中态）。
  static const Color lightContainer = Color(0xFFECEEF2);

  /// 深色页面底：接近纯黑的冷灰，比纯黑柔和一点。
  static const Color darkBg = Color(0xFF0F1012);

  /// 深色卡片 / 列表底。
  static const Color darkCard = Color(0xFF1A1B1E);

  /// 深色次级容器。
  static const Color darkContainer = Color(0xFF24262A);

  /// 分隔线 / 描边。
  static Color line(Brightness b) => b == Brightness.dark
      ? const Color(0xFF2A2C31)
      : const Color(0xFFE4E6EB);
}
