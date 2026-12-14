import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../platform/adaptive.dart';
import '../../platform/focus_kit.dart';
import 'nav_spec.dart';

/// 侧边导航（平板 / TV / 桌面共用，只换尺寸）。
class NavRail extends StatelessWidget {
  const NavRail({
    super.key,
    required this.index,
    required this.onSelect,
    required this.width,
    this.iconSize = 24,
    this.labelSize = 11,
    this.showLabels = true,
    this.showBrand = false,
    this.brand = '栖音',
    this.trailing,
  });

  final int index;
  final ValueChanged<int> onSelect;
  final double width;
  final double iconSize;
  final double labelSize;
  final bool showLabels;
  final bool showBrand;
  final String brand;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: width,
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.65),
        border: Border(
          right: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
      ),
      child: SafeArea(
        right: false,
        child: Column(
          children: [
            if (showBrand)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 18),
                child: Text(
                  brand,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: scheme.onSurface,
                    letterSpacing: 1,
                  ),
                ),
              )
            else
              const SizedBox(height: 12),
            for (var i = 0; i < kNavSpecs.length; i++)
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: showLabels ? 4 : 2,
                ),
                child: TvFocusable(
                  radius: 16,
                  autofocus: i == 0,
                  onTap: () => onSelect(i),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    height: showLabels ? 66 : 54,
                    decoration: BoxDecoration(
                      color: index == i
                          ? scheme.primary.withValues(alpha: 0.14)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          index == i
                              ? kNavSpecs[i].activeIcon
                              : kNavSpecs[i].icon,
                          size: iconSize,
                          color: index == i
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                        if (showLabels) ...[
                          const SizedBox(height: 3),
                          Text(
                            kNavSpecs[i].label,
                            style: TextStyle(
                              fontSize: labelSize,
                              color: index == i
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                              fontWeight: index == i
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            const Spacer(),
            if (trailing != null) trailing!,
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

/// 底部导航条（手机 / 窄平板用），可带毛玻璃。
class BottomDock extends StatelessWidget {
  const BottomDock({
    super.key,
    required this.index,
    required this.onSelect,
    this.height = 52,
    this.iconSize = 24,
    this.showLabels = false,
    this.bottomInset = 0,
    this.showBlur = true,
    this.extra,
  });

  final int index;
  final ValueChanged<int> onSelect;
  final double height;
  final double iconSize;
  final bool showLabels;
  final double bottomInset;
  final bool showBlur;

  /// 放在导航行上方的内容（如播放栏）。
  final Widget? extra;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    const radius = BorderRadius.vertical(top: Radius.circular(22));
    return ClipRRect(
      borderRadius: radius,
      child: Stack(
        children: [
          if (showBlur)
            Positioned.fill(
              child: RepaintBoundary(
                // grouped：有 BackdropGroup 祖先时复用同一份背景快照，
                // 没有时自动退化为普通 BackdropFilter，行为一致但更省。
                child: BackdropFilter.grouped(
                  filter: ImageFilter.blur(sigmaX: 9, sigmaY: 9),
                  child: ColoredBox(
                    color: (dark ? Colors.black : Colors.white).withValues(
                      alpha: dark ? 0.62 : 0.72,
                    ),
                  ),
                ),
              ),
            )
          else
            Positioned.fill(child: ColoredBox(color: scheme.surface)),
          Padding(
            padding: EdgeInsets.only(bottom: bottomInset),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (extra != null) extra!,
                SizedBox(
                  height: height,
                  child: Row(
                    children: [
                      for (var i = 0; i < kNavSpecs.length; i++)
                        Expanded(
                          child: TvFocusable(
                            radius: 14,
                            onTap: () => onSelect(i),
                            child: Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    index == i
                                        ? kNavSpecs[i].activeIcon
                                        : kNavSpecs[i].icon,
                                    size: iconSize,
                                    color: index == i
                                        ? scheme.primary
                                        : scheme.onSurfaceVariant,
                                  ),
                                  if (showLabels)
                                    Text(
                                      kNavSpecs[i].shortLabel,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: index == i
                                            ? scheme.primary
                                            : scheme.onSurfaceVariant,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 大屏顶部标题栏（桌面 / 平板两栏模式）。
class ShellHeader extends StatelessWidget {
  const ShellHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final a = Adaptive.of(context);
    return Container(
      height: 52,
      padding: EdgeInsets.symmetric(horizontal: a.padding),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.25),
          ),
        ),
      ),
      child: Row(
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(width: 10),
            Text(
              subtitle!,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
          const Spacer(),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}
