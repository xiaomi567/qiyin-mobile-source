import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/music_track.dart';
import '../../models/music_sheet.dart';
import '../../services/library_store.dart';
import '../../services/license_service.dart';
import '../../services/local_music_service.dart';
import '../../services/player_service.dart';
import '../../services/rank_service.dart';
import '../widgets/cloud_daily_section.dart';
import '../widgets/cloud_playlist_section.dart';
import '../widgets/bubble_pro_sections.dart';
import '../widgets/qishui_roam_section.dart';
import '../widgets/miu_title_block.dart';
import '../widgets/track_cover.dart';
import 'daily_page.dart';
import 'local_music_page.dart';
import 'player_page.dart';
import 'ranks_page.dart';
import 'search_page.dart';
import 'sheet_page.dart';

/// 平板首页：参考网易云音乐 Pad 端的大屏排版。
///
/// 与手机版的区别不是「把列表拉宽」，而是把首屏当成一块杂志版面来排：
/// 顶部是通栏的「每日推荐」大卡（大封面 + 渐变底色），
/// 下面依次是推荐歌单、最近播放 / 本地音乐（左右并列）、排行榜、新碟上架。
/// 所有横向模块固定高度、单层纵向滚动，平板上一屏能扫到 4~5 个模块，
/// 不需要来回切页就能决定放什么。
class PadHomePage extends StatefulWidget {
  const PadHomePage({super.key});

  @override
  State<PadHomePage> createState() => _PadHomePageState();
}

class _PadHomePageState extends State<PadHomePage> {
  late Future<List<MusicTrack>> _daily;
  late Future<List<RecommendedSheet>> _sheets;
  late Future<List<RankItem>> _ranks;
  late Future<List<MusicTrack>> _newSongs;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  /// 1.51f 懒加载：首屏只让 _Hero 的每日推荐立即加载，其余分区错峰，
  /// 避免首帧同时发多路网络 + 解码多组封面造成的下滑卡顿。
  void _reload() {
    final service = context.read<RankService>();
    _daily = service.fetchDailySongs(limit: 24);
    _sheets = Future<List<RecommendedSheet>>.delayed(
      const Duration(milliseconds: 500),
      () => service.fetchRecommendedSheets(limit: 12),
    );
    _ranks = Future<List<RankItem>>.delayed(
      const Duration(milliseconds: 800),
      () => service.fetchAllRanks(),
    );
    _newSongs = Future<List<MusicTrack>>.delayed(
      const Duration(milliseconds: 1100),
      () => service.fetchNewSongs(limit: 12),
    );
  }

  Future<void> _refresh() async {
    setState(_reload);
    // 与手机版一致：刷新时给网络层一个明确的结束点，指示器不会卡住。
    await Future.wait<void>([
      _daily.then((_) {}).catchError((_) {}),
      _sheets.then((_) {}).catchError((_) {}),
    ]);
  }

