import 'package:flutter/material.dart';

import 'app_form.dart';

/// 各形态的尺寸 / 密度 / 交互参数集中在这里，
/// 页面只问「现在多大、要不要侧栏、文字放几倍」，不各写一套魔法数字。
class Adaptive {
  const Adaptive._({
    required this.form,
    required this.size,
    required this.padding,
    required this.textScale,
    required this.railWidth,
    required this.contentMaxWidth,
    required this.minTap,
  });

  final AppForm form;
  final Size size;

  /// 页面左右安全边距。
  final double padding;

  /// 相对手机版的字号倍率（TV 离得远、车机行驶中要 glanceable）。
  final double textScale;

  /// 侧边导航宽度，0 表示用底部导航。
  final double railWidth;

  /// 内容区最大宽度，超出后居中留白（平板 / 桌面不做「一条拉到 2K 宽的列表」）。
  final double contentMaxWidth;

  /// 最小可点击尺寸（车机 ≥ 72，符合行驶中盲操作）。
  final double minTap;

  /// 是否使用竖向侧栏导航。
  bool get verticalDock => railWidth > 0;

  /// 平板 / 桌面 / TV 的宽屏断点。
  bool get isWide => size.width >= 760;

  /// 两栏（列表 + 详情 / 播放面板）断点。
  bool get isTwoPane => size.width >= 1000;

  /// 列表网格列数：按最小卡片宽度算，避免大屏上一行只有一张卡。
  int columns(double minItemWidth) {
    final usable = (size.width - railWidth).clamp(320.0, contentMaxWidth);
    final n = (usable / minItemWidth).floor();
    return n.clamp(1, form == AppForm.tv ? 5 : 6);
  }

  /// 按形态缩放一段尺寸（间距、图标）。
  double s(double base) {
    switch (form) {
      case AppForm.tv:
        return base * 1.35;
      case AppForm.car:
        return base * 1.45;
      case AppForm.pad:
        return base * 1.1;
      default:
        return base;
    }
  }

  static Adaptive of(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final form = DeviceForm.current;
    switch (form) {
      case AppForm.pad:
        final wide = size.width >= 760;
        return Adaptive._(
          form: form,
          size: size,
          padding: wide ? 24 : 16,
          textScale: 1.02,
          railWidth: wide ? 92 : 0,
          contentMaxWidth: 1180,
          minTap: 48,
        );
      case AppForm.tv:
        return Adaptive._(
          form: form,
          size: size,
          padding: 36,
          textScale: 1.24,
          railWidth: 200,
          contentMaxWidth: 1680,
          minTap: 56,
        );
      case AppForm.car:
        return Adaptive._(
          form: form,
          size: size,
          padding: 28,
          textScale: 1.24,
          railWidth: size.width >= 1000 ? 96 : 0,
          contentMaxWidth: 1600,
          minTap: 72,
        );
      case AppForm.desktop:
        return Adaptive._(
          form: form,
          size: size,
          padding: 28,
          textScale: 1.0,
          railWidth: size.width >= 900 ? 208 : 0,
          contentMaxWidth: 1260,
          minTap: 40,
        );
      case AppForm.phone:
        return Adaptive._(
          form: form,
          size: size,
          padding: 16,
          textScale: 1.0,
          railWidth: 0,
          contentMaxWidth: 720,
          minTap: 44,
        );
    }
  }
}

/// 给整页套一层「按形态放大的字号 + 限宽居中」。
/// 复用的业务页面（主页 / 音乐库 / 播放页）不需要逐页改字号。
class AdaptivePage extends StatelessWidget {
  const AdaptivePage({
    super.key,
    required this.child,
    this.maxWidth,
    this.alignTop = true,
  });

  final Widget child;
  final double? maxWidth;
  final bool alignTop;

  @override
  Widget build(BuildContext context) {
    final a = Adaptive.of(context);
    Widget content = child;
    final w = maxWidth ?? a.contentMaxWidth;
    if (w > 0) {
      content = Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: w),
          child: content,
        ),
      );
    }
    return content;
  }
}

/// 统一的页面内边距（各形态不同）。
EdgeInsets pageInsets(BuildContext context) {
  final a = Adaptive.of(context);
  return EdgeInsets.symmetric(horizontal: a.padding);
}
