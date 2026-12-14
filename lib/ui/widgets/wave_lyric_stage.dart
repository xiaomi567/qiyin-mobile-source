import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../services/lyric_service.dart';

/// 光波：横屏专属歌词舞台。
///
/// 视觉参照：整屏跟随封面自动取色；左侧一组大同心圆光波、右侧一组小光波；
/// 歌词逐字弹出（放大 → 模糊 → 归位），旧行淡出下坠。
class WaveLyricStage extends StatefulWidget {
  const WaveLyricStage({
    super.key,
    required this.accent,
    required this.lines,
    required this.index,
    required this.lyricScale,
    required this.playing,
  });

  final Color accent;
  final List<LyricLine> lines;
  final int index;
  final double lyricScale;
  final bool playing;

  @override
  State<WaveLyricStage> createState() => _WaveLyricStageState();
}

class _WaveLyricStageState extends State<WaveLyricStage>
    with TickerProviderStateMixin {
  /// 光波扩散循环
  late final AnimationController _c;

  /// 逐字弹出：每换一行从头跑一次
  late final AnimationController _pop;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 6),
    );
    _pop = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 760),
      value: 1,
    );
    // 光波扩散以前是 6 秒无限循环：整屏 CustomPaint 每帧重绘，
    // 叠加 60fps 的圆环 + 模糊，播放页长时间停留时就是持续掉帧 / 发热。
    // 现在保留静态光波（跑一遍停住），不再占帧。
    _c.value = 0.35;
  }

  @override
  void didUpdateWidget(covariant WaveLyricStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 不再随播放状态启停动画（静态画面），换行也不跑逐字弹出。
  }

  @override
  void dispose() {
    _pop.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 静态层：底色 + 左右光心亮斑（只随取色/尺寸变化重绘）
          CustomPaint(
            painter: _BackdropPainter(accent: widget.accent),
            isComplex: true,
          ),
          // 静态圆环：只画一次，不再注册帧回调
          CustomPaint(
            painter: _RipplePainter(t: _c.value, accent: widget.accent),
            isComplex: true,
          ),
          Center(child: _lyrics()),
        ],
      ),
    );
  }

  Widget _lyrics() {
    final all = widget.lines;
    final base = widget.index < 0 ? 0 : widget.index;
    final scale = widget.lyricScale;
    // 歌词颜色跟随背景取色：底色偏亮用同色系深色，深水底用提亮的同色
    final bgTone = _water(widget.accent, l: 0.42);
    final onLight = bgTone.computeLuminance() > 0.45;
    // 直接用封面主色系：绿封面→绿歌词、橙封面→橙歌词；
    // 仅按底色明暗微调，保证与水面有层次又不跑色。
    final fg = onLight
        ? Color.lerp(widget.accent, Colors.black, 0.22)!
        : Color.lerp(widget.accent, Colors.white, 0.62)!;
    final shadowColor = onLight
        ? Colors.white.withValues(alpha: 0.30)
        : Colors.black.withValues(alpha: 0.38);
    final active = (base >= 0 && base < all.length) ? all[base].text : '';
    final prev = (base - 1 >= 0 && base - 1 < all.length)
        ? all[base - 1].text
        : '';
    final next = (base + 1 >= 0 && base + 1 < all.length)
        ? all[base + 1].text
        : '';

    final activeStyle = TextStyle(
      color: fg,
      fontSize: 30 * scale,
      fontWeight: FontWeight.w700,
      height: 1.25,
      letterSpacing: 0.6,
      shadows: [
        Shadow(color: shadowColor, blurRadius: 18, offset: const Offset(0, 3)),
      ],
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          prev,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: fg.withValues(alpha: 0.30),
            fontSize: 15 * scale,
            fontWeight: FontWeight.w500,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 10),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 300),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, anim) => FadeTransition(
            opacity: anim,
            // 新行从下方浮入，旧行反向播放即向下坠出
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.16),
                end: Offset.zero,
              ).animate(anim),
              child: child,
            ),
          ),
          child: KeyedSubtree(
            key: ValueKey<String>(active),
            child: _popLine(active, activeStyle),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          next,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: fg.withValues(alpha: 0.34),
            fontSize: 15 * scale,
            fontWeight: FontWeight.w500,
            height: 1.4,
          ),
        ),
      ],
    );
  }

  /// 逐字弹出：每个字依次从「更大、略低、带模糊」的状态收缩归位，
  /// 并保留一层淡残影，做出视频里那种字块飞入的动势。
  Widget _popLine(String text, TextStyle style) {
    final chars = text.characters.toList(growable: false);
    if (chars.isEmpty) return const SizedBox.shrink();

    // _pop 固定为 1（不做逐字动画）：直接给静态整行，不注册监听。
    if (_pop.value >= 1) {
      return Text(
        text,
        maxLines: 2,
        textAlign: TextAlign.center,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }

    return AnimatedBuilder(
      animation: _pop,
      builder: (context, _) {
        final p = _pop.value;
        if (p >= 1) {
          // 动画结束：直接输出静态整行，避免每帧重建
          return Text(
            text,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: style,
          );
        }
        final n = chars.length;
        // 单字动画占整段的比例；剩余时间平摊成逐字错峰
        const span = 0.62;
        final step = n <= 1 ? 0.0 : (1 - span) / (n - 1);
        final children = <Widget>[];
        for (var i = 0; i < n; i++) {
          final raw = ((p - i * step) / span).clamp(0.0, 1.0);
          final t = Curves.easeOutCubic.transform(raw);
          final flying = raw > 0 && raw < 1;
          final dy = (1 - t) * 26;
          final sc = 1.0 + (1 - t) * 0.40;
          final blur = flying ? (1 - t) * 5.0 : 0.0;

          // 残影：用文字阴影做向下拖尾，随归位逐渐消失（不改变排版）
          final charStyle = flying
              ? style.copyWith(
                  shadows: <Shadow>[
                    ...?style.shadows,
                    Shadow(
                      color: style.color!.withValues(alpha: 0.22 * (1 - t)),
                      blurRadius: 8 + 10 * (1 - t),
                      offset: Offset(0, 6 + 10 * (1 - t)),
                    ),
                  ],
                )
              : style;

          Widget ch = Text(chars[i], style: charStyle);
          if (blur > 0.08) {
            ch = ImageFiltered(
              imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
              child: ch,
            );
          }
          children.add(Opacity(
            opacity: t.clamp(0.0, 1.0),
            child: Transform.translate(
              offset: Offset(0, dy),
              child: Transform.scale(scale: sc, child: ch),
            ),
          ));
        }
        return Row(mainAxisSize: MainAxisSize.min, children: children);
      },
    );
  }
}

