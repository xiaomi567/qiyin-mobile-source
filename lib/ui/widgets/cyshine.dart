import 'dart:ui';

import 'package:flutter/material.dart';

/// CyShineMusic 风格设计系统（Material 3 Expressive + 玻璃胶囊）。
///
/// 只给「手机版外壳页」用：首页、本地音乐、音乐库、设置里的通用件。
/// 底栏（_FloatingDock）与迷你播放条（MiniPlayer）**不引用**这里的任何组件，
/// 保持原样不动。
///
/// 颜色不写死：表面色按当前明暗自适应；强调色用 [accent] 传进来（默认取
/// 主题 primary，即栖音「跟随封面取色」的那颗种子），这样换歌时整站仍会变色。
class Cs {
  const Cs._();

  // ---- 品牌强调色（默认蓝，和栖音 brandBlue 一致）----
  static const Color brand = Color(0xFF3482FF);

  // ---- 圆角（M3 Expressive 大圆角）----
  static const double rCard = 20;
  static const double rBig = 26;
  static const double rSheet = 30;
  static const double rPill = 999;

  // ---- 动效 ----
  static const Curve emphasized = Cubic(0.2, 0, 0, 1);
  static const Duration fast = Duration(milliseconds: 160);
  static const Duration medium = Duration(milliseconds: 280);

  /// 当前上下文里的强调色：优先用传入的（封面取色），回落到品牌蓝。
  static Color accent(BuildContext context, [Color? override]) {
    if (override != null) return override;
    try {
      return Theme.of(context).colorScheme.primary;
    } catch (_) {
      return brand;
    }
  }

  static bool dark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;

  /// 玻璃填充：深色下一层极淡白，浅色下一层极淡黑（都靠模糊出层次）。
  static Color glassFill(BuildContext context) => dark(context)
      ? Colors.white.withValues(alpha: 0.055)
      : Colors.white.withValues(alpha: 0.72);

  static Color glassBorder(BuildContext context) => dark(context)
      ? Colors.white.withValues(alpha: 0.09)
      : Colors.black.withValues(alpha: 0.06);

  static LinearGradient brandGradient(Color c) => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [c, Color.lerp(c, const Color(0xFF2AC8E0), 0.55) ?? c],
      );

  /// 由强调色生成「顶部染一点、向下渐深」的背景渐变。
  static LinearGradient backdropGradient(BuildContext context, Color c) {
    if (dark(context)) {
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color.alphaBlend(c.withValues(alpha: 0.10), const Color(0xFF0C0C0E)),
          const Color(0xFF0C0C0E),
          const Color(0xFF08080A),
        ],
        stops: const [0, 0.42, 1],
      );
    }
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Color.alphaBlend(c.withValues(alpha: 0.08), const Color(0xFFF4F5F7)),
        const Color(0xFFF4F5F7),
        const Color(0xFFEDEFF2),
      ],
      stops: const [0, 0.45, 1],
    );
  }
}

/// 全屏背景：顶部一团强调色光晕 + 竖向渐变，铺在所有外壳页最底层。
/// 可直接用 `CsBackdrop()` 当背景层，也可 `CsBackdrop(child: 内容)` 包裹。
class CsBackdrop extends StatelessWidget {
  const CsBackdrop({super.key, this.tint, this.child});

  final Color? tint;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final c = tint ?? Cs.accent(context);
    // RepaintBoundary：滚动列表重绘时不会带着背景一起重画（低端机省一大截）。
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(gradient: Cs.backdropGradient(context, c)),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned(
              top: -140,
              left: -80,
              child: _Blob(color: c.withValues(alpha: 0.16), size: 320),
            ),
            Positioned(
              top: 120,
              right: -120,
              child: _Blob(
                color: const Color(0xFF2AC8E0).withValues(alpha: 0.10),
                size: 300,
              ),
            ),
            if (child != null) child!,
          ],
        ),
      ),
    );
  }
}

class _Blob extends StatelessWidget {
  const _Blob({required this.color, required this.size});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: 60, sigmaY: 60),
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
      ),
    );
  }
}

