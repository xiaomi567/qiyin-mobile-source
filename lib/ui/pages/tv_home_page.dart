import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/music_sheet.dart';
import '../../models/music_track.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../../services/rank_service.dart';
import '../../platform/focus_kit.dart';
import '../theme/tv_theme.dart';
import '../widgets/track_cover.dart';
import 'daily_page.dart';
import 'player_page.dart';
import 'ranks_page.dart';
import 'sheet_page.dart';

/// TV 首页：10 英尺版式的发现页。
///
/// 手机版首页是「一条纵向长列表 + 小卡片」，搬到电视上字小、留白碎。
/// 这里改成电视惯用的三块结构：
/// 顶部问候 + 搜索 → 通栏「每日推荐」大卡（大封面 + 播放全部）→ 三条横滑内容轨。
/// 所有可点区域都包了 [TvFocusable]，遥控器左右选卡片、上下换轨。
class TvHomePage extends StatefulWidget {
  const TvHomePage({super.key, required this.onSearch});

  final VoidCallback onSearch;

  @override
  State<TvHomePage> createState() => _TvHomePageState();
}

class _TvHomePageState extends State<TvHomePage> {
  late Future<List<MusicTrack>> _daily;
  late Future<List<RecommendedSheet>> _sheets;
  late Future<List<RankItem>> _ranks;
  late Future<List<MusicTrack>> _newSongs;

  /// 每日推荐里当前展示的那一首（「换一首」轮换）。
  int _heroIndex = 0;

  /// 首屏焦点：「播放全部」。TV 上必须有一个明确的初始焦点，
  /// 否则遥控器方向键按下去没反应。
  final FocusNode _heroFocus = FocusNode(debugLabel: 'tv-hero-play');

  @override
  void initState() {
    super.initState();
    _reload();
    WidgetsBinding.instance.addPostFrameCallback((_) => _grabHeroFocus());
  }

  /// 首屏焦点重试：英雄区要等「每日推荐」回来才建出来，
  /// 一次 requestFocus 常常落在空树上，这里小步重试直到拿到焦点。
  void _grabHeroFocus([int attempt = 0]) {
    if (!mounted || attempt > 24) return;
    // context == null 表示 Focus 还没挂到树上（每日推荐没回来时英雄区不存在），
    // 这时 requestFocus 是空操作，等下一拍再试。
    if (_heroFocus.canRequestFocus && _heroFocus.context != null) {
      _heroFocus.requestFocus();
      Future<void>.delayed(const Duration(milliseconds: 160), () {
        if (mounted && !_heroFocus.hasPrimaryFocus) _grabHeroFocus(attempt + 1);
      });
      return;
    }
    Future<void>.delayed(
      const Duration(milliseconds: 240),
      () => _grabHeroFocus(attempt + 1),
    );
  }

  @override
  void dispose() {
    _heroFocus.dispose();
    super.dispose();
  }

  void _reload() {
    final service = context.read<RankService>();
    _daily = service.fetchDailySongs(limit: 24);
    _sheets = service.fetchRecommendedSheets(limit: 20);
    _ranks = service.fetchAllRanks();
    _newSongs = Future<List<MusicTrack>>.delayed(
      const Duration(milliseconds: 600),
      () => service.fetchNewSongs(limit: 16),
    );
  }

  void _play(List<MusicTrack> list, String label) {
    if (list.isEmpty) return;
    context.read<PlayerService>().playTrack(list.first, queue: list);
  }

  void _push(Widget page) {
    Navigator.of(context).push(appleRoute(page));
  }

