import 'package:flutter/material.dart';

/// iOS 原生「模态整页呈现」转场（UIKit modal present）。
///
/// 用在哪：播放页进出（迷你条 → 播放页）。所有播放页皮肤共用这一套路由，
/// 皮肤内部怎么画都不影响转场，因此「经典 / Apple Music / 流光 / 光波 /
/// 澄光」拿到的进出动画完全一致。
///
/// 对齐的 iOS 参数（不是随便拍的）：
///  - 进 500ms、出 380ms（UIKit 全屏 modal 的默认节奏）；
///  - 曲线用 iOS 那两条 CAMediaTimingFunction：
///    进 `cubic-bezier(.32,.72,0,1)`（起步快、尾巴长），
///    出 `cubic-bezier(.40,0,1,1)`（起步慢、末端收得干脆）；
///  - 整页从屏幕下沿整块推上来，顶部带 14 的圆角 + 投影，落到顶时圆角收到 0；
///  - 底下那层（首页 / 歌单）在推进过程中被压暗，iOS 的遮罩是「渐入到
///    约 1/4 黑」而不是一上来就黑一片。
///
/// 开销：动画期间只有 translate + 一次圆角裁剪 + 一层半透明色，
/// 都是合成层变换，不重绘内容；t 到 1 后整块裁剪 / 投影 / 遮罩全部摘掉，
/// 静止时和普通全屏页面一模一样（没有常驻 BackdropFilter，也没有常驻
/// ClipRect）。
Route<T> iosModalRoute<T>(
  WidgetBuilder builder, {
  Duration enter = const Duration(milliseconds: 500),
  Duration exit = const Duration(milliseconds: 380),
  double radius = 14,
  Color background = const Color(0xFF07070A),
}) {
  return PageRouteBuilder<T>(
    opaque: true,
    barrierColor: Colors.transparent,
    transitionDuration: enter,
    reverseTransitionDuration: exit,
    pageBuilder: (context, animation, secondary) =>
        ColoredBox(color: background, child: builder(context)),
    transitionsBuilder: _iosModalTransition(radius: radius),
  );
}

const Curve _iosPresentCurve = Cubic(0.32, 0.72, 0.0, 1.0);
const Curve _iosDismissCurve = Cubic(0.40, 0.0, 1.0, 1.0);

typedef _ModalTransition = Widget Function(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  Widget child,
);

_ModalTransition _iosModalTransition({required double radius}) {
  return (context, animation, secondaryAnimation, child) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: _iosPresentCurve,
      reverseCurve: _iosDismissCurve,
    );
    return AnimatedBuilder(
      animation: curved,
      // child 传进去：页面子树只构建一次，动画每帧只重算外面这层变换。
      child: child,
      builder: (context, child) {
        final t = curved.value.clamp(0.0, 1.0);
        // 静止态：直接把页面交回去，不留任何裁剪 / 遮罩层。
        if (t >= 0.999) return child!;

        final height = MediaQuery.sizeOf(context).height;
        final dy = height * (1 - t);
        final r = radius * (1 - t);

        return Stack(
          children: [
            // 底下那层压暗：跟着进度渐入，iOS 的 modal 遮罩大概 0.25 黑。
            if (t > 0.001)
              Positioned.fill(
                child: IgnorePointer(
                  child: ColoredBox(
                    color: Colors.black.withOpacity(0.25 * t),
                  ),
                ),
              ),
            // 顺序很关键：先位移，再投影，最后裁圆角——投影画在裁剪层外面，
            // 不会被自己的 ClipRRect 削掉。
            Positioned.fill(
              child: Transform.translate(
                offset: Offset(0, dy),
                child: DecoratedBox(
                  // 顶部投影：页面还在下面时才有，落到位就没了，
                  // 这样「盖上来」的层次感来自阴影本身而不是黑边。
                  decoration: BoxDecoration(
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.45 * (1 - t)),
                        blurRadius: 24,
                        spreadRadius: -2,
                        offset: const Offset(0, -6),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(r),
                    ),
                    child: child,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  };
}
