import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/music_sheet.dart';
import '../../models/music_track.dart';
import '../../plugins/plugin_manager.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../../services/qishui_recommend.dart';
import '../../services/rank_service.dart';
import 'sheet_page.dart';
import 'player_page.dart';

/// 聚合音乐榜单：QQ / 酷狗 / 苹果 / 汽水，每平台 3 个榜。
class RanksPage extends StatefulWidget {
  const RanksPage({super.key, this.initialPlatform = 'tx'});

  final String initialPlatform;

  @override
  State<RanksPage> createState() => _RanksPageState();
}

class _RanksPageState extends State<RanksPage> {
  static const List<({String id, String name, String hint, Color color})>
      _platforms = [
    (id: 'tx', name: 'QQ 音乐', hint: '3 个官方榜', color: Color(0xFF31C27C)),
    (id: 'kg', name: '酷狗音乐', hint: '3 个官方榜', color: Color(0xFF2CA2F9)),
    (id: 'apple', name: '苹果音乐', hint: '3 个国家榜', color: Color(0xFFFA2D48)),
    (id: 'qs', name: '汽水音乐', hint: '3 个官方榜', color: Color(0xFF00E5C3)),
  ];

  late String _platform = widget.initialPlatform;
  late Future<List<RankItem>> _ranks = _load();
  bool _loading = false;

  /// 汽水榜单缓存：推荐流很慢，10 分钟内重复点同一个榜直接秒开
  static final Map<String, List<MusicTrack>> _qsCache = {};
  static final Map<String, DateTime> _qsAt = {};

  Future<List<RankItem>> _load() async {
    final all = await context.read<RankService>().fetchAllRanks();
    // 华为 / Embeat 已从榜单体系移除，这里再过滤一次远端可能带回来的条目。
    return all
        .where((r) => RankService.rankPlatformVisible(r.platform))
        .toList(growable: false);
  }

  Future<void> _open(RankItem rank) async {
    if (_loading) return;
    final qs = rank.platform == 'qs';
    if (qs) {
      await _openQishui(rank);
      return;
    }

    setState(() => _loading = true);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final tracks = await context.read<RankService>().fetchRankSongs(rank);
      if (!mounted) return;
      setState(() => _loading = false);
      if (tracks.isEmpty) {
        messenger.showSnackBar(
          SnackBar(content: Text('${rank.name}暂时取不到歌，换个榜试试')),
        );
        return;
      }
      navigator.push(
        appleRoute(SheetPage(
            sheet: MusicSheet(
              id: 'rank-${rank.platform}-${rank.id}',
              title: rank.name,
              author: '${_platformName(rank.platform)}榜单',
              cover: rank.cover ?? tracks.first.cover,
              tracks: tracks,
              source: tracks.first.source,
            ),
          )),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      messenger.showSnackBar(SnackBar(content: Text('加载失败：$e')));
    }
  }

  String _platformName(String id) {
    for (final p in _platforms) {
      if (p.id == id) return p.name;
    }
    return '';
  }

