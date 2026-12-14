import 'package:flutter/material.dart';

/// 昵称旁的会员身份标识。
///
/// - `forever` → 金色「永久会员」小徽章；
/// - `top`     → 「顶级永久会员」+ 皇冠（更大、更亮）。
///
/// 等级来自卡密服务端（`/api/license/check` 的 tier 字段），
/// 普通卡 / 体验卡传 `normal` 时不渲染任何内容。
class MemberBadge extends StatelessWidget {
  const MemberBadge({super.key, required this.tier, this.compact = false});

  final String tier;

  /// 紧凑模式：只显示图标 + 极短文字，用于设置页列表行。
  final bool compact;

  /// 免激活版本：权益照常全部解锁，但界面上不再出现「永久会员 / 顶级永久会员」
  /// 这类会员身份标识。改回 true 即恢复金色徽章展示。
  static const bool showIdentity = false;

  bool get _top => tier == 'top';
  bool get _forever => tier == 'forever';

  @override
  Widget build(BuildContext context) {
    if (!showIdentity) return const SizedBox.shrink();
    if (!_top && !_forever) return const SizedBox.shrink();

    final radius = BorderRadius.circular(_top ? 9 : 7);
    final colors = _top
        ? const [Color(0xFFFFE9A8), Color(0xFFFFB020), Color(0xFFE07800)]
        : const [Color(0xFFFFE7B0), Color(0xFFD9A441), Color(0xFFB47A17)];
    final fg = _top ? const Color(0xFF5A2A00) : const Color(0xFF4A3208);
    final fontSize = compact ? 9.5 : 10.5;

    return Container(
      padding: EdgeInsets.fromLTRB(
        _top ? 5 : 5,
        compact ? 1.5 : 2.5,
        _top ? 7 : 6,
        compact ? 1.5 : 2.5,
      ),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
        borderRadius: radius,
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.55),
          width: 0.8,
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFFFFB020).withValues(alpha: _top ? 0.45 : 0.28),
            blurRadius: _top ? 7 : 4,
            spreadRadius: _top ? 0.6 : 0,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_top)
            _CrownIcon(
              size: compact ? 10 : 12,
              color: fg,
            )
          else
            Icon(Icons.workspace_premium_rounded, size: compact ? 10 : 11, color: fg),
          const SizedBox(width: 3),
          Text(
            _top
                ? (compact ? '顶级' : '顶级永久会员')
                : (compact ? '永久' : '永久会员'),
            style: TextStyle(
              fontSize: fontSize,
              height: 1.15,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }
}

/// 小皇冠：纯路径绘制，避免依赖任何 emoji 字体。
class _CrownIcon extends StatelessWidget {
  const _CrownIcon({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(size, size * 0.82),
      painter: _CrownPainter(color),
    );
  }
}

class _CrownPainter extends CustomPainter {
  const _CrownPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final paint = Paint()
      ..color = color
      ..isAntiAlias = true
      ..style = PaintingStyle.fill;

    // 三个尖角 + 底座：一个闭合路径。
    final path = Path()
      ..moveTo(w * 0.06, h * 0.30)
      ..lineTo(w * 0.28, h * 0.52)
      ..lineTo(w * 0.50, h * 0.14)
      ..lineTo(w * 0.72, h * 0.52)
      ..lineTo(w * 0.94, h * 0.30)
      ..lineTo(w * 0.86, h * 0.80)
      ..lineTo(w * 0.14, h * 0.80)
      ..close();
    canvas.drawPath(path, paint);

    // 底座加一条细横线，让皇冠更有层次。
    canvas.drawRect(
      Rect.fromLTWH(w * 0.14, h * 0.84, w * 0.72, h * 0.14),
      paint,
    );

    // 三个尖顶小圆点。
    final dot = w * 0.095;
    for (final x in <double>[0.06, 0.50, 0.94]) {
      canvas.drawCircle(
        Offset(w * x, h * (x == 0.50 ? 0.14 : 0.30)),
        dot / 2,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_CrownPainter oldDelegate) => oldDelegate.color != color;
}
