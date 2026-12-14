import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

/// TV 版配色：主题蓝。
///
/// 之前 TV 是「黑 + 墨绿」的暗底（#0B0F0D / #0F1712），客厅里看着发闷、
/// 和蓝色的高亮焦点也不搭。这里统一换成深海蓝：
/// 背景是自上而下加深的蓝黑渐变，右上 / 左下各一团蓝色辉光，
/// 卡片用半透明的蓝白叠加，焦点环与高亮统一用亮蓝。
class TvPalette {
  TvPalette._();

  // ── 背景 ──────────────────────────────────────────────
  static const Color bgTop = Color(0xFF0A1B36);
  static const Color bgMid = Color(0xFF061228);
  static const Color bgBottom = Color(0xFF03080F);

  // ── 表面 / 描边 ────────────────────────────────────────
  static const Color surface = Color(0xFF0B1A33);
  static const Color surfaceHi = Color(0xFF12264A);
  static const Color line = Color(0xFF1E3A61);

  // ── 主色 ──────────────────────────────────────────────
  static const Color blue = Color(0xFF5B9CFF);
  static const Color blueSoft = Color(0xFF9CC4FF);
  static const Color cyan = Color(0xFF57D3FF);

  // ── 文字 ──────────────────────────────────────────────
  static const Color text = Color(0xFFEAF2FF);
  static const Color textDim = Color(0xFF93ADD3);

  static const LinearGradient railGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFF0B1D3B), Color(0xFF050E1E)],
  );

  static const LinearGradient primaryGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF6FB0FF), Color(0xFF3E7BFF)],
  );

  /// TV 的 Material 配色：直接给定，不用 fromSeed 生成
  /// （生成出来的深色表面偏中性灰，蓝调会被冲淡）。
  static const ColorScheme scheme = ColorScheme.dark(
    primary: blue,
    onPrimary: Color(0xFF04122A),
    primaryContainer: Color(0xFF16345F),
    onPrimaryContainer: Color(0xFFD7E6FF),
    secondary: cyan,
    onSecondary: Color(0xFF02202B),
    secondaryContainer: Color(0xFF10394A),
    onSecondaryContainer: Color(0xFFCFF2FF),
    surface: surface,
    onSurface: text,
    onSurfaceVariant: textDim,
    surfaceContainerHighest: surfaceHi,
    outline: Color(0xFF3A5B8A),
    outlineVariant: line,
    error: Color(0xFFFF6B6B),
    onError: Color(0xFF2A0505),
  );

  /// Miuix 组件的深色配色。
  ///
  /// 默认的 `darkColorScheme()` 中性色是纯灰（#242424 / #434343），铺在蓝色
  /// 页面上会发土、发脏；这里把卡片 / 分隔线 / 次级容器全部换成蓝调，
  /// 设置页、列表页的卡片才会和整屏蓝底连成一片。
  static MiuixColors get miuixDark {
    final b = darkColorScheme();
    return MiuixColors(
      primary: blue,
      onPrimary: Colors.white,
      primaryVariant: const Color(0xFF3E7BFF),
      onPrimaryVariant: const Color(0xFF04122A),
      error: b.error,
      onError: b.onError,
      errorContainer: b.errorContainer,
      onErrorContainer: b.onErrorContainer,
      disabledPrimary: const Color(0xFF1D3B63),
      disabledOnPrimary: const Color(0xFF5D7BA6),
      disabledPrimaryButton: const Color(0xFF1D3B63),
      disabledOnPrimaryButton: const Color(0xFF5D7BA6),
      disabledPrimarySlider: const Color(0xFF2C4B76),
      primaryContainer: const Color(0xFF16345F),
      onPrimaryContainer: const Color(0xFFD7E6FF),
      secondary: cyan,
      onSecondary: const Color(0xFF02202B),
      secondaryVariant: const Color(0xFF123A4C),
      onSecondaryVariant: const Color(0xFFCFF2FF),
      disabledSecondary: const Color(0xFF1B3350),
      disabledOnSecondary: const Color(0xFF6E88AC),
      disabledSecondaryVariant: const Color(0xFF223C5C),
      disabledOnSecondaryVariant: const Color(0xFF6E88AC),
      secondaryContainer: const Color(0xFF12335F),
      onSecondaryContainer: const Color(0xFF9CC4FF),
      secondaryContainerVariant: const Color(0xFF1B3D6B),
      onSecondaryContainerVariant: const Color(0xFFC3DBFF),
      tertiaryContainer: const Color(0xFF16345F),
      onTertiaryContainer: const Color(0xFF8FBDFF),
      tertiaryContainerVariant: const Color(0xFF1B3D6B),
      background: bgMid,
      onBackground: text,
      onBackgroundVariant: textDim,
      surface: surface,
      onSurface: text,
      surfaceVariant: surfaceHi,
      onSurfaceSecondary: const Color(0xFFD7E6FF),
      onSurfaceVariantSummary: const Color(0xFF93ADD3),
      onSurfaceVariantActions: const Color(0xFF7E9BC4),
      disabledOnSurface: const Color(0xFF5D7BA6),
      surfaceContainer: const Color(0xFF0E1F3C),
      onSurfaceContainer: text,
      onSurfaceContainerVariant: textDim,
      surfaceContainerHigh: const Color(0xFF142A4E),
      onSurfaceContainerHigh: text,
      surfaceContainerHighest: const Color(0xFF183357),
      onSurfaceContainerHighest: text,
      outline: const Color(0xFF2B4A74),
      dividerLine: line,
      windowDimming: const Color(0xFF000814),
      sliderKeyPoint: blue,
      sliderKeyPointForeground: const Color(0xFF04122A),
      sliderBackground: const Color(0xFF1B3D6B),
    );
  }

  /// 整屏蓝底：竖向渐变 + 两团辉光。
  ///
  /// 辉光用 [IgnorePointer] 包住，永远不吃点击 / 焦点。
  // ==== 车机版浅色（白底）配色 ====
  static const Color lightBg = Color(0xFFFFFFFF);
  static const Color lightCard = Color(0xFFF4F6F8);
  static const Color lightLine = Color(0xFFE2E7EB);
  static const Color lightText = Color(0xFF14181C);
  static const Color lightTextDim = Color(0xFF5B636B);
  static const LinearGradient lightRailGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFFFFFFFF), Color(0xFFF6F8FA)],
  );

  /// 车机浅色底：纯白 + 右上角一层极淡的蓝色光晕。
  static Widget lightBackdrop({required Widget child}) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: lightBg),
        Positioned(
          top: -220,
          right: -160,
          child: IgnorePointer(
            child: Container(
              width: 620,
              height: 620,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    const Color(0xFF3482FF).withValues(alpha: 0.10),
                    const Color(0x00000000),
                  ],
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }

  static Widget backdrop({required Widget child}) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [bgTop, bgMid, bgBottom],
              stops: [0, 0.55, 1],
            ),
          ),
        ),
        Positioned(
          top: -260,
          right: -120,
          child: IgnorePointer(
            child: Container(
              width: 720,
              height: 720,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    const Color(0xFF2F6BFF).withValues(alpha: 0.26),
                    const Color(0xFF2F6BFF).withValues(alpha: 0.0),
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          bottom: -320,
          left: -180,
          child: IgnorePointer(
            child: Container(
              width: 820,
              height: 820,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    const Color(0xFF1FA8E0).withValues(alpha: 0.18),
                    const Color(0xFF1FA8E0).withValues(alpha: 0.0),
                  ],
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}