  /// 汽水没有公开榜单目录，用官方推荐流的三种模式各取一批。
  Future<void> _openQishui(RankItem rank) async {
    final manager = context.read<PluginManager>();
    // 同样不依赖「内置汽水必须就绪」：导入的汽水脚本也算，没加载就当场拉起来。
    final plugin = await manager.qishuiPlayable();
    if (plugin == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('没找到可用的汽水插件，在「音源管理」里把汽水打开即可')),
      );
      return;
    }
    if (!mounted) return;
    setState(() => _loading = true);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      // 命中缓存直接开，避免每次点都重新跑推荐流（那个要连打十几次接口）
      final cached = _qsCache[rank.id];
      final cachedAt = _qsAt[rank.id];
      if (cached != null &&
          cached.isNotEmpty &&
          cachedAt != null &&
          DateTime.now().difference(cachedAt) < const Duration(minutes: 30)) {
        setState(() => _loading = false);
        _pushQishui(navigator, rank, cached);
        return;
      }

      // 榜单必须「像榜单」：只用官方榜单名检索，结果按官方返回顺序，
      // 不再混推荐流（推荐流每批都随机，之前点两次顺序完全不同，
      // 看着就不像榜单）。搜索为空时才退回推荐流补位。
      var tracks = const <MusicTrack>[];
      if (plugin.sources.isNotEmpty) {
        try {
          tracks = await plugin
              .search(plugin.sources.first.id, _qishuiKeyword(rank.id), page: 1)
              .timeout(const Duration(seconds: 10));
        } catch (_) {}
      }
      if (tracks.isEmpty) {
        try {
          tracks = await QishuiRecommend.instance.nextBatch(
            plugin: plugin,
            library: context.read<LibraryStore>(),
            mode: rank.id,
            size: 30,
          );
        } catch (_) {}
      }

      if (!mounted) return;
      setState(() => _loading = false);
      if (tracks.isEmpty) {
        messenger.showSnackBar(
          const SnackBar(content: Text('汽水没取到歌，请到音源页登录汽水后再试')),
        );
        return;
      }
      _qsCache[rank.id] = tracks;
      _qsAt[rank.id] = DateTime.now();
      final player = context.read<PlayerService>();
      // 续推必须用「首屏这批歌真正的来源插件」。
      // 原来写死 manager.qishui（内置汽水），EM 独占模式内置插件不创建，
      // 这里恒为 null → 播完一批后补不到歌，点「下一首」就没反应。
      player.queueExtender = () => QishuiRecommend.instance.nextBatch(
            plugin: plugin,
            library: context.read<LibraryStore>(),
            mode: rank.id,
            size: 30,
          );
      // 和其他平台一致：先给歌单列表，用户点哪首播哪首
      _pushQishui(navigator, rank, tracks);
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      messenger.showSnackBar(
        SnackBar(content: Text('汽水加载失败：$e')),
      );
    }
  }

  void _pushQishui(
    NavigatorState navigator,
    RankItem rank,
    List<MusicTrack> tracks,
  ) {
    navigator.push(
      appleRoute(SheetPage(
          sheet: MusicSheet(
            id: 'qs-${rank.id}',
            title: rank.name,
            author: '汽水音乐榜单',
            cover: tracks.first.cover,
            tracks: tracks,
            source: tracks.first.source,
          ),
        )),
    );
  }

  String _qishuiKeyword(String mode) {
    switch (mode) {
      case 'fresh':
        return '新歌榜';
      case 'rise':
        return '飙升榜';
      default:
        return '热歌榜';
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final platform = _platforms.firstWhere(
      (p) => p.id == _platform,
      orElse: () => _platforms.first,
    );

    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        backgroundColor: colors.background,
        elevation: 0,
        title: const Text(
          '音乐榜单',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
      ),
      body: Stack(
        children: [
          Column(
            children: [
              SizedBox(
                height: 38,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: _platforms.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, i) {
                    final p = _platforms[i];
                    final active = p.id == _platform;
                    return GestureDetector(
                      onTap: () => setState(() => _platform = p.id),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: active
                              ? p.color
                              : colors.surfaceContainerHighest
                                  .withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(19),
                        ),
                        child: Text(
                          p.name,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight:
                                active ? FontWeight.w700 : FontWeight.w500,
                            color: active ? Colors.white : colors.onSurface,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: FutureBuilder<List<RankItem>>(
                  future: _ranks,
                  builder: (context, snapshot) {
                    final all = snapshot.data ?? const <RankItem>[];
                    final list =
                        all.where((r) => r.platform == _platform).toList();
                    if (snapshot.connectionState == ConnectionState.waiting &&
                        list.isEmpty) {
                      return const Center(
                        child: SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      );
                    }
                    if (list.isEmpty) {
                      return Center(
                        child: Text(
                          '${platform.hint}加载中…',
                          style: TextStyle(
                            fontSize: 13,
                            color: colors.onSurfaceVariantSummary,
                          ),
                        ),
                      );
                    }
                    return ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 120),
                      itemCount: list.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, i) => _card(
                        colors,
                        list[i],
                        platform.color,
                        i + 1,
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
          if (_loading)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: 0.32),
                child: const Center(
                  child: SizedBox(
                    width: 26,
                    height: 26,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _card(
    MiuixColors colors,
    RankItem rank,
    Color tint,
    int index,
  ) {
    return GestureDetector(
      onTap: () => _open(rank),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          gradient: LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [
              Color.lerp(tint, colors.background, 0.72)!,
              colors.surfaceContainerHighest.withValues(alpha: 0.42),
            ],
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Text(
                '0$index',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: tint,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    rank.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: colors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${rank.update.isEmpty ? '每天更新' : rank.update} · 点击查看',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: colors.onSurfaceVariantSummary,
            ),
          ],
        ),
      ),
    );
  }
}
