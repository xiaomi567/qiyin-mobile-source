import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../platform/focus_kit.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../pages/player_page.dart';
import '../pages/queue_page.dart';
import '../theme/tv_theme.dart';
import '../widgets/track_cover.dart';
import 'nav_spec.dart';

/// TV 外壳：蓝色主题 + 左侧大图标栏 + 遥控器焦点 + 底部大播放条。
///
/// 版式要点（10 英尺 UI）：
/// - 左栏 176dp 常驻，品牌块 + 4 个大条目（图标 + 文字横排，比纯图标好认）；
/// - 底栏整条通栏，进度条压在底栏上沿，播控按钮在右侧，看一眼就知道在放什么；
/// - 整屏是深蓝渐变而不是纯黑，焦点环用亮蓝，客厅里对比更清楚。
class TvShell extends StatelessWidget {
  const TvShell({
    super.key,
    required this.pages,
    required this.index,
    required this.onSelect,
    required this.showMini,
  });

  final List<Widget> pages;
  final int index;
  final ValueChanged<int> onSelect;
  final bool showMini;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: TvPalette.bgBottom,
      body: TvPalette.backdrop(
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              Expanded(
                child: Row(
                  children: [
                    TvNavRail(index: index, onSelect: onSelect),
                    Expanded(
                      child: Material(
                        type: MaterialType.transparency,
                        // 不在这里抢焦点：各页自己决定首屏焦点（首页是
                        // 「播放全部」），否则 FocusScope 会把焦点丢给
                        // 页面里的第一张卡片，还把列表滚走一截。
                        child: TvFocusScope(
                          autofocus: false,
                          child: IndexedStack(index: index, children: pages),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (showMini) const TvNowPlayingBar(),
            ],
          ),
        ),
      ),
    );
  }
}

// ──────────────────────────────────────────────────────────── 左侧导航

class TvNavRail extends StatelessWidget {
  const TvNavRail({super.key, required this.index, required this.onSelect});

  final int index;
  final ValueChanged<int> onSelect;

  static const double width = 200;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      decoration: BoxDecoration(
        gradient: TvPalette.railGradient,
        border: Border(
          right: BorderSide(
            color: TvPalette.line.withValues(alpha: 0.55),
            width: 1,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _Brand(),
          const SizedBox(height: 10),
          for (var i = 0; i < kNavSpecs.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
              child: _RailItem(
                spec: kNavSpecs[i],
                active: index == i,
                onTap: () => onSelect(i),
              ),
            ),
          const Spacer(),
          const _Clock(),
          const SizedBox(height: 14),
        ],
      ),
    );
  }
}

