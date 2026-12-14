import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/cover_palette.dart';
import '../../core/theme_palette.dart';
import '../../models/music_track.dart';
import '../../platform/adaptive.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../pages/player_page.dart';
import '../pages/queue_page.dart';
import '../pages/search_page.dart';
import '../widgets/lazy_indexed_stack.dart';
import '../widgets/page_bg.dart';
import '../widgets/quality_sheet.dart';
import '../widgets/track_cover.dart';
import 'nav_spec.dart';
import 'pad_console.dart';

/// 平板外壳：Apple Music iPad 式「侧边栏 + 主内容区 + 迷你播放条」。
///
/// 结构只有三块：
/// 1. 左侧边栏：品牌、搜索、资料库分组导航、最近播放，底部固定设置；
/// 2. 右侧主内容：整块留给页面，页内自己滚动，外壳不加页签条；
/// 3. 底部迷你播放条：浮在内容上方的圆角卡片，随时可控制，点开进播放页。
///
/// 横屏侧栏展开（252dp），竖屏 / 窄分屏自动收成图标栏（88dp），
/// 内容区始终是完整的一列，不再把手机版底栏硬拉宽。
class PadShell extends StatelessWidget {
  const PadShell({
    super.key,
    required this.pages,
    required this.index,
    required this.onSelect,
    required this.showMini,
    this.padHome,
  });

  final List<Widget> pages;
  final int index;
  final ValueChanged<int> onSelect;
  final bool showMini;

  /// 竖屏侧栏用的「大屏首页」；横屏双栏仍用手机版首页（回到 b2191 的版式）。
  final Widget? padHome;

  /// 侧栏展开 / 收起断点：低于此宽度只留图标，否则内容会被挤成一条。
  static const double railBreakpoint = 820;

  static const double expandedWidth = 252;
  static const double railWidth = 88;

  /// 横屏双栏断点：低于此宽度左栏会把内容挤成一条，直接退回单栏。
  static const double twoPaneBreakpoint = 880;

