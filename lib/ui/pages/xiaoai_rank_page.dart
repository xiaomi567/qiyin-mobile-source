import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../core/cover_palette.dart';
import '../../models/music_track.dart';
import '../../services/player_service.dart';
import '../../services/rank_service.dart';
import '../../services/xiaoai_service.dart';
import '../../core/net_image.dart';
import '../widgets/auto_image.dart';
import '../widgets/song_tile.dart';
import 'player_page.dart';

/// 跟随封面取色：先给缓存色，取到主色后重建。
class CoverTint extends StatefulWidget {
  const CoverTint({
    super.key,
    required this.url,
    required this.builder,
    this.fallback = const Color(0xFF3B4A6B),
  });

  final String? url;
  final Widget Function(Color color) builder;
  final Color fallback;

  @override
  State<CoverTint> createState() => _CoverTintState();
}

class _CoverTintState extends State<CoverTint> {
  late Color _color = CoverPalette.cached(widget.url) ?? widget.fallback;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant CoverTint old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      _color = CoverPalette.cached(widget.url) ?? widget.fallback;
      _resolve();
    }
  }

  Future<void> _resolve() async {
    final color = await CoverPalette.of(widget.url, fallback: widget.fallback);
    if (!mounted || widget.url == null) return;
    setState(() => _color = color);
  }

  @override
  Widget build(BuildContext context) => widget.builder(_color);
}

/// 榜单卡片（首页横向大卡，样式对齐小米音乐「排行榜」）。
class ChartCard extends StatelessWidget {
  const ChartCard({
    super.key,
    required this.rank,
    required this.songs,
    required this.onTap,
    required this.onPlay,
    this.width = 208,
  });

  final RankItem rank;
  final List<MusicTrack> songs;
  final VoidCallback onTap;
  final void Function(int index) onPlay;
  final double width;

