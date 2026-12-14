import 'package:flutter/material.dart';

import '../../models/music_sheet.dart';
import '../../services/bubble_pro_service.dart';
import '../pages/player_page.dart';
import '../pages/sheet_page.dart';
import '../widgets/track_cover.dart';

/// 首页「气泡水Pro 汽水音乐榜」——三套榜单（热歌榜 / 新歌榜 / 欧美榜）。
/// 对齐气泡水Pro「发现」页样式：HOT 主视觉大卡 + 其余榜单列表行。
/// 数据来自气泡水Pro /api/rec/discover + /api/rec/chart。
class BubbleChartSection extends StatefulWidget {
  const BubbleChartSection({super.key});

  @override
  State<BubbleChartSection> createState() => _BubbleChartSectionState();
}

class _BubbleChartSectionState extends State<BubbleChartSection> {
  // 1.51f 懒加载：榜单区块在首屏最上方，延迟 250ms 发请求——让首页首帧
  // 先完成渲染，避免网络 + 图片解码和首帧抢主线程（下滑卡顿的来源之一）。
  Future<BpDiscover>? _future;

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(milliseconds: 250), () {
      if (mounted) setState(() => _future = BubbleProService.instance.discover());
    });
  }

  void _open(BpBoard board) async {
    final tracks = await BubbleProService.instance.chart(board);
    if (!mounted || tracks.isEmpty) return;
    final sheet = MusicSheet(
      id: 'bp-chart-${board.id}',
      title: board.name,
      author: board.desc,
      cover: board.cover,
      source: 'sd',
      tracks: tracks.map(BubbleProService.toTrack).toList(),
    );
    Navigator.of(context).push(appleRoute(SheetPage(sheet: sheet)));
  }

  @override
  Widget build(BuildContext context) {
    // 懒加载占位：future 尚未创建（首帧窗口内）时不构建任何图片卡片。
    final future = _future;
    if (future == null) return const SizedBox.shrink();
    return FutureBuilder<BpDiscover>(
      future: future,
      builder: (context, snap) {
        final boards = snap.data?.boards ?? const <BpBoard>[];
        if (boards.isEmpty) return const SizedBox.shrink();
        final first = boards.first;
        final covers = [for (final b in boards.take(3)) b.cover];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionHeader(
              context,
              '汽水排行榜',
              icon: Icons.insights_rounded,
              sub: '实时榜 · 每小时更新',
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: _spotlight(context, first, covers),
            ),
            if (boards.length > 1) ...[
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: Column(
                  children: [
                    for (int i = 1; i < boards.length; i++) ...[
                      _boardRow(context, boards[i]),
                      if (i < boards.length - 1) const SizedBox(height: 10),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  /// HOT 主视觉大卡：深色渐变 + 右侧三张封面斜排拼贴。
  Widget _spotlight(BuildContext context, BpBoard board, List<String> covers) {
    return GestureDetector(
      onTap: () => _open(board),
      child: Container(
        height: 176,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF1F4A3A), Color(0xFF14262E), Color(0xFF101820)],
          ),
          border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF3CE59B).withValues(alpha: 0.14),
              blurRadius: 24,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            // 右侧斜排封面拼贴
            Positioned(
              right: -12,
              top: 14,
              bottom: 14,
              child: Row(
                children: [
                  for (int i = 0; i < covers.take(3).length; i++)
                    Transform.translate(
                      offset: Offset(i * -24.0, (i.isEven ? -6 : 10).toDouble()),
                      child: Transform.rotate(
                        angle: (i - 1) * 0.09,
                        child: Container(
                          width: 100 - i * 6,
                          height: 100 - i * 6,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.16),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.4),
                                blurRadius: 14,
                                offset: const Offset(0, 6),
                              ),
                            ],
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: covers[i].isNotEmpty
                              ? Image.network(
                                  covers[i],
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) => const Icon(
                                    Icons.album_rounded,
                                    color: Colors.white54,
                                  ),
                                )
                              : const Icon(Icons.album_rounded,
                                  color: Colors.white54),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Positioned(
              left: 18,
              top: 18,
              right: 128,
              bottom: 18,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFF3CE59B).withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: const Color(0xFF3CE59B).withValues(alpha: 0.35),
                      ),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.local_fire_department_rounded,
                            size: 13, color: Color(0xFF3CE59B)),
                        SizedBox(width: 4),
                        Text(
                          'HOT',
                          style: TextStyle(
                            color: Color(0xFF3CE59B),
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        board.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 23,
                          height: 1.15,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.2,
                        ),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        '实时热度 · 点开整榜播放',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 11.5,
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
    );
  }

  /// 其余榜单列表行：封面 + 标题 + 副标题 + 箭头。
  Widget _boardRow(BuildContext context, BpBoard b) {
    return GestureDetector(
      onTap: () => _open(b),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.045),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.18),
          ),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: b.cover.isNotEmpty
                  ? TrackCover(url: b.cover, size: 52, radius: 12)
                  : Container(
                      width: 52,
                      height: 52,
                      color: const Color(0xFF1E5C46),
                      child: const Icon(Icons.leaderboard_rounded,
                          color: Colors.white70, size: 26),
                    ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    b.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurface,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '实时榜单 · 整榜播放',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant
                          .withValues(alpha: 0.75),
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                color: Theme.of(context).colorScheme.onSurfaceVariant
                    .withValues(alpha: 0.6),
                size: 22),
          ],
        ),
      ),
    );
  }
}