/// 把一个取色结果压成「偏深、够艳」的水色：
/// 饱和度拉满、亮度按层压下去，得到深水底 + 亮水心的层次，
/// 而不是往白色里兑（兑白会发灰发粉，出不来水感）。
Color _water(Color c, {required double l, double s = 1.0}) {
  final hsl = HSLColor.fromColor(c);
  // 灰白发白的封面本身没有明确色相，反向保留一点原饱和度，避免整屏死灰
  final base = hsl.saturation < 0.14 ? hsl.saturation * 2.4 : 1.0;
  return hsl
      .withSaturation((base * s).clamp(0.0, 1.0))
      .withLightness(l.clamp(0.0, 1.0))
      .toColor();
}

class _BackdropPainter extends CustomPainter {
  _BackdropPainter({required this.accent});

  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final rect = Offset.zero & size;

    // 五层水色：深水底 → 中水 → 水体 → 亮水心
    final abyss = _water(accent, l: 0.08);
    final deep = _water(accent, l: 0.20);
    final body = _water(accent, l: 0.40);
    final light = _water(accent, l: 0.57, s: 0.96);

    // 底色：斜向水带，中间亮、两侧沉，颜色饱和度高，接近真实水面
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, 0),
          Offset(w, h),
          <Color>[abyss, deep, body, light, body, deep, abyss],
          const <double>[0.0, 0.14, 0.33, 0.5, 0.67, 0.86, 1.0],
        ),
    );

    // 左侧大光心亮斑 + 右侧小光心亮斑（静态）
    for (final spec in _glowSpecs(w, h)) {
      canvas.drawRect(
        rect,
        Paint()
          ..shader = ui.Gradient.radial(
            spec.center,
            spec.radius,
            <Color>[
              Color.lerp(Colors.white, light, 0.30)!
                  .withValues(alpha: spec.alpha * 0.86),
              light.withValues(alpha: spec.alpha * 0.62),
              body.withValues(alpha: spec.alpha * 0.18),
              Colors.transparent,
            ],
            const <double>[0.0, 0.30, 0.66, 1.0],
          ),
      );
    }

    // 四角暗角：把边缘压深，中间的水色才显得通透发亮
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.radial(
          Offset(w * 0.5, h * 0.5),
          size.longestSide * 0.72,
          <Color>[
            Colors.transparent,
            Colors.transparent,
            abyss.withValues(alpha: 0.72),
          ],
          const <double>[0.0, 0.46, 1.0],
        ),
    );
  }

  @override
  bool shouldRepaint(covariant _BackdropPainter old) => old.accent != accent;
}

/// 左右光波参数：左边一组明显更大，右边一组收小。
class _GlowSpec {
  const _GlowSpec({
    required this.center,
    required this.radius,
    required this.rings,
    required this.maxStroke,
    required this.alpha,
  });

  final Offset center;
  final double radius;
  final int rings;
  final double maxStroke;
  final double alpha;
}

List<_GlowSpec> _glowSpecs(double w, double h) => <_GlowSpec>[
      _GlowSpec(
        center: Offset(-w * 0.07, h * 0.50),
        radius: h * 1.34,
        rings: 6,
        maxStroke: 30,
        alpha: 0.66,
      ),
      _GlowSpec(
        center: Offset(w * 1.04, h * 0.52),
        radius: h * 0.62,
        rings: 4,
        maxStroke: 16,
        alpha: 0.44,
      ),
    ];

class _RipplePainter extends CustomPainter {
  _RipplePainter({required this.t, required this.accent});

  final double t;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final paint = Paint()..style = PaintingStyle.stroke;
    // 水波是高光而不是纯白：带一点水色的亮环才像水面反光
    final crest = Color.lerp(Colors.white, _water(accent, l: 0.66, s: 0.9), 0.34)!;
    final trough = _water(accent, l: 0.16);

    // 左大右小的同心圆波：光心落在画面外缘，一圈圈向外扩散
    for (final spec in _glowSpecs(w, h)) {
      for (var i = 0; i < spec.rings; i++) {
        final p = (t + i / spec.rings) % 1.0;
        final a = 1 - p;
        final r = spec.radius * (0.06 + p * 0.94);
        // 波谷：宽而暗的一道，垫在亮环内侧，做出水体的厚度
        paint
          ..strokeWidth = 10 + a * spec.maxStroke * 1.6
          ..color = trough.withValues(alpha: a * spec.alpha * 0.20)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14);
        canvas.drawCircle(spec.center, r - 6 - a * 8, paint);
        // 波峰：亮环
        paint
          ..strokeWidth = 5 + a * spec.maxStroke
          ..color = crest.withValues(alpha: a * spec.alpha * 0.92)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8);
        canvas.drawCircle(spec.center, r, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _RipplePainter old) =>
      old.t != t || old.accent != accent;
}
