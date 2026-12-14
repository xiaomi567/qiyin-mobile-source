import 'package:flutter/material.dart';

/// 通用「整页拉起」转场：新页面像一张圆角卡片从屏幕底部整块升上来。
///
/// 用在哪：播放页（从迷你条拉起）、播放队列（从播放页拉起）。
/// 视觉与手感：
///  - 进：360ms easeOutQuint，顶部圆角由 [radius] 收到 0，下层压暗；
///  - 退：280ms easeInCubic，同一段动画倒放，落回原位；
///  - 压暗取三角波（起止都是 0、中段最深），点开不会闪黑、收起不会跳变。
///
/// 开销：只做 translate + 一个圆角裁剪，都是合成层变换，不逐帧重绘内容；
/// opaque:true 保证动画结束后下层整棵树（含玻璃模糊）不再合成。
Route<T> slideUpRoute<T>(
  WidgetBuilder builder, {
  Duration enter = const Duration(milliseconds: 360),
  Duration exit = const Duration(milliseconds: 280),
  double radius = 28,
  Color background = const Color(0xFF07070A),
  Color barrier = Colors.transparent,
}) {
  return PageRouteBuilder<T>(
    opaque: true,
    // barrier 必须透明：设成黑色的话，页面还没盖住的那条缝里看到的是纯黑，
    // 上滑就变成「从黑里冒出来」，看不到底下那层页面。
    barrierColor: barrier,
    transitionDuration: enter,
    reverseTransitionDuration: exit,
    pageBuilder: (context, animation, secondary) =>
        ColoredBox(color: background, child: builder(context)),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutQuint,
        reverseCurve: Curves.easeInCubic,
      );
      final height = MediaQuery.of(context).size.height;
      return AnimatedBuilder(
        animation: curved,
        child: child,
        builder: (context, child) {
          final t = curved.value.clamp(0.0, 1.0);
          final scrim = 0.30 * (t < 0.5 ? t * 2 : (1 - t) * 2);
          return Stack(
            children: [
              if (t < 0.999 && t > 0.001)
                Positioned.fill(
                  child: IgnorePointer(
                    child: ColoredBox(color: Colors.black.withOpacity(scrim)),
                  ),
                ),
              Positioned.fill(
                child: ClipRRect(
                  borderRadius: BorderRadius.vertical(
                    top: Radius.circular(radius * (1 - t)),
                  ),
                  child: Transform.translate(
                    offset: Offset(0, height * (1 - t)),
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