/// 首页「汽水音乐精选歌单」——对齐气泡水Pro「发现」页：两列网格卡片，
/// 方形封面 + 「歌单」角标 + 两行标题 + 一行描述。
/// 数据来自气泡水Pro /api/rec/discover 的 playlists，每次进入 / 刷新展示不同一批。
class BubblePlaylistSection extends StatefulWidget {
  const BubblePlaylistSection({super.key});

  @override
  State<BubblePlaylistSection> createState() => _BubblePlaylistSectionState();
}

class _BubblePlaylistSectionState extends State<BubblePlaylistSection> {
  // 1.51f 懒加载：精选歌单位于首屏下方，延迟 700ms 才发请求 / 建卡片，
  // 首屏滚动稳定后再加载，进一步摊薄单帧开销。
  Future<BpDiscover>? _future;
  int _seed = DateTime.now().day;

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _future = BubbleProService.instance.discover());
    });
  }

  void _refresh() => setState(() => _seed++);

  void _open(BpPlaylist pl) async {
    final tracks = await BubbleProService.instance.playlist(pl);
    if (!mounted || tracks.isEmpty) return;
    final sheet = MusicSheet(
      id: 'bp-pl-${pl.id}',
      title: pl.name,
      author: '汽水精选 · ${pl.count} 首',
      cover: pl.cover,
      source: 'sd',
      tracks: tracks.map(BubbleProService.toTrack).toList(),
    );
    if (!mounted) return;
    Navigator.of(context).push(appleRoute(SheetPage(sheet: sheet)));
  }

  @override
  Widget build(BuildContext context) {
    final future = _future;
    if (future == null) return const SizedBox.shrink();
    return FutureBuilder<BpDiscover>(
      future: future,
      builder: (context, snap) {
        var list = snap.data?.playlists ?? const <BpPlaylist>[];
        if (list.isEmpty) return const SizedBox.shrink();
        // 每次刷新从随机起点取 6 张，形成「不定时切换歌单」。
        final ordered = <BpPlaylist>[...list];
        final start = _seed % ordered.length;
        list = [
          ...ordered.sublist(start),
          ...ordered.sublist(0, start),
        ].take(6).toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionHeader(
              context,
              '精选歌单',
              icon: Icons.auto_awesome_mosaic_rounded,
              sub: '按心情与场景挑好 · 点开即整单播放',
              onRefresh: _refresh,
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: LayoutBuilder(
                builder: (context, c) {
                  const gap = 12.0;
                  final w = (c.maxWidth - gap) / 2;
                  return Wrap(
                    spacing: gap,
                    runSpacing: 18,
                    children: [
                      for (final p in list) _playlistTile(context, p, w),
                    ],
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _playlistTile(BuildContext context, BpPlaylist p, double width) {
    return GestureDetector(
      onTap: () => _open(p),
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: p.cover.isNotEmpty
                        ? TrackCover(url: p.cover, radius: 18)
                        : Container(
                            color: const Color(0xFF2A3D34),
                            child: const Icon(Icons.library_music_rounded,
                                color: Colors.white70, size: 34),
                          ),
                  ),
                  Positioned(
                    left: 10,
                    top: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.38),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.play_arrow_rounded,
                              size: 13, color: Colors.white),
                          SizedBox(width: 2),
                          Text(
                            '歌单',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 9),
            // 标题固定两行高度、描述固定一行，保证两列逐行对齐。
            SizedBox(
              height: 36,
              child: Text(
                p.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontSize: 13,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(height: 2),
            SizedBox(
              height: 14,
              child: Text(
                p.cover.isNotEmpty ? '汽水精选 · 整单播放' : ' ',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant
                      .withValues(alpha: 0.7),
                  fontSize: 11,
                  height: 1.2,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 板块标题：图标徽标 + 主标题 + 副标题 + 可选「换一批」。
Widget _sectionHeader(
  BuildContext context,
  String title, {
  required IconData icon,
  required String sub,
  VoidCallback? onRefresh,
}) {
  final scheme = Theme.of(context).colorScheme;
  return Padding(
    padding: const EdgeInsets.fromLTRB(18, 4, 18, 0),
    child: Row(
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Icon(icon, size: 19, color: scheme.primary),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                ),
              ),
            ],
          ),
        ),
        if (onRefresh != null)
          GestureDetector(
            onTap: onRefresh,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('换一批',
                    style: TextStyle(fontSize: 12, color: scheme.primary)),
                const SizedBox(width: 3),
                Icon(Icons.refresh_rounded, size: 14, color: scheme.primary),
              ],
            ),
          ),
      ],
    ),
  );
}
