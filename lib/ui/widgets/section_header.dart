import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

/// 统一的分组标题：左侧一条主色细竖条 + 小号加粗标签，
/// 比默认的 MiuixSmallTitle 更紧凑、层次更清晰。
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 7),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 13,
            decoration: BoxDecoration(
              color: colors.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            text,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
        ],
      ),
    );
  }
}
