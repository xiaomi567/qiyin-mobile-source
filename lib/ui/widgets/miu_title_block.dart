import 'package:flutter/material.dart';

/// 栖音自有页头：图标徽章 + 标题 + 小字副标，装在一块很淡的玻璃卡里。
///
/// 和之前那套「超大号英文+粗黑中文」的排版不同：标题只有 19~20sp，
/// 视觉重心放在左边的渐变小方块和右上角的操作按钮上，
/// 四个页面（发现 / 本地音乐 / 音乐库 / 设置）共用同一节奏，
/// 一眼就是同一个 App，而不是各页各写一套。
class MiuTitleBlock extends StatelessWidget {
  const MiuTitleBlock({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.tint,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color? tint;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = tint ?? scheme.primary;
    final dark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 9, 12, 9),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            accent.withValues(alpha: dark ? 0.16 : 0.10),
            scheme.surface.withValues(alpha: dark ? 0.04 : 0.55),
          ],
        ),
        border: Border.all(
          color: accent.withValues(alpha: dark ? 0.22 : 0.14),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(11),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [accent, accent.withValues(alpha: 0.55)],
              ),
              boxShadow: [
                BoxShadow(
                  color: accent.withValues(alpha: 0.35),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Icon(icon, size: 19, color: Colors.white),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 19,
                  height: 1.15,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.2,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 1.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                ),
              ),
            ],
          ),
          if (trailing != null) ...[
            const SizedBox(width: 10),
            trailing!,
          ],
        ],
      ),
    );
  }
}