  void _playAll(List<MusicTrack> list, String label) {
    if (list.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$label还没有歌曲'),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }
    context.read<PlayerService>().playTrack(list.first, queue: list);
  }

  void _push(Widget page) {
    Navigator.of(context).push(appleRoute(page));
  }

  Future<void> _openSheet(RecommendedSheet sheet) async {
    final service = context.read<RankService>();
    _push(
      _SheetLoadingPage(
        title: sheet.name,
        cover: sheet.cover,
        loader: () => service.fetchSongs(sheet.id),
        sheetId: 'wy-${sheet.id}',
        author: '网易云歌单',
        source: 'wy',
      ),
    );
  }

  Future<void> _openRank(RankItem rank) async {
    if (rank.platform == 'qs') {
      _push(const RanksPage(initialPlatform: 'qs'));
      return;
    }
    final service = context.read<RankService>();
    _push(
      _SheetLoadingPage(
        title: rank.name,
        cover: rank.cover,
        loader: () => service.fetchRankSongs(rank),
        sheetId: 'rank-${rank.platform}-${rank.id}',
        author: '榜单 · ${rank.update}',
        source: rank.platform,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 1.51c：只订阅实际用到的字段，播放器高频 notify（进度 / 400ms 轮询）
    // 和收藏变更不再让整个平板首页重建，滑动更稳。
    final recent = context.select<LibraryStore, List<MusicTrack>>((l) => l.recent);
    final localSvc = LocalMusicService.instance;
    final localSongs = localSvc.songs
        .map(localSvc.toTrack)
        .toList(growable: false);
    final scheme = Theme.of(context).colorScheme;
    final hasMini = context.select<PlayerService, bool>((p) => p.current != null);

    return RefreshIndicator(
      onRefresh: _refresh,
      color: scheme.primary,
      child: LayoutBuilder(
        builder: (context, c) {
          // 右栏宽度：1120 上限内做两档密度，窄分屏时卡片略小但不等比缩成一条。
          // 竖屏即使够宽也不算 wide —— 竖屏没有左控制台，要显示「继续播放」卡。
          final portrait =
              MediaQuery.sizeOf(context).height >
              MediaQuery.sizeOf(context).width;
          final wide = !portrait && c.maxWidth >= 760;
          final gutter = wide ? 22.0 : 14.0;
          final posterW = wide ? 214.0 : 156.0;

          return ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              wide ? 36 : 18,
              14,
              wide ? 36 : 18,
              // 底部给迷你播放条让位，最后一行不会被浮条压住
              28,
            ),
            children: [
              _Header(
                onSearch: () => Navigator.of(context).push(
                  searchRoute<void>(
                    const SearchPage(initialSource: 'wy', autofocus: true),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              // 竖屏没有左栏，把「正在播放」做成一张宽卡顶在首屏；
              // 横屏这块信息在左控制台里，不重复出现。
              if (!wide && hasMini) ...[
                const _ResumeCard(),
                const SizedBox(height: 18),
              ],
              _Hero(
                daily: _daily,
                onPlay: (list) => _playAll(list, '每日推荐'),
                onOpen: () => _push(const DailyPage()),
              ),
              const SizedBox(height: 30),
              // ── 云播推荐 / 音乐榜单 / 我的歌单 ─────────────────────
              // 与手机版同源的三整块内容卡片，宽屏下限制最大宽度居中，
              // 避免横向列表在平板上被拉成一整条、封面糊成一片。
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1120),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: const [
                      // 云播推荐是会员专属，未激活不展示（与手机版一致）。
                      _PremiumCloudDaily(),
                      SizedBox(height: 6),
                      // 汽水音乐榜：气泡水Pro 三套榜单（热歌 / 新歌 / 欧美）。
                      BubbleChartSection(),
                      SizedBox(height: 14),
                      // 汽水推荐漫游：对齐气泡水Pro 智能推荐面板。
                      QishuiRoamSection(),
                      SizedBox(height: 14),
                      // 汽水精选歌单：气泡水Pro 精选歌单，不定时换一批。
                      BubblePlaylistSection(),
                      SizedBox(height: 14),
                      // 我的歌单：1.51c 按需求移到精选榜单 / 精选歌单下方。
                      CloudPlaylistSection(),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 30),
              _SectionTitle(
                title: '为你推荐',
                subtitle: '按你最近的收听换一批',
                trailing: '更多',
                onTrailing: () => _push(const RanksPage(initialPlatform: 'wy')),
              ),
              const SizedBox(height: 14),
              _SheetRail(
                future: _sheets,
                width: posterW,
                gutter: gutter,
                onOpen: _openSheet,
              ),
              const SizedBox(height: 30),
              _TwinPanels(
                gutter: gutter,
                left: _MiniRail(
                  title: '最近播放',
                  subtitle: recent.isEmpty
                      ? '还没有记录'
                      : '${recent.length} 首',
                  tracks: recent,
                  accent: const Color(0xFF4C8DFF),
                  emptyHint: '随便放一首，这里就会留下痕迹',
                  onPlayAll: () => _playAll(recent, '最近播放'),
                  onMore: () => _push(const LocalMusicPage()),
                ),
                right: _MiniRail(
                  title: '本地音乐',
                  subtitle: localSongs.isEmpty
                      ? '未扫描到歌曲'
                      : '${localSongs.length} 首',
                  tracks: localSongs,
                  accent: const Color(0xFF3FBF8F),
                  emptyHint: '把音乐放进存储后重新扫描',
                  onPlayAll: () => _playAll(localSongs, '本地音乐'),
                  onMore: () => _push(const LocalMusicPage()),
                ),
              ),
              const SizedBox(height: 30),
              _SectionTitle(
                title: '排行榜',
                subtitle: '各平台实时榜单',
                trailing: '全部榜单',
                onTrailing: () => _push(const RanksPage()),
              ),
              const SizedBox(height: 14),
              _RankRail(future: _ranks, onOpen: _openRank, gutter: gutter),
              const SizedBox(height: 30),
              _SectionTitle(title: '新碟上架', subtitle: '最近发行的专辑与单曲'),
              const SizedBox(height: 14),
              _NewSongRail(
                future: _newSongs,
                width: posterW,
                gutter: gutter,
                onPlay: (t, list) =>
                    context.read<PlayerService>().playTrack(t, queue: list),
              ),
              const SizedBox(height: 10),
            ],
          );
        },
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 云播推荐（会员门控）
// 与手机版 home_page 一致：云播推荐是会员专属，未激活时整块收起。
class _PremiumCloudDaily extends StatelessWidget {
  const _PremiumCloudDaily();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: LicenseService.instance,
      builder: (context, _) {
        if (!LicenseService.instance.premium) {
          return const SizedBox.shrink();
        }
        return const CloudDailySection();
      },
    );
  }
}

// ────────────────────────────────────────────────────────────── 顶栏

class _Header extends StatelessWidget {
  const _Header({required this.onSearch});

  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 8),
      child: Row(
        children: [
          Flexible(
            child: MiuTitleBlock(
              icon: Icons.explore_rounded,
              title: '发现',
              subtitle: 'DISCOVER · ${_greeting()}',
            ),
          ),
          const Spacer(),
          // 搜索：圆形按钮
          InkWell(
            onTap: onSearch,
            customBorder: const CircleBorder(),
            child: Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: scheme.onSurface.withValues(alpha: 0.055),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.search_rounded,
                size: 21,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.9),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _greeting() {
    final h = DateTime.now().hour;
    if (h < 6) return '夜深了';
    if (h < 11) return '早上好';
    if (h < 14) return '中午好';
    if (h < 18) return '下午好';
    if (h < 22) return '晚上好';
    return '夜里好';
  }
}

// ────────────────────────────────────────────────────────────── 每日推荐大卡

class _Hero extends StatelessWidget {
  const _Hero({
    required this.daily,
    required this.onPlay,
    required this.onOpen,
  });

  final Future<List<MusicTrack>> daily;
  final ValueChanged<List<MusicTrack>> onPlay;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<MusicTrack>>(
      future: daily,
      builder: (context, snap) {
        final list = snap.data ?? const <MusicTrack>[];
        final first = list.isEmpty ? null : list.first;
        final tint = const Color(0xFF35406B);

        return Container(
          height: 264,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                tint.withValues(alpha: 0.92),
                const Color(0xFF1B2233).withValues(alpha: 0.96),
              ],
            ),
            boxShadow: [
              BoxShadow(
                color: tint.withValues(alpha: 0.28),
                blurRadius: 26,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: Stack(
              children: [
                // 一层极淡的纹理，避免大面积纯色显得空
                Positioned(
                  right: -60,
                  top: -80,
                  child: Container(
                    width: 300,
                    height: 300,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: 0.045),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Row(
                    children: [
                      // 大封面：点封面直接开播，点右侧进每日页
                      GestureDetector(
                        onTap: () => onPlay(list),
                        child: Container(
                          width: 214,
                          height: 214,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(22),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.35),
                                blurRadius: 22,
                                offset: const Offset(0, 10),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(18),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                TrackCover(
                                  url: first?.cover,
                                  size: 214,
                                  radius: 22,
                                ),
                                Positioned(
                                  right: 10,
                                  bottom: 10,
                                  child: Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: Colors.white.withValues(
                                        alpha: 0.92,
                                      ),
                                    ),
                                    child: const Icon(
                                      Icons.play_arrow_rounded,
                                      size: 26,
                                      color: Color(0xFF1B2233),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 22),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: const Text(
                                    '每日推荐',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  '${DateTime.now().month} 月 ${DateTime.now().day} 日',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.white.withValues(alpha: 0.62),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            Text(
                              first == null
                                  ? '今天的推荐正在路上'
                                  : (first.title.isEmpty
                                        ? '每日推荐'
                                        : first.title),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 31,
                                height: 1.25,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.3,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '根据最近 30 天的收听生成 · '
                              '${list.isEmpty ? '30' : list.length} 首',
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.white.withValues(alpha: 0.66),
                              ),
                            ),
                            const SizedBox(height: 18),
                            Row(
                              children: [
                                _HeroButton(
                                  icon: Icons.play_arrow_rounded,
                                  label: '立即播放',
                                  filled: true,
                                  onTap: () => onPlay(list),
                                ),
                                const SizedBox(width: 12),
                                _HeroButton(
                                  icon: Icons.queue_music_rounded,
                                  label: '查看歌单',
                                  onTap: onOpen,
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
      },
    );
  }
}

class _HeroButton extends StatelessWidget {
  const _HeroButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.filled = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(13),
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        decoration: BoxDecoration(
          color: filled ? Colors.white : Colors.white.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(13),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: filled ? const Color(0xFF1B2233) : Colors.white,
            ),
            const SizedBox(width: 7),
            Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: filled ? const Color(0xFF1B2233) : Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 分区标题

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTrailing,
  });

  final String title;
  final String? subtitle;
  final String? trailing;
  final VoidCallback? onTrailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.35,
            color: scheme.onSurface,
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ),
          ),
        ] else
          const Spacer(),
        if (trailing != null)
          InkWell(
            onTap: onTrailing,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: [
                  Text(
                    trailing!,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 17,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

// ────────────────────────────────────────────────────────────── 推荐歌单横滑

class _SheetRail extends StatelessWidget {
  const _SheetRail({
    required this.future,
    required this.width,
    required this.gutter,
    required this.onOpen,
  });

  final Future<List<RecommendedSheet>> future;
  final double width;
  final double gutter;
  final ValueChanged<RecommendedSheet> onOpen;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: width + 74,
      child: FutureBuilder<List<RecommendedSheet>>(
        future: future,
        builder: (context, snap) {
          final list = snap.data ?? const <RecommendedSheet>[];
          final loading =
              snap.connectionState != ConnectionState.done && list.isEmpty;
          final count = list.isEmpty ? (loading ? 6 : 0) : list.length;
          if (count == 0) {
            return _EmptyRail(text: '推荐歌单加载失败，下拉重试', width: width);
          }
          return ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(vertical: 2),
            itemCount: count,
            separatorBuilder: (_, _) => SizedBox(width: gutter),
            itemBuilder: (context, i) {
              if (list.isEmpty) return _Skeleton(width: width);
              final s = list[i];
              return _PosterCard(
                width: width,
                title: s.name,
                subtitle: s.playCount > 0 ? '${s.playCountText}次播放' : '推荐歌单',
                cover: s.cover,
                onTap: () => onOpen(s),
              );
            },
          );
        },
      ),
    );
  }
}

class _PosterCard extends StatelessWidget {
  const _PosterCard({
    required this.width,
    required this.title,
    required this.subtitle,
    required this.cover,
    required this.onTap,
  });

  final double width;
  final String title;
  final String subtitle;
  final String? cover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: Theme.of(context).brightness == Brightness.dark
                          ? 0.34
                          : 0.10,
                    ),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: TrackCover(url: cover, size: width, radius: 18),
            ),
            const SizedBox(height: 9),
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                height: 1.32,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.62),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 双联面板

class _TwinPanels extends StatelessWidget {
  const _TwinPanels({
    required this.left,
    required this.right,
    required this.gutter,
  });

  final Widget left;
  final Widget right;
  final double gutter;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        // 右栏过窄（分屏）时上下叠，不硬挤成两列
        if (c.maxWidth < 620) {
          return Column(
            children: [
              left,
              SizedBox(height: gutter),
              right,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: left),
            SizedBox(width: gutter),
            Expanded(child: right),
          ],
        );
      },
    );
  }
}

/// 小面板：标题 + 「全部播放」+ 一行横滑的小卡。
class _MiniRail extends StatelessWidget {
  const _MiniRail({
    required this.title,
    required this.subtitle,
    required this.tracks,
    required this.accent,
    required this.emptyHint,
    required this.onPlayAll,
    required this.onMore,
  });

  final String title;
  final String subtitle;
  final List<MusicTrack> tracks;
  final Color accent;
  final String emptyHint;
  final VoidCallback onPlayAll;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
      decoration: BoxDecoration(
        color: scheme.onSurface.withValues(alpha: 0.035),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.16),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 4,
                height: 15,
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                title,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                ),
              ),
              const Spacer(),
              if (tracks.isNotEmpty)
                InkWell(
                  onTap: onPlayAll,
                  borderRadius: BorderRadius.circular(9),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.play_arrow_rounded, size: 15, color: accent),
                        const SizedBox(width: 2),
                        Text(
                          '全部播放',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: accent,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                InkWell(
                  onTap: onMore,
                  borderRadius: BorderRadius.circular(9),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Text(
                      '去添加',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (tracks.isEmpty)
            SizedBox(
              height: 108,
              child: Center(
                child: Text(
                  emptyHint,
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
                  ),
                ),
              ),
            )
          else
            SizedBox(
              height: 150,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: tracks.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (context, i) {
                  final t = tracks[i];
                  return InkWell(
                    onTap: () => context.read<PlayerService>().playTrack(
                      t,
                      queue: tracks,
                    ),
                    borderRadius: BorderRadius.circular(13),
                    child: SizedBox(
                      width: 96,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TrackCover(url: t.cover, size: 96, radius: 13),
                          const SizedBox(height: 7),
                          Text(
                            t.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                            ),
                          ),
                          Text(
                            t.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: 0.6,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 排行榜

class _RankRail extends StatelessWidget {
  const _RankRail({
    required this.future,
    required this.onOpen,
    required this.gutter,
  });

  final Future<List<RankItem>> future;
  final ValueChanged<RankItem> onOpen;
  final double gutter;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 116,
      child: FutureBuilder<List<RankItem>>(
        future: future,
        builder: (context, snap) {
          final list = (snap.data ?? const <RankItem>[])
              .where((e) => e.platform != 'qs')
              .take(8)
              .toList();
          if (list.isEmpty) {
            return _EmptyRail(
              text: snap.connectionState == ConnectionState.done
                  ? '榜单加载失败，下拉重试'
                  : '正在加载榜单…',
              width: 320,
            );
          }
          return ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: list.length,
            separatorBuilder: (_, _) => SizedBox(width: gutter),
            itemBuilder: (context, i) =>
                _RankCard(rank: list[i], onTap: () => onOpen(list[i])),
          );
        },
      ),
    );
  }
}

class _RankCard extends StatelessWidget {
  const _RankCard({required this.rank, required this.onTap});

  final RankItem rank;
  final VoidCallback onTap;

  static const Map<String, String> _platform = {
    'wy': '网易云',
    'kg': '酷狗',
    'kw': '酷我',
    'tx': 'QQ 音乐',
    'apple': 'Apple Music',
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        width: 320,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.onSurface.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.16),
          ),
        ),
        child: Row(
          children: [
            TrackCover(url: rank.cover, size: 90, radius: 14),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    rank.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    rank.update.isEmpty
                        ? '${_platform[rank.platform] ?? ''}榜单'
                        : rank.update,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.62),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '${rank.count} 首',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                      const Spacer(),
                      Icon(
                        Icons.arrow_forward_rounded,
                        size: 15,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
                      ),
                    ],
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

// ────────────────────────────────────────────────────────────── 新碟上架

class _NewSongRail extends StatelessWidget {
  const _NewSongRail({
    required this.future,
    required this.width,
    required this.gutter,
    required this.onPlay,
  });

  final Future<List<MusicTrack>> future;
  final double width;
  final double gutter;
  final void Function(MusicTrack track, List<MusicTrack> queue) onPlay;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: width + 76,
      child: FutureBuilder<List<MusicTrack>>(
        future: future,
        builder: (context, snap) {
          final list = snap.data ?? const <MusicTrack>[];
          if (list.isEmpty) {
            return _EmptyRail(
              text: snap.connectionState == ConnectionState.done
                  ? '新碟加载失败，下拉重试'
                  : '正在加载新碟…',
              width: width,
            );
          }
          return ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: list.length,
            separatorBuilder: (_, _) => SizedBox(width: gutter),
            itemBuilder: (context, i) {
              final t = list[i];
              return _PosterCard(
                width: width,
                title: t.title,
                subtitle: t.artist.isEmpty ? t.album : t.artist,
                cover: t.cover,
                onTap: () => onPlay(t, list),
              );
            },
          );
        },
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 占位

class _Skeleton extends StatelessWidget {
  const _Skeleton({required this.width});

  final double width;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: width,
            height: width,
            decoration: BoxDecoration(
              color: scheme.onSurface.withValues(alpha: 0.055),
              borderRadius: BorderRadius.circular(18),
            ),
          ),
          const SizedBox(height: 9),
          Container(
            width: width * 0.7,
            height: 11,
            decoration: BoxDecoration(
              color: scheme.onSurface.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyRail extends StatelessWidget {
  const _EmptyRail({required this.text, required this.width});

  final String text;
  final double width;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: width * 3,
      child: Center(
        child: Text(
          text,
          style: TextStyle(
            fontSize: 12.5,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
          ),
        ),
      ),
    );
  }
}

/// 歌单/榜单统一用一个中转页：先取歌、再进 [SheetPage]，
/// 避免在首页里塞 loading 弹窗把大屏版面打断。
class _SheetLoadingPage extends StatefulWidget {
  const _SheetLoadingPage({
    required this.title,
    required this.cover,
    required this.loader,
    required this.sheetId,
    required this.author,
    required this.source,
  });

  final String title;
  final String? cover;
  final Future<List<MusicTrack>> Function() loader;
  final String sheetId;
  final String author;
  final String source;

  @override
  State<_SheetLoadingPage> createState() => _SheetLoadingPageState();
}

class _SheetLoadingPageState extends State<_SheetLoadingPage> {
  late Future<List<MusicTrack>> _future = widget.loader();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: FutureBuilder<List<MusicTrack>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(
              child: SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 2.2),
              ),
            );
          }
          final tracks = snap.data ?? const <MusicTrack>[];
          if (tracks.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '没有取到歌曲',
                    style: TextStyle(
                      fontSize: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 14),
                  OutlinedButton(
                    onPressed: () => setState(() => _future = widget.loader()),
                    child: const Text('重试'),
                  ),
                ],
              ),
            );
          }
          // 取到就整页替换成正经歌单页，返回键直接回首页
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            Navigator.of(context).pushReplacement(
              appleRoute(
                SheetPage(
                  sheet: MusicSheet(
                    id: widget.sheetId,
                    title: widget.title,
                    author: widget.author,
                    cover: widget.cover,
                    tracks: tracks,
                    source: widget.source,
                  ),
                ),
              ),
            );
          });
          return const SizedBox.shrink();
        },
      ),
    );
  }
}

