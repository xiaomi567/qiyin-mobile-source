import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 流光背景：5 条正弦波带 + 发光曲线，跟着频谱律动。
///
/// 与原生锁屏的 AuroraView 用同一套参数（band 数 / 频率 / 基线的比例一致），
/// 所以从流光锁屏上滑进 App 时，画面是接着动的 —— 一镜到底。
class AuroraFlow extends StatefulWidget {
  const AuroraFlow({
    super.key,
    this.intensity = 1,
    this.dimTop = true,
    this.dimBottom = true,
    this.opacity = 1,
    this.dark = true,
  });

  /// 整体强度（1 = 标准；锁屏/播放页可以放大到 1.2）。
  final double intensity;

  final bool dimTop;
  final bool dimBottom;
  final double opacity;

  /// 深色沉浸（锁屏 / 深色播放页）还是浅色（流光皮肤的白底）。
  final bool dark;

  @override
  State<AuroraFlow> createState() => _AuroraFlowState();
}

class _AuroraFlowState extends State<AuroraFlow> {
  // 这里以前是一个「一小时一圈」的 AnimationController + setState，
  // 每帧重画整屏彩带（还叠加 VisualizerService 的音频电平监听）。
  // 播放页是全屏不透明页，这一层每帧重绘 = 持续 GPU / CPU 占用，
  // 也是「播放页掉帧、手机发热」的最大来源。
  // 现在改成静态渐变：不再注册帧回调，只在尺寸 / 主题变化时绘制一次。
  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Opacity(
        opacity: widget.opacity,
        child: CustomPaint(
          painter: _AuroraPainter(
            levels: const <double>[],
            t: 12.0,
            intensity: widget.intensity,
            dimTop: widget.dimTop,
            dimBottom: widget.dimBottom,
            dark: widget.dark,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _AuroraPainter extends CustomPainter {
  _AuroraPainter({
    required this.levels,
    required this.t,
    required this.intensity,
    required this.dimTop,
    required this.dimBottom,
    required this.dark,
  });

  final List<double> levels;
  final double t;
  final double intensity;
  final bool dimTop;
  final bool dimBottom;
  final bool dark;

  static const int bands = 5;
  static const List<double> speed = <double>[0.15, 0.21, 0.12, 0.26, 0.18];
  static const List<double> freq = <double>[1.05, 1.55, 0.8, 2.05, 1.3];
  static const List<double> base = <double>[0.26, 0.40, 0.54, 0.68, 0.82];
  static const List<Color> c0 = <Color>[
    Color(0xFF2E6BFF),
    Color(0xFF7B4DFF),
    Color(0xFF00C48C),
    Color(0xFFFF6A3D),
    Color(0xFF00A3FF),
  ];
  static const List<Color> c1 = <Color>[
    Color(0xFF00E5FF),
    Color(0xFFFF4FD8),
    Color(0xFF8BFF5A),
    Color(0xFFFFD166),
    Color(0xFFB388FF),
  ];

  double _beat(int i) => i < levels.length ? levels[i] : 0;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (w <= 0 || h <= 0) return;

    double e = 0;
    for (final v in levels) {
      e += v;
    }
    e = (e / 8).clamp(0.0, 1.0);

    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = dark ? const Color(0xFF06060B) : const Color(0xFFF7F7F9),
    );

    final fill = Paint()
      ..isAntiAlias = true
      ..maskFilter = const MaskFilter.blur(ui.BlurStyle.normal, 26);
    final glow = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..maskFilter = const MaskFilter.blur(ui.BlurStyle.normal, 9);

    for (var i = 0; i < bands; i++) {
      final lv = _beat(i);
      final amp = (0.030 + 0.085 * lv + 0.030 * e) * h * intensity;
      final y0 = base[i] * h;
      final f = freq[i];
      final ph = t * speed[i] * (0.55 + 1.9 * e + 0.5 * lv) * 6.0 + i * 1.7;

      final path = Path();
      final line = Path();
      const steps = 26;
      for (var s = 0; s <= steps; s++) {
        final x = w * s / steps;
        final u = s / steps;
        final y = y0 +
            amp * math.sin(2 * math.pi * (f * u) + ph) +
            amp * 0.42 * math.sin(2 * math.pi * (f * 1.9 * u) + ph * 1.7) +
            amp * 0.18 * math.sin(2 * math.pi * (f * 3.3 * u) + ph * 0.6);
        if (s == 0) {
          path.moveTo(0, y);
          line.moveTo(0, y);
        } else {
          path.lineTo(x, y);
          line.lineTo(x, y);
        }
      }
      path.lineTo(w, h);
      path.lineTo(0, h);
      path.close();

      fill.shader = ui.Gradient.linear(
        Offset(0, y0 - amp * 2.2),
        Offset(0, h),
        <Color>[c0[i], c1[i]],
      );
      final fillAlpha = dark
          ? ((0.16 + 0.34 * lv + 0.12 * e) * intensity)
          : ((0.07 + 0.16 * lv + 0.06 * e) * intensity);
      fill.color = Colors.white.withValues(
        alpha: fillAlpha.clamp(dark ? 0.10 : 0.05, dark ? 0.80 : 0.30),
      );
      canvas.drawPath(path, fill);

      final glowAlpha = dark
          ? ((0.30 + 0.62 * lv + 0.18 * e) * intensity)
          : ((0.20 + 0.34 * lv + 0.10 * e) * intensity);
      glow.color = c1[i].withValues(
        alpha: glowAlpha.clamp(dark ? 0.16 : 0.10, dark ? 0.92 : 0.45),
      );
      canvas.drawPath(line, glow);
    }

    // 上下压暗：让时钟 / 歌名 / 控件读得清
    if (dimTop) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, w, h * 0.26),
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(0, 0),
            Offset(0, h * 0.26),
            dark
                ? const <Color>[Color(0xCC06060B), Color(0x0006060B)]
                : const <Color>[Color(0xCCF7F7F9), Color(0x00F7F7F9)],
          ),
      );
    }
    if (dimBottom) {
      canvas.drawRect(
        Rect.fromLTWH(0, h * 0.62, w, h * 0.38),
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(0, h * 0.62),
            Offset(0, h),
            dark
                ? const <Color>[Color(0x0006060B), Color(0xE606060B)]
                : const <Color>[Color(0x00F7F7F9), Color(0xE6F7F7F9)],
          ),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _AuroraPainter old) =>
      old.t != t ||
      old.levels != levels ||
      old.intensity != intensity ||
      old.dark != dark;
}
