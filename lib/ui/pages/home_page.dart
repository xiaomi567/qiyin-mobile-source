import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/music_sheet.dart';
import '../../models/music_track.dart';
import '../../platform/app_form.dart';
import '../../services/library_store.dart';
import '../../services/license_service.dart';
import '../../services/player_service.dart';
import '../../services/settings_store.dart';
import '../../services/rank_service.dart';
import '../widgets/track_cover.dart';
import '../widgets/cyshine.dart';
import 'player_page.dart';
import 'ranks_page.dart';
import 'sheet_page.dart';
import '../widgets/qishui_roam_section.dart';
import '../widgets/bubble_pro_sections.dart';
import '../widgets/cloud_daily_section.dart';
import '../widgets/cloud_playlist_section.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.onSearch, this.onScrollActive});

  final ValueChanged<String> onSearch;

  /// 首页纵向滚动状态回调：true = 正在滑动（底栏播放栏会暂时隐藏）。
  final ValueChanged<bool>? onScrollActive;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  /// 只有手机形态用 CyShine 新版视觉；平板横屏控制台也会复用本页，需保持原样。
  bool get _isPhone => DeviceForm.current == AppForm.phone;

  Future<List<RankItem>> _ranks = Future.value(const <RankItem>[]);
  late Future<List<RecommendedSheet>> _sheets;
  late Future<List<MusicTrack>> _trending;

  /// 「为你精选」的歌曲来源（原「今日推荐」板块已移除，但精选仍在用）。
  late Future<List<MusicTrack>> _daily;

  /// 正在流行：每天 12:00 自动换一批（到点重新抓热歌榜）。
  Timer? _trendingTimer;

  /// 滚动防抖：滑动中持续上报 true，停止滑动 / 兜底超时后上报 false。
  Timer? _scrollTimer;
  bool _scrolling = false;
  /// 1.51c：最近一次滚动事件时间，滚动期间只更新它、不反复 new Timer。
  DateTime? _lastScrollAt;

  @override
  void initState() {
    super.initState();
    // 1.52 首屏流畅：数据请求挪到首帧渲染完成之后再发。原来 initState 里
    // 同步发起多个网络请求 + 封面解码，和首帧构建抢主线程，进入首页会卡一下。
    // 先让骨架/静态区块上屏，再在首帧后的空闲时机加载数据，首屏更跟手。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _reload();
    });
    _scheduleTrendingRefresh();
  }

  @override
  void dispose() {
    _scrollTimer?.cancel();
    _trendingTimer?.cancel();
    super.dispose();
  }

  /// 对准下一个中午 12:00 刷新「正在流行」。
  void _scheduleTrendingRefresh() {
    _trendingTimer?.cancel();
    final now = DateTime.now();
    var next = DateTime(now.year, now.month, now.day, 12);
    if (!next.isAfter(now)) next = next.add(const Duration(days: 1));
    _trendingTimer = Timer(next.difference(now), () {
      if (!mounted) return;
      setState(() {
        _trending = context.read<RankService>().fetchTrendingSongs(
          limit: 6,
          force: true,
        );
      });
      _scheduleTrendingRefresh();
    });
  }

  void _setScrolling(bool active) {
    if (active == _scrolling) return;
    _scrolling = active;
    widget.onScrollActive?.call(active);
  }

  /// 1.51c：启动一个「空闲检查」定时器，每 160ms 看一次距离上次滚动
  /// 是否已超过 320ms；超过了才翻转状态。滚动全程不 cancel / new Timer，
  /// 消除上滑时每帧分配定时器带来的掉帧。
  void _ensureScrollIdleTimer() {
    if (_scrollTimer != null && _scrollTimer!.isActive) return;
    _scrollTimer = Timer.periodic(const Duration(milliseconds: 160), (_) {
      final last = _lastScrollAt;
      if (last == null ||
          DateTime.now().difference(last) >= const Duration(milliseconds: 320)) {
        _scrollTimer?.cancel();
        _scrollTimer = null;
        _setScrolling(false);
      }
    });
  }

  /// 只关心纵向滚动：横向的分区列表（每日推荐 / 榜单行）不触发隐藏。
  bool _onScrollNotification(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    if (n is ScrollStartNotification || n is ScrollUpdateNotification) {
      _lastScrollAt = DateTime.now();
      _setScrolling(true);
      _ensureScrollIdleTimer();
    } else if (n is ScrollEndNotification) {
      _lastScrollAt = DateTime.now();
      _ensureScrollIdleTimer();
    }
    return false;
  }

  /// 冷启动错峰请求：10 个接口同时打出去会抢占连接、把首帧后的
  /// 交互拖到卡顿（尤其弱网），首屏先留 3 个看得见的分区，
  /// 其余按 600ms 间隔错峰发出。
  Future<T> _defer<T>(Future<T> Function() task, int delayMs) =>
      Future<T>.delayed(Duration(milliseconds: delayMs), task);

  void _reload() {
    final service = context.read<RankService>();
    // 首屏立刻加载：每日推荐（供「为你精选」）
    _daily = service.fetchDailySongs(limit: 12);
    // 推荐歌单错后 180ms：两个接口同时打，首屏那一下要多等一轮往返，
    // 而且两批封面会同一帧开始解码，第一屏滑动最容易掉帧。
    _sheets = _defer(() => service.fetchRecommendedSheets(limit: 15), 180);
    // 「正在流行」稍后返回，避免和首屏抢连接
    _trending = _defer(() => service.fetchTrendingSongs(limit: 6), 700);
  }

  @override
  Widget build(BuildContext context) {
    // 这里不能用 watch：LibraryStore 每次写盘 / 记最近播放都会 notify，
    // 一次 notify 就把整页（十几个区块 + 几十张网络封面）全部重建，
    // 播放中滑动首页时掉帧大半来自这里。改成按「签名」订阅 ——
    // 只有最近播放 / 收藏的条数或首项变了才重建一次。
    final library = context.read<LibraryStore>();
    context.select<LibraryStore, String>((l) {
      final r = l.recent;
      final f = l.favorites;
      return '${r.length}|${f.length}|'
          '${r.isEmpty ? '' : r.first.uid}|${f.isEmpty ? '' : f.first.uid}';
    });
    // 1.51c：只订阅首页真正用到的壁纸两项，设置页改其它开关不再触发
    // 整页（十几个分区 + 几十张封面）重建。
    final wallpaperPath = context.select<SettingsStore, String>(
      (s) => s.wallpaperPath,
    );
    final wallpaperBlur = context.select<SettingsStore, double>(
      (s) => s.wallpaperBlur,
    );
    final colors = MiuixTheme.of(context).colors;

    final content = NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: RefreshIndicator(
        onRefresh: _onRefresh,
        color: const Color(0xFFFF3B30),
        backgroundColor: const Color(0xFF1C1C1E),
        child: ListView(
          // 1.51c：预构建范围从 1400 收到 700——1400 时一帧要建太多卡片、
          // 解码几十张封面，快速上下滑（尤其上滑回滑）明显掉帧。700 在
          // 「提前建好」与「单帧不过载」之间取平衡，配合 RepaintBoundary
          // 让滑动更稳。
          cacheExtent: 700,
          physics: const AlwaysScrollableScrollPhysics(),
          // 状态栏区域不再由 SafeArea 顶开，改为列表自身留白，
          // 这样壁纸/背景可以铺到状态栏后面，不会出现分层色带。
          padding: EdgeInsets.only(
            // 用 viewPadding：它不随系统栏收起 / 展开而变化，
            // 避免上滑时列表整体位移造成的「乱跳动」。
            top: MediaQuery.viewPaddingOf(context).top + 4,
            bottom: 166,
          ),
          children: [
            // 1.51d：移除随机暖心小字气泡——它是进入软件第一屏唯一的「弹窗式提醒」，
            // 且入场动画在首帧那几百毫秒里与封面解码抢帧。按需求彻底移除。
            _searchEntry(colors),
            const SizedBox(height: 6),
            // 云播推荐：四家平台（QQ / 网易云 / 酷狗 / 汽水）的每日 30 首，
            // 现在排在整页最上方（今日推荐之上），问候语也挂在它的副标题上。
            // 会员专属：未激活不展示这一整块。
            ListenableBuilder(
              listenable: LicenseService.instance,
              builder: (context, _) {
                if (!LicenseService.instance.premium) {
                  return const SizedBox.shrink();
                }
                return const Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [CloudDailySection(), SizedBox(height: 10)],
                );
              },
            ),
            // 汽水音乐榜：接入气泡水Pro 三套榜单（热歌榜 / 新歌榜 / 欧美榜），
            // 取代原搜索框下方的小爱 / 汽水榜单。
            const BubbleChartSection(),
            const SizedBox(height: 10),
            // 「汽水推荐漫游」：对齐气泡水Pro 智能推荐面板（问候卡 + 三种模式
            // + 按风格漫游），直接对接气泡水Pro 推荐流。
            const QishuiRoamSection(),
            const SizedBox(height: 10),
            // 汽水精选歌单：接入气泡水Pro 汽水精选歌单，不定时换一批。
            const BubblePlaylistSection(),
            const SizedBox(height: 10),
            // 我的歌单：四家账号的个人歌单（创建 / 收藏）。
            // 1.51c：按需求移到首页精选榜单 / 精选歌单下方，不再插在推荐流中间。
            const CloudPlaylistSection(),
            const SizedBox(height: 10),
            _featuredSection(colors),
            const SizedBox(height: 8),
            _trendingSection(colors),
            const SizedBox(height: 10),
            _sectionHeader(
              '推荐歌单',
              subtitle: 'PLAYLISTS',
              more: '更多',
              onMore: () => _openCatalog(1),
            ),
            _sheetRow(colors),
            const SizedBox(height: 10),
            if (library.recent.isNotEmpty) ...[
              const SizedBox(height: 10),
              _sectionHeader('最近播放', subtitle: 'RECENT'),
              _squareRow(
                tracks: library.recent.take(12).toList(),
                colors: colors,
                onPlay: (track) => context.read<PlayerService>().playTrack(
                  track,
                  queue: library.recent,
                ),
                // 长按任意一张卡片 → 进入多选，批量加入歌单
                onLongPress: (_) => _recentMultiSelect(library),
              ),
            ],
            if (library.favorites.isNotEmpty) ...[
              const SizedBox(height: 10),
              _sectionHeader('我的收藏', subtitle: 'FAVORITES'),
              _squareRow(
                tracks: library.favorites.take(12).toList(),
                colors: colors,
                onPlay: (track) => context.read<PlayerService>().playTrack(
                  track,
                  queue: library.favorites,
                ),
                onFavorite: (track) =>
                    _showFavoriteMenu(context, track, library),
                favorite: true,
              ),
            ],
            const SizedBox(height: 6),
          ],
        ),
      ),
    );

    // 自定义壁纸：作为发现页背景（淡透明度 + 可调模糊，不影响内容可读性）
    final wallpaper = wallpaperPath;
    if (wallpaper.isEmpty) {
      // 仅手机版铺 CyShine 全屏背景；其他形态保持原样不动。
      if (_isPhone) {
        return Stack(fit: StackFit.expand, children: [const CsBackdrop(), content]);
      }
      return content;
    }
    final file = File(wallpaper);
    if (!file.existsSync()) {
      if (_isPhone) {
        return Stack(fit: StackFit.expand, children: [const CsBackdrop(), content]);
      }
      return content;
    }
    Widget wallpaperLayer = Container(
      decoration: BoxDecoration(
        image: DecorationImage(
          image: FileImage(file),
          fit: BoxFit.cover,
          // 按需求固定为最亮：不再用 0.22 透明度压暗壁纸
          opacity: 1.0,
        ),
      ),
    );
    final blur = wallpaperBlur;
    if (blur > 0) {
      // 模糊程度由「设置 → 外观」调节，RepaintBoundary 限制重绘范围
      wallpaperLayer = RepaintBoundary(
        child: ClipRect(
          child: ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
            child: wallpaperLayer,
          ),
        ),
      );
    }
    return Stack(fit: StackFit.expand, children: [wallpaperLayer, content]);
  }

  /// 问候语已挪到「云播推荐」副标题（见 `cloud_daily_section.dart` 的
  /// `homeGreeting()`），首页这里不再重复显示。

  Widget _sectionHeader(
    String title, {
    String more = '',
    VoidCallback? onMore,
    String? subtitle,
  }) {
    final colors = MiuixTheme.of(context).colors;
    if (!_isPhone) {
      // 非手机形态：保持原有段落标题样式不动。
      return Padding(
        padding: const EdgeInsets.fromLTRB(18, 4, 12, 10),
        child: Row(
          children: [
            Text(
              title,
              style: TextStyle(
                color: colors.onSurface,
                fontSize: 21,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
              ),
            ),
            if (subtitle != null) ...[
              const SizedBox(width: 8),
              Text(
                subtitle,
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary.withValues(alpha: 0.7),
                  fontSize: 11,
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const Spacer(),
            if (more.isNotEmpty)
              InkWell(
                onTap: onMore,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Text(
                    more,
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 13,
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }
    final accent = Cs.accent(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 6, 14, 10),
      child: Row(
        children: [
          // CyShine 段落标记：一小段强调色竖条
          Container(
            width: 4,
            height: 18,
            margin: const EdgeInsets.only(right: 9),
            decoration: BoxDecoration(
              gradient: Cs.brandGradient(accent),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Text(
            title,
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.1,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(width: 8),
            Text(
              subtitle,
              style: TextStyle(
                color: colors.onSurfaceVariantSummary.withValues(alpha: 0.6),
                fontSize: 10.5,
                letterSpacing: 1.4,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          const Spacer(),
          if (more.isNotEmpty)
            InkWell(
              onTap: onMore,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Row(
                  children: [
                    Text(
                      more,
                      style: TextStyle(
                        color: colors.onSurfaceVariantSummary,
                        fontSize: 13,
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _rankRow(MiuixColors colors) {
    return SizedBox(
      height: 132,
      child: FutureBuilder<List<RankItem>>(
        future: _ranks,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            );
          }
          final ranks = snapshot.data ?? const <RankItem>[];
          if (ranks.isEmpty) {
            return _errorRow(colors, '榜单加载失败');
          }
          return ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(left: 18, right: 18),
            itemCount: ranks.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final rank = ranks[index];
              return GestureDetector(
                onTap: () => _openRank(rank),
                child: _PosterCard(
                  cover: rank.cover,
                  title: rank.name,
                  width: 132,
                  height: 132,
                  radius: _isPhone ? 20 : 16,
                  badge: rank.update.isEmpty || rank.update == '每天更新'
                      ? null
                      : rank.update,
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _sheetRow(MiuixColors colors) {
    return SizedBox(
      height: 200,
      child: FutureBuilder<List<RecommendedSheet>>(
        future: _sheets,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            );
          }
          final sheets = snapshot.data ?? const <RecommendedSheet>[];
          if (sheets.isEmpty) {
            return _errorRow(colors, '歌单加载失败');
          }
          return ListView.separated(
            scrollDirection: Axis.horizontal,
            // 横向卡片一屏只露出 3 张，预构建放宽后左右滑动也是「滑到即有」，
            // 不会一边滑一边解码封面。
            cacheExtent: 360,
            padding: const EdgeInsets.only(left: 18, right: 18),
            itemCount: sheets.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final sheet = sheets[index];
              return GestureDetector(
                onTap: () => _openSheet(sheet),
                child: SizedBox(
                  width: 140,
                  height: 174,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TrackCover(
                        url: sheet.cover,
                        size: 140,
                        radius: 16,
                        shadow: true,
                      ),
                      const SizedBox(height: 7),
                      Text(
                        sheet.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 13,
                          height: 1.28,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _squareRow({
    required List<MusicTrack> tracks,
    required MiuixColors colors,
    required ValueChanged<MusicTrack> onPlay,
    ValueChanged<MusicTrack>? onFavorite,
    ValueChanged<MusicTrack>? onLongPress,
    bool favorite = false,
  }) {
    return SizedBox(
      height: 158,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        // 同 _sheetRow：左右滑动时前方的卡片先把封面解好，滑过去不再闪灰块。
        cacheExtent: 360,
        padding: const EdgeInsets.only(left: 18, right: 18),
        itemCount: tracks.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (context, index) {
          final track = tracks[index];
          return GestureDetector(
            onTap: () => onPlay(track),
            onLongPress: onLongPress != null
                ? () => onLongPress(track)
                : (onFavorite == null ? null : () => onFavorite(track)),
            child: SizedBox(
              width: 110,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TrackCover(
                    url: track.cover,
                    size: 110,
                    radius: _isPhone ? 20 : 16,
                    shadow: true,
                  ),
                  const SizedBox(height: 7),
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurface,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      if (favorite) ...[
                        Icon(
                          Icons.favorite_rounded,
                          size: 10,
                          color: const Color(0xFFFF5B6C),
                        ),
                        const SizedBox(width: 3),
                      ],
                      Expanded(
                        child: Text(
                          track.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.onSurfaceVariantSummary,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _playAndOpen(MusicTrack track, List<MusicTrack> queue) async {
    final player = context.read<PlayerService>();
    unawaited(player.playTrack(track, queue: queue));
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const PlayerPage()),
    );
  }

  /// 收藏卡片长按：加入歌单 / 取消收藏。
  Future<void> _showFavoriteMenu(
    BuildContext context,
    MusicTrack track,
    LibraryStore library,
  ) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF1B1B1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 16, 22, 8),
              child: Text(
                track.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ),
            ListTile(
              leading: const Icon(
                Icons.playlist_add_rounded,
                color: Colors.white70,
              ),
              title: const Text(
                '加入歌单',
                style: TextStyle(color: Colors.white, fontSize: 15),
              ),
              onTap: () => Navigator.of(ctx).pop('sheet'),
            ),
            ListTile(
              leading: const Icon(
                Icons.favorite_border_rounded,
                color: Colors.white70,
              ),
              title: const Text(
                '取消收藏',
                style: TextStyle(color: Colors.white, fontSize: 15),
              ),
              onTap: () => Navigator.of(ctx).pop('unfav'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'sheet') {
      await _addToSheet(context, [track], library);
    } else if (action == 'unfav') {
      await library.toggleFavorite(track);
    }
  }

  /// 长按「最近播放」任意卡片：勾选若干首批量加入歌单。
  Future<void> _recentMultiSelect(LibraryStore library) async {
    final tracks = library.recent.take(50).toList();
    if (tracks.isEmpty) return;
    final picked = <String>{};
    final done = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1B1B1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final allPicked = picked.length == tracks.length;
          return SafeArea(
            child: SizedBox(
              height: MediaQuery.sizeOf(ctx).height * 0.62,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 12, 4),
                    child: Row(
                      children: [
                        Text(
                          '最近播放 · 已选 ${picked.length}/${tracks.length}',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 13,
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () {
                            setSheet(() {
                              if (allPicked) {
                                picked.clear();
                              } else {
                                picked.addAll(tracks.map((e) => e.uid));
                              }
                            });
                          },
                          child: Text(
                            allPicked ? '反选' : '全选',
                            style: const TextStyle(color: Color(0xFFFF5B6C)),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      itemCount: tracks.length,
                      itemBuilder: (_, i) {
                        final t = tracks[i];
                        final on = picked.contains(t.uid);
                        return CheckboxListTile(
                          value: on,
                          dense: true,
                          activeColor: const Color(0xFFFF5B6C),
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(
                            t.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                            ),
                          ),
                          subtitle: Text(
                            t.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 11.5,
                            ),
                          ),
                          onChanged: (v) {
                            setSheet(() {
                              if (v == true) {
                                picked.add(t.uid);
                              } else {
                                picked.remove(t.uid);
                              }
                            });
                          },
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 6, 18, 10),
                    child: SizedBox(
                      width: double.infinity,
                      height: 44,
                      child: FilledButton(
                        onPressed: picked.isEmpty
                            ? null
                            : () => Navigator.of(ctx).pop(true),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFFFF5B6C),
                        ),
                        child: Text(
                          picked.isEmpty
                              ? '请选择歌曲'
                              : '加入歌单（${picked.length} 首）',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (done != true || !mounted) return;
    final sel = tracks.where((e) => picked.contains(e.uid)).toList();
    await _addToSheet(context, sel, library);
  }

  /// 批量加入歌单：选一个已有歌单，把选中的歌追加进去（已存在的自动跳过）。
  Future<void> _addToSheet(
    BuildContext context,
    List<MusicTrack> tracks,
    LibraryStore library,
  ) async {
    if (tracks.isEmpty) return;
    final sheets = library.sheets;
    if (sheets.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('还没有歌单，先去「我的歌单」新建一个')),
        );
      }
      return;
    }
    final picked = await showModalBottomSheet<MusicSheet>(
      context: context,
      backgroundColor: const Color(0xFF1B1B1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 16, 22, 6),
              child: Text(
                '加入歌单（已选 ${tracks.length} 首）',
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ),
            for (final sheet in sheets)
              ListTile(
                leading: const Icon(
                  Icons.queue_music_rounded,
                  color: Colors.white70,
                ),
                title: Text(
                  '${sheet.title}（${sheet.tracks.length} 首）',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 15),
                ),
                onTap: () => Navigator.of(ctx).pop(sheet),
              ),
          ],
        ),
      ),
    );
    if (picked == null) return;
    final exists = picked.tracks.map((e) => e.uid).toSet();
    final add = tracks.where((e) => !exists.contains(e.uid)).toList();
    if (add.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('这些歌已经在歌单里了')));
      }
      return;
    }
    await library.addSheet(
      MusicSheet(
        id: picked.id,
        title: picked.title,
        author: picked.author,
        cover: picked.cover,
        source: picked.source,
        tracks: [...picked.tracks, ...add],
      ),
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已加入「${picked.title}」 ${add.length} 首')),
      );
    }
  }

  Future<void> _openArtist(ArtistItem artist) async {
    await _loadAndPush(
      loader: () => context.read<RankService>().fetchArtistSongs(artist.id),
      sheet: (tracks) => MusicSheet(
        id: 'artist-${artist.id}',
        title: artist.name,
        author: '网易云歌手',
        cover: artist.avatar,
        tracks: tracks,
        source: 'wy',
      ),
    );
  }

  /// 顶部搜索入口：「寻觅好音乐」+ 胶囊搜索框（第四张图样式）。
  /// 标题直接用 [_sectionHeader]：字号 / 字重 / 行高与「今日推荐」完全一致。
  Widget _searchEntry(MiuixColors colors) {
    if (!_isPhone) {
      // 非手机形态：保持原有搜索框样式不动。
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeader('寻觅好音乐', subtitle: 'FIND MUSIC'),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 2),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => widget.onSearch(''),
              child: Container(
                height: 46,
                padding: const EdgeInsets.symmetric(horizontal: 18),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(23),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x0A000000),
                      blurRadius: 10,
                      offset: Offset(0, 3),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.search_rounded,
                      size: 20,
                      color: colors.onSurfaceVariantSummary,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '搜索歌曲、歌手、',
                      style: TextStyle(
                        color: colors.onSurfaceVariantSummary,
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader('寻觅好音乐', subtitle: 'FIND MUSIC'),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 2),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => widget.onSearch(''),
            child: CsSurface(
              radius: 23,
              height: 50,
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              // 文字在胶囊里垂直居中并略微下移（视觉上与左侧板块标题基线齐）。
              child: Align(
                alignment: const Alignment(-1, 0.14),
                child: Text(
                  '搜索歌曲、歌手、歌单',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 14,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 为你精选：左列网易云歌单、右列网易云歌曲（第二张图样式）。
  Widget _featuredSection(MiuixColors colors) {
    return FutureBuilder<List<MusicTrack>>(
      future: _daily,
      builder: (context, dailySnapshot) {
        final songs = dailySnapshot.data ?? const <MusicTrack>[];
        return FutureBuilder<List<RecommendedSheet>>(
          future: _sheets,
          builder: (context, sheetSnapshot) {
            final sheets = sheetSnapshot.data ?? const <RecommendedSheet>[];
            if (sheets.isEmpty && songs.isEmpty) {
              return const SizedBox.shrink();
            }
            final rows = <Widget>[];
            for (var i = 0; i < 3; i++) {
              final sheet = i < sheets.length ? sheets[i] : null;
              final song = i < songs.length ? songs[i] : null;
              if (sheet == null && song == null) break;
              rows.add(
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: sheet == null
                            ? const SizedBox.shrink()
                            : _featuredSheetCell(sheet, colors),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: song == null
                            ? const SizedBox.shrink()
                            : _featuredSongCell(song, songs, colors),
                      ),
                    ],
                  ),
                ),
              );
            }
            return Column(children: rows);
          },
        );
      },
    );
  }

  Widget _featuredSheetCell(RecommendedSheet sheet, MiuixColors colors) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openSheet(sheet),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TrackCover(url: sheet.cover, size: 58, radius: 12, shadow: true),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  sheet.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 13,
                    height: 1.25,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    _badge('${sheet.playCountText}播放', const Color(0xFFFF5B6C)),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        '网易云歌单',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Icon(
            Icons.play_arrow_rounded,
            size: 18,
            color: colors.onSurfaceVariantActions,
          ),
        ],
      ),
    );
  }

  Widget _featuredSongCell(
    MusicTrack track,
    List<MusicTrack> queue,
    MiuixColors colors,
  ) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _playAndOpen(track, queue),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TrackCover(url: track.cover, size: 58, radius: 12, shadow: true),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 13,
                    height: 1.25,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    _badge('小云', const Color(0xFF3D7EFF)),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        track.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Icon(
            Icons.play_arrow_rounded,
            size: 18,
            color: colors.onSurfaceVariantActions,
          ),
        ],
      ),
    );
  }

  Widget _badge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 9.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  /// 正在流行：大标题 + 副标题 + 两列歌曲卡片（封面 / 歌名 / 歌手）。
  Widget _trendingSection(MiuixColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 6, 18, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_isPhone)
                Row(
                  children: [
                    Container(
                      width: 4,
                      height: 22,
                      margin: const EdgeInsets.only(right: 9),
                      decoration: BoxDecoration(
                        gradient: Cs.brandGradient(Cs.accent(context)),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    Text(
                      '正在流行',
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 25,
                        fontWeight: FontWeight.w800,
                        height: 1.15,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ],
                )
              else
                Text(
                  '正在流行',
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    height: 1.15,
                    letterSpacing: 0.2,
                  ),
                ),
              const SizedBox(height: 5),
              Text(
                '今天值得留意的声音',
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary,
                  fontSize: 13.5,
                  height: 1.2,
                ),
              ),
            ],
          ),
        ),
        FutureBuilder<List<MusicTrack>>(
          future: _trending,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const SizedBox(
                height: 96,
                child: Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              );
            }
            final songs = snapshot.data ?? const <MusicTrack>[];
            if (songs.isEmpty) return _errorRow(colors, '正在流行加载失败');
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Column(
                children: [
                  for (var i = 0; i < songs.length; i += 2) ...[
                    Row(
                      children: [
                        Expanded(child: _trendingCard(colors, songs[i], songs)),
                        const SizedBox(width: 10),
                        Expanded(
                          child: i + 1 < songs.length
                              ? _trendingCard(colors, songs[i + 1], songs)
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ),
                    if (i + 2 < songs.length) const SizedBox(height: 10),
                  ],
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  /// 单张「正在流行」卡片：左侧方形封面，右侧歌名 + 歌手。
  Widget _trendingCard(
    MiuixColors colors,
    MusicTrack track,
    List<MusicTrack> queue,
  ) {
    return GestureDetector(
      onTap: () => _playAndOpen(track, queue),
      behavior: HitTestBehavior.opaque,
      child: _isPhone
          ? CsSurface(
              radius: 20,
              padding: const EdgeInsets.all(8),
              child: _trendingRow(colors, track),
            )
          : Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(18),
              ),
              child: _trendingRow(colors, track),
            ),
    );
  }

  Widget _trendingRow(MiuixColors colors, MusicTrack track) {
    return Row(
          children: [
            TrackCover(url: track.cover, size: 56, radius: _isPhone ? 14 : 13),
            const SizedBox(width: 8),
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
                      color: colors.onSurface,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    track.artist.isEmpty ? '未知歌手' : track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 11.5,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
  }

  Widget _errorRow(MiuixColors colors, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 30, 18, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 12,
              ),
            ),
          ),
          TextButton(
            onPressed: () => setState(_reload),
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Future<void> _onRefresh() async {
    final service = context.read<RankService>();
    // 换一轮数据：歌单/歌曲都会跳过已经推过的 ID，做到刷新不重复
    await service.refreshFeed();
    if (!mounted) return;
    setState(_reload);
    // 等首屏三块真正回来再收起指示器，避免一闪就停
    await Future.wait<void>([
      _daily.then((_) {}),
      _sheets.then((_) {}),
    ]);
  }

  Future<void> _openRank(RankItem rank) async {
    // 汽水没有公开榜单接口，交给榜单页用推荐流取歌
    if (rank.platform == 'qs') {
      Navigator.of(
        context,
      ).push(appleRoute(const RanksPage(initialPlatform: 'qs')));
      return;
    }
    const platformNames = {
      'wy': '网易云',
      'kg': '酷狗',
      'kw': '酷我',
      'tx': 'QQ 音乐',
      'apple': 'Apple Music',
      'qs': '汽水',
    };
    await _loadAndPush(
      loader: () => context.read<RankService>().fetchRankSongs(rank),
      sheet: (tracks) => MusicSheet(
        id: 'rank-${rank.platform}-${rank.id}',
        title: rank.name,
        author: '${platformNames[rank.platform] ?? ''}榜单',
        cover: rank.cover,
        tracks: tracks,
        source: rank.platform,
      ),
    );
  }

  void _openCatalog(int tab) {
    Navigator.of(context).push(appleRoute(_CatalogPage(initialTab: tab)));
  }

  Future<void> _openSheet(RecommendedSheet sheet) async {
    await _loadAndPush(
      loader: () => context.read<RankService>().fetchSongs(sheet.id),
      sheet: (tracks) => MusicSheet(
        id: 'wy-${sheet.id}',
        title: sheet.name,
        author: '网易云歌单',
        cover: sheet.cover,
        tracks: tracks,
        source: 'wy',
      ),
    );
  }

  Future<void> _loadAndPush({
    required Future<List<MusicTrack>> Function() loader,
    required MusicSheet Function(List<MusicTrack>) sheet,
  }) async {
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);

    var dialogOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(
          child: SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        ),
      ).then((_) => dialogOpen = false),
    );

    // 先关弹窗再判断存活：避免页面已销毁时遮罩残留在上一页
    void closeDialog() {
      if (!dialogOpen) return;
      dialogOpen = false;
      if (navigator.mounted && navigator.canPop()) navigator.pop();
    }

    try {
      final raw = await loader();
      closeDialog();
      if (!mounted) return;
      if (raw.isEmpty) {
        messenger.showSnackBar(const SnackBar(content: Text('该内容暂无歌曲')));
        return;
      }
      final tracks = raw;
      navigator.push(appleRoute(SheetPage(sheet: sheet(tracks))));
    } catch (e) {
      closeDialog();
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('加载失败：$e')));
    }
  }
}

/// 榜单 / 歌单「更多」列表页。
class _CatalogPage extends StatefulWidget {
  const _CatalogPage({required this.initialTab});

  final int initialTab;

  @override
  State<_CatalogPage> createState() => _CatalogPageState();
}

class _CatalogPageState extends State<_CatalogPage> {
  late final int _tab = widget.initialTab;
  late Future<List<RankItem>> _ranks;
  late Future<List<RecommendedSheet>> _sheets;

  @override
  void initState() {
    super.initState();
    final service = context.read<RankService>();
    _ranks = service.fetchAllRanks();
    _sheets = service.fetchRecommendedSheets(limit: 30);
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        backgroundColor: colors.background,
        elevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded, color: colors.onSurface),
        ),
        title: Text(
          _tab == 0 ? '全部榜单' : '全部歌单',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: FutureBuilder<List<RankItem>>(
        future: _ranks,
        builder: (context, rankSnapshot) {
          return FutureBuilder<List<RecommendedSheet>>(
            future: _sheets,
            builder: (context, sheetSnapshot) {
              final ranks = rankSnapshot.data ?? const <RankItem>[];
              final sheets = sheetSnapshot.data ?? const <RecommendedSheet>[];
              if (ranks.isEmpty && sheets.isEmpty) {
                return Center(
                  child: Text(
                    '加载中…',
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 13,
                    ),
                  ),
                );
              }
              final items = _tab == 0
                  ? ranks
                        .map(
                          (e) => _CatalogItem(
                            e.id,
                            e.name,
                            e.cover,
                            e.update,
                            platform: e.platform,
                          ),
                        )
                        .toList()
                  : sheets
                        .map(
                          (e) => _CatalogItem(
                            e.id,
                            e.name,
                            e.cover,
                            '${e.playCountText} 播放',
                          ),
                        )
                        .toList();
              return GridView.builder(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 30),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 14,
                  crossAxisSpacing: 12,
                  childAspectRatio: 0.72,
                ),
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final item = items[index];
                  return GestureDetector(
                    onTap: () => _open(item),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AspectRatio(
                          aspectRatio: 1,
                          child: TrackCover(
                            url: item.cover,
                            size: 999,
                            radius: 16,
                            shadow: true,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          item.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.onSurface,
                            fontSize: 12.5,
                            height: 1.25,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _open(_CatalogItem item) async {
    // 汽水榜单没有公开接口，统一交给榜单页处理
    if (_tab == 0 && item.platform == 'qs') {
      Navigator.of(
        context,
      ).push(appleRoute(const RanksPage(initialPlatform: 'qs')));
      return;
    }
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final service = context.read<RankService>();
    var dialogOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      ).then((_) => dialogOpen = false),
    );

    void closeDialog() {
      if (!dialogOpen) return;
      dialogOpen = false;
      if (navigator.mounted && navigator.canPop()) navigator.pop();
    }

    try {
      final isRank = _tab == 0;
      final tracks = isRank
          ? await service.fetchRankSongs(
              RankItem(id: item.id, name: item.name, platform: item.platform),
            )
          : await service.fetchSongs(item.id);
      closeDialog();
      if (!mounted) return;
      if (tracks.isEmpty) {
        messenger.showSnackBar(const SnackBar(content: Text('该内容暂无歌曲')));
        return;
      }
      const platformNames = {
        'wy': '网易云',
        'kg': '酷狗',
        'kw': '酷我',
        'tx': 'QQ 音乐',
        'apple': 'Apple Music',
        'qs': '汽水',
      };
      navigator.push(
        appleRoute(
          SheetPage(
            sheet: MusicSheet(
              id: 'catalog-${item.id}',
              title: item.name,
              author: isRank
                  ? '${platformNames[item.platform] ?? ''}榜单'
                  : '网易云歌单',
              cover: item.cover,
              tracks: tracks,
              source: item.platform,
            ),
          ),
        ),
      );
    } catch (e) {
      closeDialog();
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('加载失败：$e')));
    }
  }
}

class _CatalogItem {
  const _CatalogItem(
    this.id,
    this.name,
    this.cover,
    this.subtitle, {
    this.platform = 'wy',
  });

  final String id;
  final String name;
  final String? cover;
  final String subtitle;
  final String platform;
}

/// 海报卡：封面 + 底部渐变 + 白色标题（榜单）。
class _PosterCard extends StatelessWidget {
  const _PosterCard({
    required this.cover,
    required this.title,
    required this.width,
    required this.height,
    required this.radius,
    this.badge,
  });

  final String? cover;
  final String title;
  final double width;
  final double height;
  final double radius;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 8,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Stack(
          fit: StackFit.expand,
          children: [
            TrackCover(url: cover, size: width, radius: 0),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x00000000),
                    Color(0x22000000),
                    Color(0xB3000000),
                  ],
                  stops: [0.35, 0.62, 1],
                ),
              ),
            ),
            Positioned(
              left: 10,
              right: 10,
              bottom: 10,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      height: 1.2,
                      fontWeight: FontWeight.w700,
                      shadows: [
                        Shadow(color: Color(0x66000000), blurRadius: 6),
                      ],
                    ),
                  ),
                  if (badge != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      badge!,
                      style: const TextStyle(
                        color: Color(0xCCFFFFFF),
                        fontSize: 10.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
