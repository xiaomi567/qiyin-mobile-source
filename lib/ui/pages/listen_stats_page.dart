import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../core/guazi_tone.dart';
import '../../services/play_log.dart';
import '../widgets/listen_whisper.dart';
import '../widgets/track_cover.dart';

/// 听歌榜单：今日 / 本周 / 本月次数、近 7 天趋势、最常听的歌。
///
/// 数据全部来自本机流水（PlayLog），不上传、不依赖网络。
class ListenStatsPage extends StatelessWidget {
  const ListenStatsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: dark ? GuaziTone.darkBg : GuaziTone.lightBg,
      appBar: AppBar(
        backgroundColor: dark ? GuaziTone.darkBg : GuaziTone.lightBg,
        elevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded, color: colors.onSurface),
        ),
        title: Text(
          '听歌榜单',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: AnimatedBuilder(
        animation: PlayLog.instance,
        builder: (context, _) {
          final s = PlayLog.instance.stats();
          return ListView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(
                16, 4, 16, MediaQuery.paddingOf(context).bottom + 28),
            children: [
              _Summary(stats: s, dark: dark),
              const SizedBox(height: 12),
              _WarmLine(today: s.today, week: s.week, dark: dark),
              const SizedBox(height: 12),
              _TrendCard(values: s.last7, dark: dark),
              const SizedBox(height: 14),
              _TopCard(songs: s.top, dark: dark),
            ],
          );
        },
      ),
    );
  }
}

/// 趋势卡上方的一句暖心话：按今日次数换文案，别每次都是同一句。
class _WarmLine extends StatelessWidget {
  const _WarmLine({
    required this.today,
    required this.week,
    required this.dark,
  });

  final int today;
  final int week;
  final bool dark;