  Future<void> _openSheet(RecommendedSheet sheet) async {
    final service = context.read<RankService>();
    _push(
      _TvSheetLoader(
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
      _TvSheetLoader(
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
    final library = context.watch<LibraryStore>();

    return SafeArea(
      bottom: false,
      child: ListView(
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(44, 22, 44, 30),
        children: [
          _Header(onSearch: widget.onSearch),
          const SizedBox(height: 22),
          _Hero(
            daily: _daily,
            index: _heroIndex,
            playFocus: _heroFocus,
            onPlay: (list) => _play(list, '每日推荐'),
            onOpen: () => _push(const DailyPage()),
            onShuffle: (n) {
              if (n <= 1) return;
              setState(() => _heroIndex = (_heroIndex + 1) % n);
            },
          ),
          const SizedBox(height: 34),
          _SectionHeader(
            title: '为你推荐',
            subtitle: '按最近的收听挑的',
            trailing: '全部榜单',
            onTrailing: () => _push(const RanksPage(initialPlatform: 'wy')),
          ),
          const SizedBox(height: 14),
          _SheetRail(future: _sheets, onOpen: _openSheet),
          const SizedBox(height: 24),
          _SectionHeader(title: '排行榜', subtitle: '各平台实时榜单'),
          const SizedBox(height: 14),
          _RankRail(future: _ranks, onOpen: _openRank),
          const SizedBox(height: 24),
          _SectionHeader(title: '新碟上架', subtitle: '最近发行的专辑与单曲'),
          const SizedBox(height: 14),
          _NewSongRail(
            future: _newSongs,
            onPlay: (t, list) =>
                context.read<PlayerService>().playTrack(t, queue: list),
          ),
          // 最近播放（有记录才出现）
          if (library.recent.isNotEmpty) ...[
            const SizedBox(height: 24),
            _SectionHeader(title: '最近播放', subtitle: '接着上次的听'),
            const SizedBox(height: 14),
            _RecentRail(
              tracks: library.recent.take(16).toList(growable: false),
              onPlay: (t, list) =>
                  context.read<PlayerService>().playTrack(t, queue: list),
            ),
          ],
          const SizedBox(height: 10),
        ],
      ),
    );
  }
}

// ──────────────────────────────────────────────────────────── 顶部

class _Header extends StatelessWidget {
  const _Header({required this.onSearch});

  final VoidCallback onSearch;

  static const _week = ['一', '二', '三', '四', '五', '六', '日'];

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${_greeting(now.hour)}，欢迎回来',
              style: const TextStyle(
                fontSize: 27,
                height: 1.15,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.4,
                color: TvPalette.text,
              ),
            ),
            const SizedBox(height: 7),
            Text(
              '${now.month} 月 ${now.day} 日 周${_week[now.weekday - 1]} · 今天想听点什么',
              style: const TextStyle(fontSize: 13, color: TvPalette.textDim),
            ),
          ],
        ),
        const Spacer(),
        TvFocusable(
          radius: 18,
          onTap: onSearch,
          child: Container(
            width: 400,
            height: 56,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
            ),
            child: const Row(
              children: [
                Icon(Icons.search_rounded, size: 22, color: TvPalette.textDim),
                SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '搜索歌曲、歌手、歌单',
                    style: TextStyle(fontSize: 14.5, color: TvPalette.textDim),
                  ),
                ),
                Icon(
                  Icons.keyboard_rounded,
                  size: 19,
                  color: Color(0xFF5D7BA6),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  static String _greeting(int h) {
    if (h < 5) return '夜深了';
    if (h < 11) return '早上好';
    if (h < 14) return '中午好';
    if (h < 18) return '下午好';
    if (h < 23) return '晚上好';
    return '夜深了';
  }
}

// ──────────────────────────────────────────────────────────── 每日推荐大卡

class _Hero extends StatelessWidget {
  const _Hero({
    required this.daily,
    required this.index,
    required this.playFocus,
    required this.onPlay,
    required this.onOpen,
    required this.onShuffle,
  });

  final Future<List<MusicTrack>> daily;
  final int index;
  final FocusNode playFocus;
  final ValueChanged<List<MusicTrack>> onPlay;
  final VoidCallback onOpen;
  final ValueChanged<int> onShuffle;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<MusicTrack>>(
      future: daily,
      builder: (context, snap) {
        final list = snap.data ?? const <MusicTrack>[];
        final loading =
            snap.connectionState != ConnectionState.done && list.isEmpty;
        final track = list.isEmpty ? null : list[index % list.length];

        return Container(
          height: 292,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(30),
            border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 底图：当前歌曲封面放大 + 蓝色蒙版，颜色跟着歌走
              if (track?.cover != null)
                Opacity(
                  opacity: 0.55,
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 26, sigmaY: 26),
                    child: Transform.scale(
                      scale: 1.15,
                      child: TrackCover(
                        url: track!.cover,
                        size: 900,
                        radius: 0,
                      ),
                    ),
                  ),
                ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      Color(0xE60A1B36),
                      Color(0xB30B1D3B),
                      Color(0x8C0A1830),
                    ],
                    stops: [0, 0.55, 1],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 28, 32, 28),
                child: LayoutBuilder(
                  builder: (context, cons) {
                    // 宽度够才放右侧「今日歌单」预览，窄屏（1280 / 分屏）直接省掉
                    final wide = cons.maxWidth >= 1180;
                    return Row(
                      children: [
                        _HeroCover(track: track, loading: loading),
                        const SizedBox(width: 34),
                        Expanded(
                          child: loading || track == null
                              ? const _HeroLoading()
                              : _HeroInfo(
                                  track: track,
                                  total: list.length,
                                  index: index % list.length,
                                  playFocus: playFocus,
                                  onPlay: () => onPlay(list),
                                  onOpen: onOpen,
                                  onShuffle: () => onShuffle(list.length),
                                ),
                        ),
                        if (wide && list.isNotEmpty) ...[
                          const SizedBox(width: 26),
                          _HeroQueue(list: list, current: index % list.length),
                        ],
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 英雄区右侧的「今日歌单」预览：把 30 首里接下来的几首列出来，
/// 免得大卡右半边只剩一片渐变。
class _HeroQueue extends StatelessWidget {
  const _HeroQueue({required this.list, required this.current});

  final List<MusicTrack> list;
  final int current;

  @override
  Widget build(BuildContext context) {
    final rest = <MusicTrack>[];
    for (var i = 1; i <= 4 && i < list.length; i++) {
      rest.add(list[(current + i) % list.length]);
    }

    return Container(
      width: 392,
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      decoration: BoxDecoration(
        color: const Color(0xFF061227).withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.queue_music_rounded,
                  size: 15,
                  color: TvPalette.blueSoft,
                ),
                const SizedBox(width: 7),
                const Text(
                  '今日歌单',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                    color: TvPalette.blueSoft,
                  ),
                ),
                const Spacer(),
                Text(
                  '共 ${list.length} 首',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: TvPalette.textDim,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            for (var i = 0; i < rest.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    Text(
                      '${(current + i + 2).toString().padLeft(2, '0')}',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF5C7BA8),
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        rest[i].title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          color: TvPalette.text,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      rest[i].artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: TvPalette.textDim,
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

class _HeroCover extends StatelessWidget {
  const _HeroCover({required this.track, required this.loading});

  final MusicTrack? track;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 292,
      height: 292,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        color: Colors.white.withValues(alpha: 0.05),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF000814).withValues(alpha: 0.55),
            blurRadius: 42,
            offset: const Offset(0, 20),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: track?.cover == null
          ? Center(
              child: Icon(
                Icons.album_rounded,
                size: 76,
                color: Colors.white.withValues(alpha: 0.16),
              ),
            )
          : TrackCover(url: track!.cover, size: 584, radius: 22),
    );
  }
}

class _HeroInfo extends StatelessWidget {
  const _HeroInfo({
    required this.track,
    required this.total,
    required this.index,
    required this.playFocus,
    required this.onPlay,
    required this.onOpen,
    required this.onShuffle,
  });

  final MusicTrack track;
  final int total;
  final int index;
  final FocusNode playFocus;
  final VoidCallback onPlay;
  final VoidCallback onOpen;
  final VoidCallback onShuffle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                gradient: TvPalette.primaryGradient,
                borderRadius: BorderRadius.circular(9),
              ),
              child: const Text(
                '每日推荐',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1,
                  color: Colors.white,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              'DAILY MIX · ${index + 1}/$total',
              style: const TextStyle(
                fontSize: 11,
                letterSpacing: 1.6,
                fontWeight: FontWeight.w600,
                color: Color(0xFF9CC4FF),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Text(
          track.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 34,
            height: 1.16,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.6,
            color: TvPalette.text,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          track.subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 16, color: TvPalette.textDim),
        ),
        const SizedBox(height: 26),
        Row(
          children: [
            TvFocusable(
              radius: 16,
              autofocus: true,
              focusNode: playFocus,
              onTap: onPlay,
              child: Container(
                height: 56,
                padding: const EdgeInsets.symmetric(horizontal: 26),
                decoration: BoxDecoration(
                  gradient: TvPalette.primaryGradient,
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: TvPalette.blue.withValues(alpha: 0.4),
                      blurRadius: 22,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: const Row(
                  children: [
                    Icon(
                      Icons.play_arrow_rounded,
                      size: 26,
                      color: Colors.white,
                    ),
                    SizedBox(width: 8),
                    Text(
                      '播放全部',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            _GlassButton(
              icon: Icons.sync_rounded,
              label: '换一首',
              onTap: onShuffle,
            ),
            const SizedBox(width: 12),
            _GlassButton(
              icon: Icons.open_in_full_rounded,
              label: '全部 30 首',
              onTap: onOpen,
            ),
          ],
        ),
      ],
    );
  }
}

class _GlassButton extends StatelessWidget {
  const _GlassButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      radius: 16,
      onTap: onTap,
      child: Container(
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.09),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 19, color: TvPalette.text),
            const SizedBox(width: 8),
            Text(
              label,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: TvPalette.text,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HeroLoading extends StatelessWidget {
  const _HeroLoading();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          width: 96,
          height: 24,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
          ),
        ),
        const SizedBox(height: 20),
        Container(
          width: 380,
          height: 30,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
          ),
        ),
        const SizedBox(height: 14),
        Container(
          width: 220,
          height: 18,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(6),
          ),
        ),
        const SizedBox(height: 30),
        const SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: TvPalette.blueSoft,
          ),
        ),
      ],
    );
  }
}

// ──────────────────────────────────────────────────────────── 分区

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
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
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 4,
          height: 22,
          margin: const EdgeInsets.only(right: 12),
          decoration: BoxDecoration(
            gradient: TvPalette.primaryGradient,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        Text(
          title,
          style: const TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.3,
            color: TvPalette.text,
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(width: 12),
          Text(
            subtitle!,
            style: const TextStyle(fontSize: 12.5, color: TvPalette.textDim),
          ),
        ],
        const Spacer(),
        if (trailing != null && onTrailing != null)
          TvFocusable(
            radius: 12,
            onTap: onTrailing!,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Text(
                    trailing!,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: TvPalette.blueSoft,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: TvPalette.blueSoft,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

const double _railCover = 168;
const double _railGap = 18;
const double _railHeight = 238;

/// 横向内容轨：固定高度，卡片 [width]，遥控器左右切换时自动滚入可视区。
class _Rail extends StatelessWidget {
  const _Rail({
    required this.itemCount,
    required this.itemBuilder,
    this.height = _railHeight,
  });

  final int itemCount;
  final Widget Function(BuildContext, int) itemBuilder;
  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        itemCount: itemCount,
        separatorBuilder: (context, index) => const SizedBox(width: _railGap),
        itemBuilder: itemBuilder,
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({
    required this.child,
    required this.onTap,
    this.width = _railCover,
    this.height,
  });

  final Widget child;
  final VoidCallback onTap;
  final double width;
  final double? height;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      radius: 22,
      onTap: onTap,
      child: Container(
        width: width,
        height: height,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.035),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: Colors.white.withValues(alpha: 0.055)),
        ),
        child: child,
      ),
    );
  }
}

class _SheetRail extends StatelessWidget {
  const _SheetRail({required this.future, required this.onOpen});

