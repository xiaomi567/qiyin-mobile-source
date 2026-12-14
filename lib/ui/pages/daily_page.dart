import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/music_track.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../../services/rank_service.dart';
import '../widgets/song_tile.dart';

/// 每日推荐：接入网易云 personalized/newsong，每天 30 首，按日期缓存。
class DailyPage extends StatefulWidget {
  const DailyPage({super.key});

  @override
  State<DailyPage> createState() => _DailyPageState();
}

class _DailyPageState extends State<DailyPage> {
  late Future<List<MusicTrack>> _future;

  @override
  void initState() {
    super.initState();
    _future = context.read<RankService>().fetchDailySongs(limit: 30);
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final library = context.watch<LibraryStore>();
    final player = context.watch<PlayerService>();
    final now = DateTime.now();

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(
          '每日推荐',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 19,
            fontWeight: FontWeight.w700,
          ),
        ),
        iconTheme: IconThemeData(color: colors.onSurface),
      ),
      body: FutureBuilder<List<MusicTrack>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return Center(
              child: CircularProgressIndicator(color: colors.primary),
            );
          }
          final tracks = snapshot.data ?? const <MusicTrack>[];
          if (tracks.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.cloud_off_rounded,
                      size: 42,
                      color: colors.outline,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '每日推荐加载失败，请检查网络后重试',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: colors.onSurfaceVariantSummary,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextButton(
                      onPressed: () => setState(() {
                        _future = context
                            .read<RankService>()
                            .fetchDailySongs(limit: 30);
                      }),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            );
          }

          return ListView.builder(
            padding: const EdgeInsets.only(bottom: 140),
            itemCount: tracks.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(16),
                        child: SizedBox(
                          width: 76,
                          height: 76,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              DecoratedBox(
                                decoration: const BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [
                                      Color(0xFF3B3F46),
                                      Color(0xFF8C6F5A),
                                    ],
                                  ),
                                ),
                              ),
                              Center(
                                child: Text(
                                  '${now.day}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 30,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${now.month}月${now.day}日 · 每日推荐',
                              style: TextStyle(
                                color: colors.onSurface,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${tracks.length} 首 · 根据你的口味挑选',
                              style: TextStyle(
                                color: colors.onSurfaceVariantSummary,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      FilledButton.icon(
                        onPressed: () => context.read<PlayerService>().playTrack(
                              tracks.first,
                              queue: tracks,
                            ),
                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                        label: const Text('播放'),
                        style: FilledButton.styleFrom(
                          backgroundColor: colors.primary,
                          foregroundColor: colors.onPrimary,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                        ),
                      ),
                    ],
                  ),
                );
              }
              final track = tracks[index - 1];
              return SongTile(
                track: track,
                isCurrent: player.current?.uid == track.uid,
                isLoading: player.isLoading && player.current?.uid == track.uid,
                favorite: library.isFavorite(track),
                onFavorite: () => library.toggleFavorite(track),
                onTap: () => context
                    .read<PlayerService>()
                    .playTrack(track, queue: tracks),
              );
            },
          );
        },
      ),
    );
  }
}
