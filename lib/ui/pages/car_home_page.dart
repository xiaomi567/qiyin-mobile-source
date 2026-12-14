import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/music_track.dart';
import '../../services/library_store.dart';
import '../../services/local_music_service.dart';
import '../../services/player_service.dart';
import '../../services/rank_service.dart';
import '../widgets/auto_image.dart';
import '../widgets/cloud_daily_section.dart';
import '../widgets/cloud_playlist_section.dart';
import '../widgets/track_cover.dart';
import 'car_player_page.dart';
import 'car_sheets_page.dart';
import 'local_music_page.dart';
import 'search_page.dart';
import 'sheet_page.dart';

/// 车机首页（Apple Music 版式重构）。
///
/// 版式参考 Apple Music「现在就听」：
///   · 左对齐的大标题 + 一句轻说明，不用卡片包着；
///   · 整条搜索胶囊；
///   · 「正在播放」大卡：封面贴在左侧（方形 + 投影），右侧信息与控制，
///     背景只有一张按封面取色的模糊层；
///   · 分区标题统一 26 / w800 / 负字距，卡片圆角收到 12，去掉描边，
///     靠封面本身和留白分层，比原来「每块都包一张卡」干净得多。
///
/// 功耗：以前这里 `watch<PlayerService>()`，播放时进度每秒 notify 一次，
/// 带 36 sigma 的背景模糊整块重做一遍 —— 车机上这是最费电的一处。
/// 现在改成 select 只订阅「当前歌曲」，并把模糊层放进 RepaintBoundary，
/// 只有换歌时才重绘一次；模糊半径同时降到 22，滚动时不再反复光栅化。
class CarHomePage extends StatefulWidget {
  const CarHomePage({super.key});

  @override
  State<CarHomePage> createState() => _CarHomePageState();
}

class _CarHomePageState extends State<CarHomePage> {
  late Future<List<MusicTrack>> _daily;

  /// 没在播放时，用推荐第一首的封面给顶部氛围卡垫个底，
  /// 免得首屏是一块纯色。
  String? _heroCover;

  @override
  void initState() {
    super.initState();
    _daily = context.read<RankService>().fetchDailySongs(limit: 10);
    _daily
        .then((list) {
          if (!mounted || list.isEmpty) return;
          setState(() => _heroCover = list.first.cover);
        })
        .catchError((_) {});
  }

  Future<void> _playAll(List<MusicTrack> list, String label) async {
    if (list.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$label还没有歌曲'),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }
    final player = context.read<PlayerService>();
    try {
      await player.playTrack(list.first, queue: list);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$label播放失败：$e')));
      return;
    }
    // 点完直接进播放页，车机上「有没有反应」一眼可见。
    if (!mounted) return;
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const CarPlayerPage()));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final library = context.watch<LibraryStore>();
    final local = LocalMusicService.instance.songs;
    final compact = MediaQuery.sizeOf(context).width < 700;
    final pad = EdgeInsets.fromLTRB(
      compact ? 18 : 32,
      compact ? 16 : 22,
      compact ? 18 : 32,
      compact ? 24 : 32,
    );