  @override
  Widget build(BuildContext context) {
    final cover = songs.isEmpty ? null : songs.first.cover;
    return CoverTint(
      url: cover,
      builder: (seed) {
        final base = HSLColor.fromColor(seed);
        final top = base
            .withLightness((base.lightness + 0.14).clamp(0.0, 1.0))
            .withSaturation(base.saturation.clamp(0.30, 0.95))
            .toColor();
        final bottom = base
            .withLightness((base.lightness - 0.12).clamp(0.10, 1.0))
            .toColor();
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            width: width,
            padding: const EdgeInsets.fromLTRB(14, 14, 10, 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [top, bottom],
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        rank.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: Colors.white70,
                      size: 18,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                for (var i = 0; i < songs.length && i < 3; i++)
                  _row(i, songs[i], onPlay),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _row(int i, MusicTrack track, void Function(int index) onPlay) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(
            width: 34,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: track.cover == null || track.cover!.isEmpty
                      ? Container(
                          width: 34,
                          height: 34,
                          color: Colors.white24,
                        )
                      : AutoImage(
                          imageUrl: track.cover!,
                          httpHeaders: imageHeaders(track.cover!),
                          width: 34,
                          height: 34,
                          fit: BoxFit.cover,
                          errorWidget: (_, __, ___) => Container(
                            width: 34,
                            height: 34,
                            color: Colors.white24,
                          ),
                        ),
                ),
                Positioned(
                  left: 0,
                  top: 0,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 3,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.32),
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(8),
                        bottomRight: Radius.circular(8),
                      ),
                    ),
                    child: Text(
                      '0${i + 1}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  track.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.72),
                    fontSize: 10.5,
                  ),
                ),
              ],
            ),
          ),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onPlay(i),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 2, vertical: 4),
              child: Icon(
                Icons.play_arrow_rounded,
                color: Colors.white,
                size: 22,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 排行榜广场（点首页卡片进入）：纵向列出该平台全部榜单，
/// 每榜展示前 4 首，与小米音乐的「排行榜」一致。
class XiaoaiRankPage extends StatefulWidget {
  const XiaoaiRankPage({
    super.key,
    required this.platform,
    required this.platformName,
  });

  final String platform;
  final String platformName;

  @override
  State<XiaoaiRankPage> createState() => _XiaoaiRankPageState();
}

class _XiaoaiRankPageState extends State<XiaoaiRankPage> {
  List<({RankItem rank, List<MusicTrack> songs})> _charts = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final list = await context.read<RankService>().fetchChartPreviews(
        widget.platform,
        limit: 4,
      );
      if (!mounted) return;
      setState(() {
        _charts = list;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _play(List<MusicTrack> queue, int index) async {
    if (queue.isEmpty) return;
    final player = context.read<PlayerService>();
    final plugins = player.plugins;
    await player.playTrack(queue[index], queue: queue);
    unawaited(castTrackToXiaoai(plugins, queue[index]));
    if (!mounted) return;
    await Navigator.of(context).push(playerRoute());
  }

  void _openRank(RankItem rank) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => XiaoaiRankSongsPage(
          rank: rank,
          platformName: widget.platformName,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Scaffold(
      appBar: AppBar(
        title: const Text('排行榜'),
        centerTitle: true,
        elevation: 0,
        scrolledUnderElevation: 0,
        actions: [
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 28),
              itemCount: _charts.length,
              separatorBuilder: (_, __) => const SizedBox(height: 18),
              itemBuilder: (context, i) {
                final item = _charts[i];
                return _chartBlock(colors, item.rank, item.songs);
              },
            ),
    );
  }

  Widget _chartBlock(
    MiuixColors colors,
    RankItem rank,
    List<MusicTrack> songs,
  ) {
    final first = songs.isEmpty ? null : songs.first;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _bigCover(colors, rank, first, songs),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _openRank(rank),
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        rank.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 17,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              for (var i = 1; i < songs.length && i < 4; i++)
                _smallRow(colors, i + 1, songs[i], () => _play(songs, i)),
            ],
          ),
        ),
      ],
    );
  }

  /// 左侧大封面：角标名次 + 底部歌名 / 歌手 + 右下播放键。
  Widget _bigCover(
    MiuixColors colors,
    RankItem rank,
    MusicTrack? first,
    List<MusicTrack> songs,
  ) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _play(songs, 0),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: SizedBox(
          width: 104,
          height: 104,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (first?.cover != null && first!.cover!.isNotEmpty)
                Image.network(
                  first.cover!,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(color: colors.primary),
                )
              else
                Container(color: colors.primary),
              Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black.withValues(alpha: 0.62),
                    ],
                  ),
                ),
              ),
              Positioned(
                right: 6,
                top: 2,
                child: Text(
                  '01',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.9),
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (first != null)
                Positioned(
                  left: 7,
                  right: 7,
                  bottom: 6,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        first.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        first.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.78),
                          fontSize: 9.5,
                        ),
                      ),
                    ],
                  ),
                ),
              Positioned(
                right: 6,
                bottom: 24,
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.92),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.play_arrow_rounded,
                    size: 16,
                    color: Colors.black87,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _smallRow(
    MiuixColors colors,
    int index,
    MusicTrack track,
    VoidCallback onTap,
  ) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 24,
              child: Text(
                index.toString().padLeft(2, '0'),
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurface,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 10.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 单个榜单的全部歌曲。
class XiaoaiRankSongsPage extends StatefulWidget {
  const XiaoaiRankSongsPage({
    super.key,
    required this.rank,
    required this.platformName,
  });

  final RankItem rank;
  final String platformName;

  @override
  State<XiaoaiRankSongsPage> createState() => _XiaoaiRankSongsPageState();
}

class _XiaoaiRankSongsPageState extends State<XiaoaiRankSongsPage> {
  List<MusicTrack> _songs = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final songs = await context.read<RankService>().fetchChartSongs(
        widget.rank,
      );
      if (!mounted) return;
      setState(() {
        _songs = songs;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  Future<void> _play(int index) async {
    final player = context.read<PlayerService>();
    final plugins = player.plugins;
    await player.playTrack(_songs[index], queue: _songs);
    unawaited(castTrackToXiaoai(plugins, _songs[index]));
    if (!mounted) return;
    await Navigator.of(context).push(playerRoute());
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.rank.name),
        centerTitle: true,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : ListView.builder(
              padding: const EdgeInsets.only(bottom: 24),
              itemCount: _songs.length,
              itemBuilder: (context, i) => SongTile(
                track: _songs[i],
                showSource: false,
                isCurrent: player.current?.uid == _songs[i].uid,
                onTap: () => _play(i),
              ),
            ),
    );
  }
}