  /// 迷你播放条占位高度（条高 + 上下留白）。
  static const double miniSpace = 104;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);

    // 横屏：回到 b2191 那版「左控制台 + 右页签 + 内容」双栏，
    // 竖屏继续用侧边栏 + 迷你播放条（b2195 之后的样子）。
    if (size.height <= size.width &&
        size.width >= twoPaneBreakpoint &&
        Adaptive.of(context).verticalDock) {
      return _buildConsolePane(context, size);
    }

    // 竖屏时侧栏更容易把内容挤窄，门槛提到 980：iPad mini 竖屏直接收成图标栏，
    // 12.9 寸竖屏（1024）仍保留完整侧栏。
    final portrait = size.height > size.width;
    final expanded = size.width >= (portrait ? 980 : railBreakpoint);
    final sideWidth = expanded ? expandedWidth : railWidth;

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      body: SafeArea(
        right: false,
        bottom: false,
        child: Row(
          children: [
            _Sidebar(
              width: sideWidth,
              expanded: expanded,
              index: index,
              onSelect: onSelect,
            ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    bottom: showMini ? miniSpace - 10 : 0,
                    child: Material(
                      type: MaterialType.transparency,
                      // 1.51f：懒构建——首帧只建当前页（首页），其余页签切到
                      // 时才建，消除「首次进入先卡一下」。
                      child: LazyIndexedStack(
                        index: index,
                        children: padHome == null
                            ? pages
                            : <Widget>[padHome!, ...pages.skip(1)],
                      ),
                    ),
                  ),
                  if (showMini)
                    const Positioned(
                      left: 14,
                      right: 14,
                      bottom: 14,
                      child: _PadMiniPlayer(),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 横屏双栏：左栏常驻播放控制台，右栏「页签 + 内容」。
  Widget _buildConsolePane(BuildContext context, Size size) {
    final scheme = Theme.of(context).colorScheme;
    // 左边整块播放栏再放宽一点：封面能更大，取色块也更完整。
    final consoleWidth = (size.width * 0.36).clamp(360.0, 520.0);
    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      body: Row(
        children: [
          SafeArea(
            right: false,
            bottom: false,
            child: PadConsole(width: consoleWidth, onBrowse: () => onSelect(0)),
          ),
          Container(
            width: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.28),
          ),
          Expanded(
            child: SafeArea(
              left: false,
              bottom: false,
              child: Column(
                children: [
                  _PadTabBar(index: index, onSelect: onSelect),
                  Expanded(
                    child: Material(
                      type: MaterialType.transparency,
                      child: AdaptivePage(
                        maxWidth: 1120,
                        child: LazyIndexedStack(index: index, children: pages),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 侧边栏

class _Sidebar extends StatefulWidget {
  const _Sidebar({
    required this.width,
    required this.expanded,
    required this.index,
    required this.onSelect,
  });

  final double width;
  final bool expanded;
  final int index;
  final ValueChanged<int> onSelect;

  @override
  State<_Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<_Sidebar> {
  double get width => widget.width;
  bool get expanded => widget.expanded;
  int get index => widget.index;
  ValueChanged<int> get onSelect => widget.onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = context.watch<ThemePalette>();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final library = context.watch<LibraryStore>();

    // 侧栏不再自己调淡色：底色直接取「全局取色」那一套的页面色
    // （和整机页面底色一模一样），只在竖直方向轻轻加深一点做层次。
    // 旧版用 0.42 / 0.15 的封面色盖在近白 surface 上，浅色模式下会糊成一层奶白。
    final base = dark ? palette.darkSurface : palette.lightSurface;
    final top = Color.lerp(base, palette.seed, 0.18)!;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      width: width,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [top, base],
          stops: const [0.0, 0.62],
        ),
        border: Border(
          right: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.22),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _brand(context),
          if (expanded) ...[const SizedBox(height: 18), _search(context)],
          const SizedBox(height: 22),
          if (expanded)
            _sectionLabel(context, '资料库')
          else
            const SizedBox(height: 4),
          for (var i = 0; i < 3; i++)
            _SideNavItem(
              spec: kNavSpecs[i],
              active: index == i,
              expanded: expanded,
              onTap: () => onSelect(i),
            ),
          const SizedBox(height: 12),
          if (expanded && library.recent.isNotEmpty) ...[
            _sectionLabel(context, '最近播放'),
            ...library.recent
                .take(4)
                .map((t) => _RecentRow(track: t, expanded: expanded)),
          ],
          const Spacer(),
          const Divider(height: 1, indent: 14, endIndent: 14),
          const SizedBox(height: 6),
          _SideNavItem(
            spec: kNavSpecs[3],
            active: index == 3,
            expanded: expanded,
            onTap: () => onSelect(3),
          ),
          const SizedBox(height: 10),
        ],
      ),
    );
  }

  Widget _brand(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(expanded ? 18 : 0, 18, 12, 0),
      child: Row(
        mainAxisAlignment: expanded
            ? MainAxisAlignment.start
            : MainAxisAlignment.center,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  scheme.primary,
                  scheme.primary.withValues(alpha: 0.62),
                ],
              ),
            ),
            child: Icon(
              Icons.graphic_eq_rounded,
              size: 21,
              color: scheme.onPrimary,
            ),
          ),
          if (expanded) ...[
            const SizedBox(width: 11),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '栖音',
                  style: TextStyle(
                    fontSize: 19,
                    height: 1.1,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  'MIU MUSIC',
                  style: TextStyle(
                    fontSize: 8.5,
                    letterSpacing: 1.6,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _search(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: () => Navigator.of(context).push(
          searchRoute<void>(
            const SearchPage(initialSource: 'wy', autofocus: true),
          ),
        ),
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: scheme.onSurface.withValues(alpha: 0.055),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Row(
            children: [
              Icon(
                Icons.search_rounded,
                size: 19,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
              ),
              const SizedBox(width: 8),
              Text(
                '搜索',
                style: TextStyle(
                  fontSize: 13.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String text) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 10, 22, 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.62),
        ),
      ),
    );
  }
}

class _SideNavItem extends StatelessWidget {
  const _SideNavItem({
    required this.spec,
    required this.active,
    required this.expanded,
    required this.onTap,
  });

  final NavSpec spec;
  final bool active;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = active ? scheme.primary : scheme.onSurfaceVariant;

    final content = AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      height: 44,
      margin: EdgeInsets.symmetric(horizontal: expanded ? 10 : 12),
      padding: EdgeInsets.symmetric(horizontal: expanded ? 12 : 0),
      decoration: BoxDecoration(
        color: active
            ? scheme.primary.withValues(alpha: 0.13)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisAlignment: expanded
            ? MainAxisAlignment.start
            : MainAxisAlignment.center,
        children: [
          Icon(active ? spec.activeIcon : spec.icon, size: 21, color: fg),
          if (expanded) ...[
            const SizedBox(width: 11),
            Text(
              spec.label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: fg,
              ),
            ),
          ],
        ],
      ),
    );

    return Tooltip(
      message: expanded ? '' : spec.label,
      waitDuration: const Duration(milliseconds: 400),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: content,
      ),
    );
  }
}

/// 侧栏底部「最近播放」一行：小封面 + 歌名，点击直接播这一首。
class _RecentRow extends StatelessWidget {
  const _RecentRow({required this.track, required this.expanded});

  final MusicTrack track;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final library = context.watch<LibraryStore>();

    return InkWell(
      onTap: () {
        final player = context.read<PlayerService>();
        player.playTrack(track, queue: library.recent);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        child: Row(
          children: [
            TrackCover(url: track.cover, size: 30, radius: 7),
            if (expanded) ...[
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurface.withValues(alpha: 0.82),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 迷你播放条

/// 常驻迷你播放条：浮在内容底部，毛玻璃 + 圆角，点封面进播放页。
class _PadMiniPlayer extends StatelessWidget {
  const _PadMiniPlayer();

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final track = player.current;
    final scheme = Theme.of(context).colorScheme;
    if (track == null) return const SizedBox.shrink();

    final library = context.watch<LibraryStore>();
    final fav = library.isFavorite(track);
    final wide = MediaQuery.sizeOf(context).width > 1000;
    final tint = CoverPalette.cached(track.cover) ?? scheme.primary;

    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
        child: Container(
          height: 76,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: Color.alphaBlend(
              tint.withValues(alpha: 0.10),
              scheme.surface,
            ).withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.3),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.10),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            children: [
              // 封面 + 曲目：点进播放页
              Expanded(
                flex: 4,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => Navigator.of(context).push(
                    playerRoute<void>(),
                  ),
                  child: Row(
                    children: [
                      Hero(
                        tag: 'pad-mini-cover',
                        child: TrackCover(
                          url: track.cover,
                          size: 52,
                          radius: 11,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: scheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    track.artist.isEmpty
                                        ? track.album
                                        : track.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: scheme.onSurfaceVariant.withValues(
                                        alpha: 0.8,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                // 音质：点一下直接切（无损 / 320k / 128k …）
                                InkWell(
                                  borderRadius: BorderRadius.circular(4),
                                  onTap: () => showQualitySheet(
                                    context,
                                    track,
                                    accent: scheme.primary,
                                  ),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: scheme.onSurface.withValues(
                                        alpha: 0.07,
                                      ),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      qualityLabelFor(
                                        context,
                                        track,
                                        player.effectiveQuality,
                                        source: player.effectiveSource,
                                      ),
                                      style: TextStyle(
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w600,
                                        letterSpacing: 0.2,
                                        color: scheme.onSurfaceVariant
                                            .withValues(alpha: 0.9),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              _RoundIcon(
                icon: Icons.skip_previous_rounded,
                size: 28,
                onTap: player.previous,
              ),
              _PlayPause(
                playing: player.isPlaying,
                onTap: player.toggle,
                color: tint,
              ),
              _RoundIcon(
                icon: Icons.skip_next_rounded,
                size: 28,
                onTap: player.next,
              ),
              // 进度：宽屏才显示，窄屏优先保按钮
              if (wide) ...[
                const SizedBox(width: 14),
                Expanded(
                  flex: 3,
                  child: _MiniProgress(player: player, color: tint),
                ),
              ],
              const SizedBox(width: 6),
              _RoundIcon(
                icon: fav
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                size: 22,
                color: fav ? tint : null,
                onTap: () => library.toggleFavorite(track),
              ),
              _RoundIcon(
                icon: Icons.queue_music_rounded,
                size: 22,
                onTap: () => Navigator.of(context).push(
                  queueRoute<void>(),
                ),
              ),
              _RoundIcon(
                icon: Icons.open_in_full_rounded,
                size: 21,
                onTap: () => Navigator.of(context).push(
                  playerRoute<void>(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniProgress extends StatelessWidget {
  const _MiniProgress({required this.player, this.color});

  final PlayerService player;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final total = player.duration.inMilliseconds;
    final value = total <= 0
        ? 0.0
        : (player.position.inMilliseconds / total).clamp(0.0, 1.0);

    return Row(
      children: [
        Text(
          _fmt(player.position),
          style: TextStyle(
            fontSize: 10.5,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: value,
              minHeight: 3.5,
              backgroundColor: scheme.onSurface.withValues(alpha: 0.1),
              valueColor: AlwaysStoppedAnimation(color ?? scheme.primary),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          _fmt(player.duration),
          style: TextStyle(
            fontSize: 10.5,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
        ),
      ],
    );
  }

  static String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

class _PlayPause extends StatelessWidget {
  const _PlayPause({required this.playing, required this.onTap, this.color});

  final bool playing;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: 44,
        height: 44,
        margin: const EdgeInsets.symmetric(horizontal: 2),
        decoration: BoxDecoration(
          color: color ?? scheme.primary,
          shape: BoxShape.circle,
        ),
        child: Icon(
          playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          size: 25,
          color: scheme.onPrimary,
        ),
      ),
    );
  }
}

class _RoundIcon extends StatelessWidget {
  const _RoundIcon({
    required this.icon,
    required this.size,
    required this.onTap,
    this.color,
  });

  final IconData icon;
  final double size;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: SizedBox(
        width: 40,
        height: 44,
        child: Icon(icon, size: size, color: color ?? scheme.onSurface),
      ),
    );
  }
}

/// 右栏页签：胶囊分段控件，比侧栏图标条更省横向空间，也更好点。
class _PadTabBar extends StatelessWidget {
  const _PadTabBar({required this.index, required this.onSelect});

  final int index;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 58,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 10, 16, 8),
        child: Row(
          children: [
            for (var i = 0; i < kNavSpecs.length; i++)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: _PadTab(
                  spec: kNavSpecs[i],
                  active: index == i,
                  onTap: () => onSelect(i),
                ),
              ),
            const Spacer(),
            Text(
              '平板版 · 横屏',
              style: TextStyle(
                fontSize: 11,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PadTab extends StatelessWidget {
  const _PadTab({
    required this.spec,
    required this.active,
    required this.onTap,
  });

  final NavSpec spec;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = active ? scheme.onPrimary : scheme.onSurfaceVariant;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: active
              ? scheme.primary
              : scheme.onSurface.withValues(alpha: 0.045),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(active ? spec.activeIcon : spec.icon, size: 17, color: fg),
            const SizedBox(width: 6),
            Text(
              spec.shortLabel == '本地' ? '本地音乐' : spec.shortLabel,
              style: TextStyle(
                fontSize: 13,
                fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