  String get _text {
    if (today == 0) {
      return week > 0
          ? '今天还没开音乐。挑一首熟悉的吧，房间会立刻暖一点。'
          : '还没有听歌记录。第一首歌，往往是最想听的那一首。';
    }
    if (today < 5) return '今天听了 $today 次，慢慢来，好歌不着急。';
    if (today < 20) return '今天 $today 次了，这些旋律都在替你记着今天的心情。';
    if (today < 50) return '今天 $today 次，音乐几乎没停过，这一天很有质感。';
    return '今天 $today 次 —— 耳机里住着一整个宇宙。';
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: dark
              ? [
                  const Color(0xFFFF5A73).withValues(alpha: 0.16),
                  const Color(0xFF7C6CFF).withValues(alpha: 0.10),
                ]
              : [
                  const Color(0xFFFF5A73).withValues(alpha: 0.09),
                  const Color(0xFF7C6CFF).withValues(alpha: 0.05),
                ],
        ),
        border: Border.all(
          color: const Color(0xFFFF5A73).withValues(alpha: dark ? 0.24 : 0.16),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 24,
            height: 24,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: const Color(0xFFFF5A73).withValues(alpha: 0.16),
            ),
            child: const Icon(Icons.graphic_eq_rounded,
                size: 14, color: Color(0xFFE8506A)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _text,
              style: TextStyle(
                fontSize: 12,
                height: 1.55,
                fontWeight: FontWeight.w600,
                color: dark
                    ? Colors.white.withValues(alpha: 0.88)
                    : const Color(0xFF4A4657),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Color _cardColor(bool dark) =>
    dark ? GuaziTone.darkCard : GuaziTone.lightCard;

class _Summary extends StatelessWidget {
  const _Summary({required this.stats, required this.dark});
  final ListenStats stats;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    Widget item(String label, int value, Color tint) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 16),
          decoration: BoxDecoration(
            color: _cardColor(dark),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: GuaziTone.line(Theme.of(context).brightness)),
          ),
          child: Column(
            children: [
              Text(
                '$value',
                style: TextStyle(
                  fontSize: 26,
                  height: 1.05,
                  fontWeight: FontWeight.w800,
                  color: tint,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  color: colors.onSurfaceVariantSummary,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Row(
      children: [
        item('今日', stats.today, const Color(0xFF3B7BFF)),
        const SizedBox(width: 10),
        item('本周', stats.week, const Color(0xFF2E9E6B)),
        const SizedBox(width: 10),
        item('本月', stats.month, const Color(0xFFB06BFF)),
      ],
    );
  }
}

class _TrendCard extends StatelessWidget {
  const _TrendCard({required this.values, required this.dark});
  final List<int> values;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final now = DateTime.now();
    final labels = List<String>.generate(7, (i) {
      final d = now.subtract(Duration(days: 6 - i));
      return i == 6 ? '今天' : '${d.month}/${d.day}';
    });
    final maxV = values.fold<int>(1, (a, b) => b > a ? b : a);

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      decoration: BoxDecoration(
        color: _cardColor(dark),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: GuaziTone.line(Theme.of(context).brightness)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '近 7 天听歌趋势',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              Text(
                '共 ${values.fold<int>(0, (a, b) => a + b)} 次',
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary,
                  fontSize: 12,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          SizedBox(
            height: 128,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: List<Widget>.generate(7, (i) {
                final v = values[i];
                final h = v == 0 ? 6.0 : 14 + (v / maxV) * 84;
                return Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        '$v',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: v == 0
                              ? colors.onSurfaceVariantSummary
                              : colors.onSurface,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Container(
                        height: h,
                        margin: const EdgeInsets.symmetric(horizontal: 6),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(7),
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: v == 0
                                ? [
                                    colors.onSurfaceVariantSummary
                                        .withValues(alpha: 0.18),
                                    colors.onSurfaceVariantSummary
                                        .withValues(alpha: 0.10),
                                  ]
                                : const [
                                    Color(0xFF3B7BFF),
                                    Color(0xFF7C6CFF),
                                  ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 7),
                      Text(
                        labels[i],
                        style: TextStyle(
                          fontSize: 10.5,
                          color: colors.onSurfaceVariantSummary,
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ),
          ),
        ],
      ),
    );
  }
}

class _TopCard extends StatelessWidget {
  const _TopCard({required this.songs, required this.dark});
  final List<TopSong> songs;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      decoration: BoxDecoration(
        color: _cardColor(dark),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: GuaziTone.line(Theme.of(context).brightness)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '我最常听的歌曲',
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          if (songs.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 26),
              child: Center(
                child: Text(
                  '还没有听歌记录，去放一首吧',
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.onSurfaceVariantSummary,
                  ),
                ),
              ),
            )
          else
            ...songs.asMap().entries.map((e) {
              final i = e.key;
              final s = e.value;
              final rankColor = i == 0
                  ? const Color(0xFFFF5A73)
                  : i == 1
                      ? const Color(0xFFFF8A3D)
                      : i == 2
                          ? const Color(0xFFE5A32B)
                          : colors.onSurfaceVariantSummary
                              .withValues(alpha: 0.65);
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    SizedBox(
                      width: 22,
                      child: Text(
                        '${i + 1}',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: rankColor,
                        ),
                      ),
                    ),
                    TrackCover(url: s.cover, size: 44, radius: 10),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.title.isEmpty ? '未知歌曲' : s.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.onSurface,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            s.artist.isEmpty ? '未知歌手' : s.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.onSurfaceVariantSummary,
                              fontSize: 11.5,
                            ),
                          ),
                          const SizedBox(height: 4),
                          // 每首一句不一样的寄语：行号错开文案，歌名嵌进句子里
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.format_quote_rounded,
                                size: 11,
                                color: const Color(0xFFFF7A59)
                                    .withValues(alpha: 0.7),
                              ),
                              const SizedBox(width: 2),
                              Expanded(
                                child: Text(
                                  songWhisper(
                                    index: i,
                                    title: s.title,
                                    count: s.count,
                                    artist: s.artist,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: colors.onSurfaceVariantSummary
                                        .withValues(alpha: 0.9),
                                    fontSize: 10.5,
                                    height: 1.4,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Text(
                      '${s.count} 次',
                      style: TextStyle(
                        color: colors.onSurfaceVariantSummary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              );
            }),
          const SizedBox(height: 4),
        ],
      ),
    );
  }
}