  final Future<List<RecommendedSheet>> future;
  final ValueChanged<RecommendedSheet> onOpen;

  @override
  Widget build(BuildContext context) {
    return _FutureRail<RecommendedSheet>(
      future: future,
      emptyHint: '暂时没有推荐歌单',
      builder: (list) => _Rail(
        itemCount: list.length,
        itemBuilder: (context, i) {
          final s = list[i];
          return _Card(
            onTap: () => onOpen(s),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: TrackCover(
                    url: s.cover,
                    size: _railCover - 16,
                    radius: 16,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  s.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: TvPalette.text,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Icon(
                      Icons.play_circle_outline_rounded,
                      size: 13,
                      color: TvPalette.textDim,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      s.playCountText,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: TvPalette.textDim,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _RankRail extends StatelessWidget {
  const _RankRail({required this.future, required this.onOpen});

  final Future<List<RankItem>> future;
  final ValueChanged<RankItem> onOpen;

  @override
  Widget build(BuildContext context) {
    return _FutureRail<RankItem>(
      future: future,
      emptyHint: '榜单加载中',
      builder: (list) => _Rail(
        height: 120,
        itemCount: list.length,
        itemBuilder: (context, i) {
          final r = list[i];
          return _Card(
            width: 288,
            height: 104,
            onTap: () => onOpen(r),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: TrackCover(url: r.cover, size: 88, radius: 14),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        r.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14.5,
                          height: 1.25,
                          fontWeight: FontWeight.w700,
                          color: TvPalette.text,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        r.update,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: TvPalette.textDim,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _NewSongRail extends StatelessWidget {
  const _NewSongRail({required this.future, required this.onPlay});

  final Future<List<MusicTrack>> future;
  final void Function(MusicTrack, List<MusicTrack>) onPlay;

  @override
  Widget build(BuildContext context) {
    return _FutureRail<MusicTrack>(
      future: future,
      emptyHint: '暂时没有新碟',
      builder: (list) => _Rail(
        itemCount: list.length,
        itemBuilder: (context, i) {
          final t = list[i];
          return _SongCard(track: t, onTap: () => onPlay(t, list));
        },
      ),
    );
  }
}

class _RecentRail extends StatelessWidget {
  const _RecentRail({required this.tracks, required this.onPlay});

  final List<MusicTrack> tracks;
  final void Function(MusicTrack, List<MusicTrack>) onPlay;

  @override
  Widget build(BuildContext context) {
    return _Rail(
      itemCount: tracks.length,
      itemBuilder: (context, i) =>
          _SongCard(track: tracks[i], onTap: () => onPlay(tracks[i], tracks)),
    );
  }
}

class _SongCard extends StatelessWidget {
  const _SongCard({required this.track, required this.onTap});

  final MusicTrack track;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _Card(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: TrackCover(
              url: track.cover,
              size: _railCover - 16,
              radius: 16,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13.8,
              fontWeight: FontWeight.w600,
              color: TvPalette.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            track.artist.isEmpty ? track.album : track.artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11.5, color: TvPalette.textDim),
          ),
        ],
      ),
    );
  }
}

/// 统一处理「加载中 / 空 / 有数据」三种状态的横轨容器。
class _FutureRail<T> extends StatelessWidget {
  const _FutureRail({
    required this.future,
    required this.builder,
    required this.emptyHint,
  });

  final Future<List<T>> future;
  final Widget Function(List<T>) builder;
  final String emptyHint;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<T>>(
      future: future,
      builder: (context, snap) {
        final list = snap.data ?? const [];
        if (list.isEmpty) {
          final loading = snap.connectionState != ConnectionState.done;
          return SizedBox(
            height: 132,
            child: Row(
              children: [
                if (loading)
                  const Padding(
                    padding: EdgeInsets.only(right: 14),
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: TvPalette.blue,
                      ),
                    ),
                  ),
                Text(
                  loading ? '正在加载…' : emptyHint,
                  style: const TextStyle(
                    fontSize: 13,
                    color: TvPalette.textDim,
                  ),
                ),
              ],
            ),
          );
        }
        return builder(list);
      },
    );
  }
}

// ──────────────────────────────────────────────────────────── 歌单加载中转场

class _TvSheetLoader extends StatefulWidget {
  const _TvSheetLoader({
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
  State<_TvSheetLoader> createState() => _TvSheetLoaderState();
}

class _TvSheetLoaderState extends State<_TvSheetLoader> {
  late Future<List<MusicTrack>> _future = widget.loader();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: TvPalette.bgMid,
      appBar: AppBar(
        backgroundColor: TvPalette.bgMid,
        title: Text(widget.title),
      ),
      body: FutureBuilder<List<MusicTrack>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(
              child: SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: TvPalette.blue,
                ),
              ),
            );
          }
          final tracks = snap.data ?? const <MusicTrack>[];
          if (tracks.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    '没有取到歌曲',
                    style: TextStyle(fontSize: 15, color: TvPalette.textDim),
                  ),
                  const SizedBox(height: 16),
                  OutlinedButton(
                    onPressed: () => setState(() => _future = widget.loader()),
                    child: const Text('重试'),
                  ),
                ],
              ),
            );
          }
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