/// 竖屏顶部的「继续播放」宽卡：封面 + 标题 + 上一首/播放/下一首 + 展开。
/// 竖屏没有左控制台，这张卡承担「随时知道在放什么、随时能换」的职责。
class _ResumeCard extends StatelessWidget {
  const _ResumeCard();

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final track = player.current;
    final scheme = Theme.of(context).colorScheme;

    if (track == null) {
      return Container(
        height: 92,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        decoration: BoxDecoration(
          color: scheme.onSurface.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          children: [
            Icon(
              Icons.play_circle_outline_rounded,
              size: 34,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                '还没有播放歌曲，下面挑一首开始',
                style: TextStyle(
                  fontSize: 13.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return InkWell(
      onTap: () => Navigator.of(context).push(playerRoute()),
      borderRadius: BorderRadius.circular(20),
      child: Container(
        height: 96,
        padding: const EdgeInsets.fromLTRB(12, 10, 14, 10),
        decoration: BoxDecoration(
          color: scheme.onSurface.withValues(alpha: 0.045),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.18),
          ),
        ),
        child: Row(
          children: [
            TrackCover(url: track.cover, size: 76, radius: 14),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.68),
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: player.previous,
              icon: const Icon(Icons.skip_previous_rounded),
              iconSize: 28,
            ),
            IconButton.filled(
              onPressed: player.toggle,
              icon: Icon(
                player.isPlaying
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
              ),
              iconSize: 30,
              style: IconButton.styleFrom(minimumSize: const Size.square(54)),
            ),
            IconButton(
              onPressed: player.next,
              icon: const Icon(Icons.skip_next_rounded),
              iconSize: 28,
            ),
            Icon(
              Icons.keyboard_arrow_up_rounded,
              size: 22,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
            ),
          ],
        ),
      ),
    );
  }
}
