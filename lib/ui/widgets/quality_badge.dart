import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../models/music_quality.dart';

/// 歌曲音质小标签：Hi-Res（金）/ SQ 无损（深灰）/ HQ（浅灰）。
///
/// 只做描边款，宽度很小，放在歌名后面不会把标题挤没。
class QualityBadge extends StatelessWidget {
  const QualityBadge({
    super.key,
    required this.quality,
    this.compact = false,
    this.leading = false,
  });

  final LocalQuality quality;

  /// 二级列表（歌手/专辑详情）字号再小一点
  final bool compact;

  /// 作为一行的首元素（例如放在歌名下方那行）时，去掉左侧外边距。
  final bool leading;

  @override
  Widget build(BuildContext context) {
    if (!quality.visible) return const SizedBox.shrink();
    final colors = MiuixTheme.of(context).colors;
    final hiRes = quality == LocalQuality.hiRes;
    final fg = hiRes
        ? const Color(0xFFB9871F)
        : colors.onSurface.withValues(
            alpha: quality == LocalQuality.lossless ? 0.62 : 0.42,
          );
    return Container(
      margin: EdgeInsets.only(left: leading ? 0 : (compact ? 4 : 5)),
      padding: EdgeInsets.symmetric(horizontal: compact ? 3.2 : 3.8),
      height: compact ? 12.5 : 13.5,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(3),
        border: Border.all(
          color: hiRes
              ? const Color(0xFFD9AE55)
              : colors.onSurface.withValues(alpha: 0.16),
          width: 0.9,
        ),
      ),
      child: Text(
        quality.label,
        style: TextStyle(
          fontSize: compact ? 7.4 : 8,
          height: 1.0,
          letterSpacing: 0.1,
          fontWeight: FontWeight.w800,
          color: fg,
        ),
      ),
    );
  }
}