class _Brand extends StatelessWidget {
  const _Brand();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 26, 18, 12),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              gradient: TvPalette.primaryGradient,
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: TvPalette.blue.withValues(alpha: 0.45),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: const Icon(
              Icons.graphic_eq_rounded,
              color: Colors.white,
              size: 26,
            ),
          ),
          const SizedBox(width: 11),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  '栖音',
                  style: TextStyle(
                    fontSize: 19,
                    height: 1.1,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 2,
                    color: TvPalette.text,
                  ),
                ),
                SizedBox(height: 3),
                Text(
                  'QIYIN TV',
                  style: TextStyle(
                    fontSize: 9,
                    height: 1,
                    letterSpacing: 2.4,
                    fontWeight: FontWeight.w600,
                    color: TvPalette.textDim,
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

class _RailItem extends StatelessWidget {
  const _RailItem({
    required this.spec,
    required this.active,
    required this.onTap,
  });

  final NavSpec spec;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = active ? Colors.white : TvPalette.textDim;
    return TvFocusable(
      radius: 18,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        height: 68,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          gradient: active ? TvPalette.primaryGradient : null,
          color: active ? null : Colors.transparent,
          borderRadius: BorderRadius.circular(18),
          boxShadow: active
              ? [
                  BoxShadow(
                    color: TvPalette.blue.withValues(alpha: 0.34),
                    blurRadius: 20,
                    offset: const Offset(0, 8),
                  ),
                ]
              : null,
        ),
        child: Row(
          children: [
            Icon(active ? spec.activeIcon : spec.icon, size: 25, color: fg),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                spec.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  letterSpacing: 0.4,
                  color: fg,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 左栏底部的时间块：TV 上没有状态栏，给一眼看时间的地方。
class _Clock extends StatefulWidget {
  const _Clock();

  @override
  State<_Clock> createState() => _ClockState();
}

class _ClockState extends State<_Clock> {
  Timer? _timer;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static const _week = ['一', '二', '三', '四', '五', '六', '日'];

  @override
  Widget build(BuildContext context) {
    final hh = _now.hour.toString().padLeft(2, '0');
    final mm = _now.minute.toString().padLeft(2, '0');
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 0, 18, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$hh:$mm',
            style: const TextStyle(
              fontSize: 30,
              height: 1,
              fontWeight: FontWeight.w300,
              letterSpacing: 1.2,
              color: TvPalette.text,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '${_now.month} 月 ${_now.day} 日 · 周${_week[_now.weekday - 1]}',
            style: const TextStyle(fontSize: 11.5, color: TvPalette.textDim),
          ),
        ],
      ),
    );
  }
}

// ──────────────────────────────────────────────────────────── 底部播放条

class TvNowPlayingBar extends StatelessWidget {
  const TvNowPlayingBar({super.key});

  static const double height = 128;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final track = player.current;

    if (track == null) {
      return Container(
        height: 92,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: TvPalette.surface.withValues(alpha: 0.72),
          border: Border(
            top: BorderSide(color: TvPalette.line.withValues(alpha: 0.7)),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.play_circle_outline_rounded,
              size: 22,
              color: TvPalette.textDim.withValues(alpha: 0.9),
            ),
            const SizedBox(width: 10),
            const Text(
              '还没有播放歌曲 · 选一首开始',
              style: TextStyle(
                fontSize: 15,
                color: TvPalette.textDim,
                letterSpacing: 0.3,
              ),
            ),
          ],
        ),
      );
    }

    final total = player.duration.inMilliseconds;
    final value = total <= 0
        ? 0.0
        : (player.position.inMilliseconds / total).clamp(0.0, 1.0);

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF08152B).withValues(alpha: 0.94),
        border: Border(
          top: BorderSide(color: TvPalette.blue.withValues(alpha: 0.22)),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 进度条压在底栏上沿：整条通栏，远看也能判断放到哪儿了
          SizedBox(
            height: 3,
            child: LinearProgressIndicator(
              value: value,
              minHeight: 3,
              backgroundColor: Colors.white.withValues(alpha: 0.06),
              valueColor: const AlwaysStoppedAnimation(TvPalette.blue),
            ),
          ),
          SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(30, 0, 30, 0),
              child: Row(
                children: [
                  TvFocusable(
                    radius: 16,
                    onTap: () => Navigator.of(
                      context,
                    ).push(playerRoute()),
                    child: TrackCover(
                      url: track.cover,
                      size: height - 34,
                      radius: 14,
                    ),
                  ),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w700,
                            color: TvPalette.text,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          _subtitle(track.artist, track.album),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            color: TvPalette.textDim,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 20),
                  Text(
                    '${_fmt(player.position)} / ${_fmt(player.duration)}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: TvPalette.textDim,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 26),
                  _BarIcon(
                    icon: Icons.skip_previous_rounded,
                    onTap: player.previous,
                    size: 30,
                  ),
                  const SizedBox(width: 10),
                  _PlayCircle(player: player),
                  const SizedBox(width: 10),
                  _BarIcon(
                    icon: Icons.skip_next_rounded,
                    onTap: player.next,
                    size: 30,
                  ),
                  const SizedBox(width: 18),
                  _BarIcon(
                    icon: Icons.queue_music_rounded,
                    onTap: () => Navigator.of(
                      context,
                    ).push(queueRoute<void>()),
                    size: 24,
                  ),
                  const SizedBox(width: 6),
                  _BarIcon(
                    icon: context.watch<LibraryStore>().isFavorite(track)
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    onTap: () =>
                        context.read<LibraryStore>().toggleFavorite(track),
                    size: 24,
                    color: context.watch<LibraryStore>().isFavorite(track)
                        ? const Color(0xFFFF7A8A)
                        : null,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _subtitle(String artist, String album) {
    if (artist.isEmpty) return album;
    if (album.isEmpty || album == artist) return artist;
    return '$artist · $album';
  }

  static String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

class _PlayCircle extends StatelessWidget {
  const _PlayCircle({required this.player});

  final PlayerService player;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      radius: 40,
      onTap: player.toggle,
      child: Container(
        width: 64,
        height: 64,
        decoration: const BoxDecoration(
          gradient: TvPalette.primaryGradient,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Color(0x803E7BFF),
              blurRadius: 22,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: player.isLoading
            ? const Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                ),
              )
            : Icon(
                player.isPlaying
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                size: 36,
                color: Colors.white,
              ),
      ),
    );
  }
}

class _BarIcon extends StatelessWidget {
  const _BarIcon({
    required this.icon,
    required this.onTap,
    this.size = 26,
    this.color,
  });

  final IconData icon;
  final VoidCallback onTap;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      radius: 26,
      onTap: onTap,
      child: SizedBox(
        width: 48,
        height: 48,
        child: Icon(
          icon,
          size: size,
          color: color ?? TvPalette.text.withValues(alpha: 0.88),
        ),
      ),
    );
  }
}