/// 毛玻璃容器：半透明底 + 模糊 + 细边。
class CsGlass extends StatelessWidget {
  const CsGlass({
    super.key,
    required this.child,
    this.radius = Cs.rCard,
    this.padding = EdgeInsets.zero,
    this.blur = 18,
    this.fill,
    this.border,
    this.width,
    this.height,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final double blur;
  final Color? fill;
  final Color? border;
  final double? width;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    return ClipRRect(
      borderRadius: r,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Container(
          width: width,
          height: height,
          padding: padding,
          decoration: BoxDecoration(
            color: fill ?? Cs.glassFill(context),
            borderRadius: r,
            border: Border.all(color: border ?? Cs.glassBorder(context), width: 1),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// 轻量半透明卡片（**不使用模糊**）：用在滚动列表里。
///
/// 列表里大量放 BackdropFilter（毛玻璃模糊）是低端机掉帧的头号原因，
/// 这里用「半透明填充 + 细边 + 大圆角」做出玻璃观感，但没有逐帧模糊开销。
class CsSurface extends StatelessWidget {
  const CsSurface({
    super.key,
    required this.child,
    this.radius = Cs.rCard,
    this.padding = EdgeInsets.zero,
    this.fill,
    this.border,
    this.width,
    this.height,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Color? fill;
  final Color? border;
  final double? width;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    return Container(
      width: width,
      height: height,
      padding: padding,
      decoration: BoxDecoration(
        color: fill ?? Cs.glassFill(context),
        borderRadius: r,
        border: Border.all(color: border ?? Cs.glassBorder(context), width: 1),
      ),
      child: child,
    );
  }
}

/// 通用可点击卡片（玻璃底 + 轻缩放反馈）。
class CsCard extends StatefulWidget {
  const CsCard({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.padding = const EdgeInsets.all(16),
    this.radius = Cs.rCard,
    this.fill,
    this.border,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? fill;
  final Color? border;

  @override
  State<CsCard> createState() => _CsCardState();
}

class _CsCardState extends State<CsCard> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    // 列表卡片统一走 CsSurface（无 BackdropFilter 逐帧模糊），
    // 保证大量卡片滚动时不掉帧；玻璃观感由半透明填充 + 细边 + 大圆角实现。
    final card = CsSurface(
      radius: widget.radius,
      padding: widget.padding,
      fill: widget.fill,
      border: widget.border,
      child: widget.child,
    );
    if (widget.onTap == null && widget.onLongPress == null) return card;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTapUp: (_) => setState(() => _down = false),
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: _down ? 0.975 : 1,
        duration: Cs.fast,
        curve: Cs.emphasized,
        child: card,
      ),
    );
  }
}

/// 段落标题：左侧强调图标 + 主标题 + 可选副标题，右侧可选尾部。
class CsSectionTitle extends StatelessWidget {
  const CsSectionTitle(
    this.title, {
    super.key,
    this.sub,
    this.icon,
    this.trailing,
    this.tint,
  });

  final String title;
  final String? sub;
  final IconData? icon;
  final Widget? trailing;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final c = Cs.accent(context, tint);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final onVar = Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 22, 4, 12),
      child: Row(
        children: [
          if (icon != null) ...[
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: c.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(icon, size: 17, color: c),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.1,
                  ),
                ),
                if (sub != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    sub!,
                    style: TextStyle(
                      color: onVar,
                      fontSize: 11.5,
                      height: 1.2,
                        letterSpacing: 1.0,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// 胶囊按钮（实心渐变 / 描边两种）。
class CsPill extends StatelessWidget {
  const CsPill({
    super.key,
    required this.text,
    this.icon,
    this.onTap,
    this.filled = true,
    this.height = 42,
    this.expand = false,
  });

  final String text;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool filled;
  final double height;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final c = Cs.accent(context);
    final fg = filled ? const Color(0xFF06251B) : Theme.of(context).colorScheme.onSurface;
    final child = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 17, color: fg),
          const SizedBox(width: 7),
        ],
        Text(
          text,
          style: TextStyle(color: fg, fontSize: 13.5, fontWeight: FontWeight.w700),
        ),
      ],
    );
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: Cs.fast,
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        decoration: BoxDecoration(
          gradient: filled ? Cs.brandGradient(c) : null,
          color: filled ? null : Cs.glassFill(context),
          borderRadius: BorderRadius.circular(Cs.rPill),
          border: filled ? null : Border.all(color: Cs.glassBorder(context)),
          boxShadow: filled
              ? [
                  BoxShadow(
                    color: c.withValues(alpha: 0.28),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ]
              : null,
        ),
        child: child,
      ),
    );
  }
}

/// 统一空 / 错误态。
class CsEmpty extends StatelessWidget {
  const CsEmpty({
    super.key,
    required this.icon,
    required this.title,
    this.sub,
    this.action,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String? sub;
  final String? action;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = Cs.accent(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final onVar = Theme.of(context).colorScheme.onSurfaceVariant;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                color: Cs.glassFill(context),
                shape: BoxShape.circle,
                border: Border.all(color: Cs.glassBorder(context)),
              ),
              child: Icon(icon, size: 34, color: c),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(color: onSurface, fontSize: 16, fontWeight: FontWeight.w700),
            ),
            if (sub != null) ...[
              const SizedBox(height: 8),
              Text(
                sub!,
                textAlign: TextAlign.center,
                style: TextStyle(color: onVar, fontSize: 12.5, height: 1.45),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: 20),
              CsPill(text: action!, icon: Icons.refresh_rounded, onTap: onTap),
            ],
          ],
        ),
      ),
    );
  }
}
