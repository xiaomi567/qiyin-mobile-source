import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../platform/adaptive.dart';
import '../../platform/focus_kit.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../pages/player_page.dart';
import '../pages/queue_page.dart';
import '../widgets/track_cover.dart';

/// 大屏公共播放条 / 播放面板。
/// TV 横条、车机右侧面板、桌面底栏共用同一份逻辑，只有尺寸与排布不同。
class NowPlayingBar extends StatelessWidget {
  const NowPlayingBar({
    super.key,
    this.height = 96,
    this.visible = true,
    this.vertical = false,
  });

  final double height;
  final bool visible;

  /// 竖排（车机右侧整块面板）。
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final track = player.current;
    final scheme = Theme.of(context).colorScheme;
    if (track == null) {
      return vertical
          ? _emptyVertical(context)
          : SizedBox(
              height: height,
              child: Center(
                child: Text(
                  '还没有播放歌曲',
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 13,
                  ),
                ),
              ),
            );
    }

    return vertical ? _vertical(context, player) : _horizontal(context, player);
  }

  /// 车机右侧面板的空态：不留一块黑，给一句可读的提示。
  Widget _emptyVertical(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.music_note_rounded,
            size: 84,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
          ),
          const SizedBox(height: 18),
          Text(
            '还没有播放歌曲',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '从左侧选择一首歌开始',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _cover(BuildContext context, PlayerService player, double size) {
    return TvFocusable(
      radius: 16,
      onTap: () => Navigator.of(context).push(playerRoute()),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size > 120 ? 20 : 12),
        child: TrackCover(url: player.current!.cover, size: size, radius: 12),
      ),
    );
  }

  Widget _progress(
    BuildContext context,
    PlayerService player, {
    double height = 4,
  }) {
    final total = player.duration.inMilliseconds;
    final value = total <= 0
        ? 0.0
        : (player.position.inMilliseconds / total).clamp(0.0, 1.0);
    final scheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: LinearProgressIndicator(
        value: value,
        minHeight: height,
        backgroundColor: scheme.onSurface.withValues(alpha: 0.12),
        valueColor: AlwaysStoppedAnimation(scheme.primary),
      ),
    );
  }

  Widget _horizontal(BuildContext context, PlayerService player) {
    final scheme = Theme.of(context).colorScheme;
    final track = player.current!;
    final a = Adaptive.of(context);
    return Container(
      height: height,
      padding: EdgeInsets.symmetric(horizontal: a.padding * 0.6),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.92),
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
        ),
      ),
      child: Row(
        children: [
          _cover(context, player, height - 26),
          const SizedBox(width: 14),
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
                    color: scheme.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  track.artist.isEmpty ? track.album : track.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          _IconAction(
            icon: Icons.skip_previous_rounded,
            size: 34,
            onTap: () => player.previous(),
          ),
          _PlayButton(
            playing: player.isPlaying,
            size: 52,
            onTap: player.toggle,
          ),
          _IconAction(
            icon: Icons.skip_next_rounded,
            size: 34,
            onTap: () => player.next(),
          ),
          const SizedBox(width: 8),
          _IconAction(
            icon: Icons.queue_music_rounded,
            size: 26,
            onTap: () =>
                Navigator.of(context).push(queueRoute<void>()),
          ),
        ],
      ),
    );
  }

  Widget _vertical(BuildContext context, PlayerService player) {
    final scheme = Theme.of(context).colorScheme;
    final track = player.current!;
    final library = context.watch<LibraryStore>();
    final fav = library.isFavorite(track);
    final size = MediaQuery.sizeOf(context);
    final cover = (size.height * 0.28).clamp(160.0, 320.0);

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 24, 24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _cover(context, player, cover),
          const SizedBox(height: 18),
          Text(
            track.title,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: scheme.onSurface,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            track.artist.isEmpty ? track.album : track.artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14),
          ),
          const SizedBox(height: 22),
          _progress(context, player, height: 6),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _fmt(player.position),
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11),
              ),
              Text(
                _fmt(player.duration),
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _IconAction(
                icon: fav
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                size: 30,
                color: fav ? scheme.error : null,
                onTap: () => library.toggleFavorite(track),
              ),
              _IconAction(
                icon: Icons.skip_previous_rounded,
                size: 44,
                box: 74,
                onTap: () => player.previous(),
              ),
              _PlayButton(
                playing: player.isPlaying,
                size: 82,
                onTap: player.toggle,
              ),
              _IconAction(
                icon: Icons.skip_next_rounded,
                size: 44,
                box: 74,
                onTap: () => player.next(),
              ),
              _IconAction(
                icon: Icons.queue_music_rounded,
                size: 30,
                onTap: () =>
                    Navigator.of(context).push(queueRoute<void>()),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({
    required this.playing,
    required this.size,
    required this.onTap,
  });

  final bool playing;
  final double size;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return TvFocusable(
      radius: size,
      onTap: onTap,
      child: Container(
        width: size,
        height: size,
        margin: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: scheme.primary,
          shape: BoxShape.circle,
        ),
        child: Icon(
          playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          color: scheme.onPrimary,
          size: size * 0.56,
        ),
      ),
    );
  }
}

class _IconAction extends StatelessWidget {
  const _IconAction({
    required this.icon,
    required this.size,
    required this.onTap,
    this.box,
    this.color,
  });

  final IconData icon;
  final double size;
  final VoidCallback onTap;
  final double? box;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final side = box ?? (size + 24);
    return TvFocusable(
      radius: side,
      onTap: onTap,
      child: SizedBox(
        width: side,
        height: side,
        child: Icon(icon, size: size, color: color ?? scheme.onSurface),
      ),
    );
  }
}