    return ListView(
      padding: pad,
      // 预构建多一点：车机 GPU 弱，滚到边界才建下一屏最容易「顿一下」
      cacheExtent: 400,
      children: [
        _pageTitle(scheme),
        SizedBox(height: compact ? 12 : 16),
        _searchBar(scheme, compact),
        SizedBox(height: compact ? 16 : 22),
        _nowPlayingCard(scheme, compact),
        SizedBox(height: compact ? 22 : 30),
        // ── 你的歌单 ─────────────────────────────────────────────
        _sectionTitle(scheme, '你的歌单', '点封面直接放'),
        const SizedBox(height: 12),
        _sheetRow(scheme, library),
        SizedBox(height: compact ? 24 : 32),
        // ── 云播推荐 / 云端歌单（四家平台） ────────────────────────
        const CloudDailySection(),
        const SizedBox(height: 10),
        const CloudPlaylistSection(),
        SizedBox(height: compact ? 24 : 32),
        // ── 为你推荐 ─────────────────────────────────────────────
        _sectionTitle(scheme, '为你推荐', '每天换一批'),
        const SizedBox(height: 12),
        _dailyRow(scheme),
        SizedBox(height: compact ? 24 : 32),
        // ── 快捷入口 ─────────────────────────────────────────────
        _sectionTitle(scheme, '快捷入口', '最近 / 本地 / 收藏'),
        const SizedBox(height: 12),
        _quickRow(scheme, library, local),
        SizedBox(height: compact ? 12 : 18),
      ],
    );
  }

  // ───────────────────────── 顶部 ─────────────────────────

  /// Apple Music 式的大标题：左对齐、超大、无卡片。
  Widget _pageTitle(ColorScheme scheme) {
    final hour = DateTime.now().hour;
    final hello = hour < 6
        ? '夜深了'
        : hour < 11
        ? '早上好'
        : hour < 14
        ? '中午好'
        : hour < 19
        ? '下午好'
        : '晚上好';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '现在就听',
          style: TextStyle(
            fontSize: 32,
            height: 1.12,
            letterSpacing: -0.8,
            fontWeight: FontWeight.w800,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '$hello · 路上想听什么，说一声就行',
          style: TextStyle(
            fontSize: 14,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
        ),
      ],
    );
  }

  /// 整条可点的大号搜索胶囊（Apple Music 顶部搜索条同款圆角）。
  Widget _searchBar(ColorScheme scheme, bool compact) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const SearchPage(initialSource: 'sd')),
      ),
      child: Container(
        height: compact ? 48 : 54,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            Icon(
              Icons.search_rounded,
              size: 22,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '搜索歌曲、歌手、歌单',
                style: TextStyle(
                  fontSize: 14.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ───────────────────── 正在播放（大卡） ─────────────────────

  Widget _nowPlayingCard(ColorScheme scheme, bool compact) {
    // 只订阅当前歌曲：进度每秒 notify 不会再把这张卡（含模糊背景）重绘。
    final track = context.select<PlayerService, MusicTrack?>((p) => p.current);
    final playing = context.select<PlayerService, bool>((p) => p.isPlaying);
    final library = context.watch<LibraryStore>();
    final cover = track?.cover ?? _heroCover ?? '';
    final fav = track != null && library.isFavorite(track);

    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: SizedBox(
        height: compact ? 176 : 208,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 底色：即使没有封面也是一块稳定的深色渐变
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF26262B), Color(0xFF121215)],
                ),
              ),
            ),
            // 封面模糊层：独立重绘边界 + 低分辨率解码。
            // 只有 cover 变化才重新光栅化，滚动时直接复用位图。
            if (cover.isNotEmpty)
              RepaintBoundary(
                child: ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                  child: AutoImage(
                    imageUrl: cover,
                    fit: BoxFit.cover,
                    memCacheWidth: 260,
                    fadeInDuration: Duration.zero,
                  ),
                ),
              ),
            // 压暗 + 右侧渐隐，保证文字对比度
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    Color(0xE60C0C0F),
                    Color(0xCC0C0C0F),
                    Color(0x730C0C0F),
                  ],
                  stops: [0.0, 0.5, 1.0],
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                compact ? 18 : 24,
                compact ? 16 : 20,
                compact ? 18 : 22,
                compact ? 16 : 20,
              ),
              child: Row(
                children: [
                  _coverBlock(cover, compact),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          track == null ? '还没开始播放' : '正在播放',
                          style: TextStyle(
                            fontSize: 11.5,
                            letterSpacing: 1.4,
                            fontWeight: FontWeight.w700,
                            color: Colors.white.withValues(alpha: 0.55),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          track?.title ?? '从每日推荐开始',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: compact ? 20 : 23,
                            height: 1.2,
                            letterSpacing: -0.3,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          track == null
                              ? '开车听点稳的 · 音量适中更安全'
                              : (track.artist.isEmpty ? '未知歌手' : track.artist),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            color: Colors.white.withValues(alpha: 0.62),
                          ),
                        ),
                        SizedBox(height: compact ? 12 : 16),
                        Row(
                          children: [
                            _circleButton(
                              icon: playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              filled: true,
                              onTap: () {
                                if (track != null) {
                                  context.read<PlayerService>().toggle();
                                } else {
                                  _playDailyFromStart();
                                }
                              },
                            ),
                            const SizedBox(width: 10),
                            _circleButton(
                              icon: fav
                                  ? Icons.favorite_rounded
                                  : Icons.favorite_border_rounded,
                              onTap: track == null
                                  ? null
                                  : () => library.toggleFavorite(track),
                            ),
                            const SizedBox(width: 10),
                            _circleButton(
                              icon: Icons.queue_music_rounded,
                              onTap: track == null
                                  ? null
                                  : () => Navigator.of(context).push(
                                      MaterialPageRoute(
                                        builder: (_) => const CarPlayerPage(),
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
          ],
        ),
      ),
    );
  }

  Widget _coverBlock(String cover, bool compact) {
    final size = compact ? 112.0 : 136.0;
    if (cover.isEmpty) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(
          Icons.album_rounded,
          size: size * 0.38,
          color: Colors.white.withValues(alpha: 0.35),
        ),
      );
    }
    return TrackCover(url: cover, size: size, radius: 12, shadow: true);
  }

  Widget _circleButton({
    required IconData icon,
    required VoidCallback? onTap,
    bool filled = false,
  }) {
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: filled
              ? Colors.white
              : Colors.white.withValues(alpha: onTap == null ? 0.06 : 0.14),
        ),
        child: Icon(
          icon,
          size: 24,
          color: filled
              ? const Color(0xFF0B0B0D)
              : Colors.white.withValues(alpha: onTap == null ? 0.3 : 0.95),
        ),
      ),
    );
  }

  Future<void> _playDailyFromStart() async {
    final list = await _daily;
    if (!mounted) return;
    _playAll(list, '每日推荐');
  }

  // ───────────────────── 分区标题 ─────────────────────

  Widget _sectionTitle(ColorScheme scheme, String title, String sub) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 24,
            height: 1.1,
            letterSpacing: -0.6,
            fontWeight: FontWeight.w800,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(width: 10),
        Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Text(
            sub,
            style: TextStyle(
              fontSize: 12.5,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
            ),
          ),
        ),
      ],
    );
  }

  // ───────────────────── 你的歌单 ─────────────────────

  Widget _sheetRow(ColorScheme scheme, LibraryStore library) {
    final sheets = library.sheets;
    if (sheets.isEmpty) {
      return InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => const CarSheetsPage())),
        child: Container(
          height: 96,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            '还没有歌单 · 进去新建一个',
            style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    return SizedBox(
      height: 210,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        cacheExtent: 400,
        itemCount: sheets.length,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
        itemBuilder: (context, i) {
          final s = sheets[i];
          return _CoverCard(
            cover: s.cover,
            title: s.title,
            subtitle: '${s.count} 首',
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => SheetPage(sheet: s))),
          );
        },
      ),
    );
  }

  // ───────────────────── 为你推荐 ─────────────────────

  Widget _dailyRow(ColorScheme scheme) {
    return SizedBox(
      height: 214,
      child: FutureBuilder<List<MusicTrack>>(
        future: _daily,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return _skeleton(scheme);
          }
          final list = snap.data ?? const <MusicTrack>[];
          if (list.isEmpty) {
            return Center(
              child: Text(
                '推荐加载失败，检查网络后下拉重试',
                style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
              ),
            );
          }
          return ListView.separated(
            scrollDirection: Axis.horizontal,
            cacheExtent: 400,
            itemCount: list.length,
            separatorBuilder: (_, _) => const SizedBox(width: 14),
            itemBuilder: (context, i) {
              final t = list[i];
              return _CoverCard(
                cover: t.cover,
                title: t.title,
                subtitle: t.artist,
                onTap: () => _playAll(list, '推荐'),
              );
            },
          );
        },
      ),
    );
  }

  Widget _skeleton(ColorScheme scheme) {
    return ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: 5,
      separatorBuilder: (_, _) => const SizedBox(width: 14),
      itemBuilder: (_, _) => Container(
        width: 150,
        decoration: BoxDecoration(
          color: scheme.onSurface.withValues(alpha: 0.045),
          borderRadius: BorderRadius.circular(12),
        ),
      ),
    );
  }

  // ───────────────────── 快捷入口 ─────────────────────

  Widget _quickRow(
    ColorScheme scheme,
    LibraryStore library,
    List<dynamic> localSongs,
  ) {
    return SizedBox(
      height: 92,
      child: Row(
        children: [
          Expanded(
            child: _QuickCard(
              icon: Icons.history_rounded,
              title: '最近播放',
              subtitle: library.recent.isEmpty
                  ? '还没有记录'
                  : '${library.recent.length} 首',
              tint: const Color(0xFF4C8DFF),
              onTap: () => _playAll(library.recent, '最近播放'),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: _QuickCard(
              icon: Icons.sd_storage_rounded,
              title: '本地音乐',
              subtitle: localSongs.isEmpty
                  ? '未扫描到歌曲'
                  : '${localSongs.length} 首',
              tint: const Color(0xFF3FBF8F),
              onTap: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const LocalMusicPage())),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: _QuickCard(
              icon: Icons.favorite_rounded,
              title: '我的收藏',
              subtitle: library.favorites.isEmpty
                  ? '还没有收藏'
                  : '${library.favorites.length} 首',
              tint: const Color(0xFFE4637A),
              onTap: () => _playAll(library.favorites, '收藏'),
            ),
          ),
        ],
      ),
    );
  }
}

/// 封面卡：Apple Music 的专辑 / 歌单砖块 —— 方形封面 + 两行文字，无描边。
class _CoverCard extends StatelessWidget {
  const _CoverCard({
    required this.cover,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final String? cover;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: 150,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TrackCover(url: cover, size: 150, radius: 12, shadow: true),
            const SizedBox(height: 9),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.62),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 快捷入口：紧凑横条卡（图标 + 标题 + 数量），三张一排。
class _QuickCard extends StatelessWidget {
  const _QuickCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.tint,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color tint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: Colors.white.withValues(alpha: 0.05),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 24, color: tint),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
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
