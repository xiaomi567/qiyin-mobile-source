import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 米字形（放射状短线）转圈加载。
///
/// 播放页「切下一首」时中间那颗按钮不再是圆环 Progress，而是这种
/// 十二根圆头短线绕中心旋转、带明暗拖尾的加载标（iOS / 汽水同款观感）。
///
/// 实现要点：
///  - 全部是用 canvas 画的短线，不依赖任何图片资源，任意尺寸都清晰；
///  - 整组线匀速旋转一圈 900ms，透明度按索引线性递减形成「拖尾」；
///  - 只在动画 tick 时重绘，静止时（不显示）不占任何帧。
class MiuSpinner extends StatefulWidget {
  const MiuSpinner({
    super.key,
    this.size = 30,
    this.color = Colors.white,
    this.turnsPerSecond = 1.05,
    this.strokeWidth,
  });

  /// 外接正方形边长（米字的外径 ≈ size）。
  final double size;

  /// 短线颜色，拖尾由透明度体现。
  final Color color;

  /// 每秒转多少圈。
  final double turnsPerSecond;

  /// 短线粗细，缺省按 [size] 自动推算。
  final double? strokeWidth;

  @override
  State<MiuSpinner> createState() => _MiuSpinnerState();
}

class _MiuSpinnerState extends State<MiuSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: Duration(
      milliseconds: (1000 / math.max(0.05, widget.turnsPerSecond)).round(),
    ),
  )..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (context, _) => CustomPaint(
            painter: _MiuSpinnerPainter(
              turns: _ctrl.value,
              color: widget.color,
              strokeWidth: widget.strokeWidth ?? widget.size * 0.105,
            ),
          ),
        ),
      ),
    );
  }
}

class _MiuSpinnerPainter extends CustomPainter {
  _MiuSpinnerPainter({
    required this.turns,
    required this.color,
    required this.strokeWidth,
  });

  final double turns;
  final Color color;
  final double strokeWidth;

  /// 十二根短线：360/12 = 30°，和参考视频里的「米字」一致。
  static const int _ticks = 12;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide / 2;
    // 短线长度占半径的 26%，内端留出 42% 的空心，中间不会糊成一团。
    final inner = radius * 0.44;
    final outer = radius * 0.94;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = strokeWidth;

    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(turns * 2 * math.pi);
    for (var i = 0; i < _ticks; i++) {
      final angle = i * (2 * math.pi / _ticks);
      // i = 0 最亮（旋转方向的头部），往后逐根变淡形成拖尾。
      final t = i / _ticks;
      final alpha = (0.92 - t * 0.78).clamp(0.12, 0.92);
      paint.color = color.withValues(alpha: alpha);
      final dx = math.cos(angle);
      final dy = math.sin(angle);
      canvas.drawLine(
        Offset(dx * inner, dy * inner),
        Offset(dx * outer, dy * outer),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MiuSpinnerPainter old) =>
      old.turns != turns ||
      old.color != color ||
      old.strokeWidth != strokeWidth;
}
