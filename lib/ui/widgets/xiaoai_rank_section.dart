import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/music_track.dart';
import '../../services/player_service.dart';
import '../../services/rank_service.dart';
import '../pages/xiaoai_rank_page.dart';

/// 音乐榜单：把原来只在「小爱协同」页里的热门榜单恢复到首页，
/// 位置紧跟云播推荐、排在「我的歌单」上方，标题 / 留白与其它板块一致。
///
/// 榜单同时展示网易云 / 酷狗 / QQ 三个平台的热门榜，卡片名带平台前缀。
/// 榜单接口慢，首帧不参与加载：等首屏铺好再延迟拉取，
/// 拿不到就整块收起，不占首页位置。
class XiaoaiRankSection extends StatefulWidget {
  const XiaoaiRankSection({super.key});

  @override
  State<XiaoaiRankSection> createState() => _XiaoaiRankSectionState();
}

class _XiaoaiRankSectionState extends State<XiaoaiRankSection> {
  List<({RankItem rank, List<MusicTrack> songs})> _previews = const [];
  bool _loading = true;

  /// 首页聚合展示的平台：网易云 / 酷狗 / QQ，每个平台取前 2 个榜。
  static const List<String> _platforms = ['wy', 'kg', 'tx'];

  @override
  void initState() {
    super.initState();
    // 首屏先让位给云播推荐 / 我的歌单，榜单稍后再取
    unawaited(Future<void>.delayed(const Duration(milliseconds: 900), _load));
  }

  Future<void> _load() async {
    if (!mounted) return;
    try {
      final service = context.read<RankService>();
      final groups = await Future.wait(
        _platforms.map(
          (p) => service.fetchChartPreviews(p, limit: 3),
        ),
      );
      if (!mounted) return;
      final merged = <({RankItem rank, List<MusicTrack> songs})>[];
      for (final g in groups) {
        // 每个平台最多取 2 个榜，避免首页横向列表过长。
        merged.addAll(g.take(2));
      }
      setState(() {
        _previews = merged;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  void _openAll() {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => XiaoaiRankPage(
        platform: _platforms.first,
        platformName: _platformName(_platforms.first),
      ),
    ));
  }

  static String _platformName(String p) => switch (p) {
        'qq' || 'tx' => 'QQ音乐',
        'wy' => '网易云',
        'kg' => '酷狗音乐',
        'qs' => '汽水音乐',
        _ => '热门',
      };

  /// 卡片名加平台前缀，区分「网易云·热歌榜」「酷狗·飙升榜」等。
  static String _rankTitle(RankItem rank) {
    final p = _platformName(rank.platform);
    if (p == '热门') return rank.name;
    return '$p·${rank.name}';
  }

  @override
  Widget build(BuildContext context) {
    if (!_loading && _previews.isEmpty) return const SizedBox.shrink();
    final colors = MiuixTheme.of(context).colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 12, 10),
          child: Row(
            children: [
              Text('音乐榜单',
                  style: TextStyle(
                      color: colors.onSurface,
                      fontSize: 21,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.2)),
              const SizedBox(width: 8),
              Text('CHARTS',
                  style: TextStyle(
                      color: colors.onSurfaceVariantSummary.withValues(
                          alpha: 0.7),
                      fontSize: 11,
                      letterSpacing: 1.2,
                      fontWeight: FontWeight.w600)),
              const Spacer(),
              InkWell(
                onTap: _openAll,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Text('更多',
                      style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 13)),
                ),
              ),
            ],
          ),
        ),
        if (_loading)
          const SizedBox(
              height: 206,
              child: Center(
                  child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2))))
        else
          SizedBox(
            height: 206,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              itemCount: _previews.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, i) {
                final item = _previews[i];
                final labelRank = RankItem(
                  id: item.rank.id,
                  name: _rankTitle(item.rank),
                  platform: item.rank.platform,
                  update: item.rank.update,
                );
                return ChartCard(
                  rank: labelRank,
                  songs: item.songs,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => XiaoaiRankPage(
                        platform: item.rank.platform,
                        platformName: _platformName(item.rank.platform),
                      ),
                    ),
                  ),
                  onPlay: (idx) => context.read<PlayerService>().playTrack(
                        item.songs[idx],
                        queue: item.songs,
                      ),
                );
              },
            ),
          ),
      ],
    );
  }
}
