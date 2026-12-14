import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../widgets/auto_image.dart';
import '../../core/cover_palette.dart';
import '../../plugins/plugin_manager.dart';
import '../../models/music_track.dart';
import '../../models/music_sheet.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../widgets/deep_theme.dart';
import '../widgets/player_detail_route.dart';
import '../widgets/track_cover.dart';
import '../../core/net_image.dart';

/// 播放队列路由：不再是「整页从底部升上来」，而是**封面收缩 + 内容淡入**——
/// 封面包在 Hero(tag: player-cover) 里，从播放页的大图缩成左上角小图，
/// 队列列表随背景一起淡入；返回时封面再长回中间（点小封面同样可以返回）。
///
/// 节奏比歌词页更慢更缓：520ms / easeInOutCubic，位移幅度也收一点，
/// 车机与手机上点「播放列表」都是慢慢铺开，不再是一下子弹出来。
Route<T> queueRoute<T>({bool deepTheme = false}) => playerDetailRoute<T>(
      deepTheme ? const DeepTheme(child: QueuePage()) : const QueuePage(),
      duration: const Duration(milliseconds: 520),
      reverseDuration: const Duration(milliseconds: 440),
      curve: Curves.easeInOutCubic,
      reverseCurve: Curves.easeInOutCubic,
      slideFrom: 0.018,
    );

/// 播放列表（队列）页：顺序/随机、循环模式、接下来播放。
class QueuePage extends StatefulWidget {
  const QueuePage({super.key});

  @override
  State<QueuePage> createState() => _QueuePageState();
}

class _QueuePageState extends State<QueuePage> {
  static const double _rowHeight = 68;

  final ScrollController _scroll = ScrollController();
  Color _accent = const Color(0xFF51607A);
  String? _accentSource;
  bool _autoScrolled = false;

  /// 长按进入多选：勾选若干首批量加入歌单。
  bool _selecting = false;
  final Set<String> _selected = <String>{};

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final library = context.watch<LibraryStore>();
    final track = player.current;

    if (track == null) {
      return const Scaffold(
        backgroundColor: Color(0xFF0B0B0D),
        body: Center(
          child: Text('暂无播放', style: TextStyle(color: Colors.white54)),
        ),
      );
    }

    if (track.cover != _accentSource) {
      _accentSource = track.cover;
      _loadAccent(track.cover);
    }

    if (!_autoScrolled && player.queue.isNotEmpty) {
      _autoScrolled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToCurrent());
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF0B0B0D),
        body: Stack(
          fit: StackFit.expand,
          children: [
            _background(track.cover),
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    _accent.withValues(alpha: 0.40),
                    _accent.withValues(alpha: 0.74),
                    const Color(0xFF0B0B0D),
                  ],
                  stops: const [0.0, 0.5, 1.0],
                ),
              ),
            ),
            SafeArea(
              child: Column(
                children: [
                  const SizedBox(height: 6),
                  // 抓手 / 标题这一条可以下拉返回：和「整页拉起」的转场
                  // 收尾动作一致，用户不需要非去点左上角的箭头。
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onVerticalDragEnd: (d) {
                      if (_selecting) return;
                      if ((d.primaryVelocity ?? 0) > 200) {
                        Navigator.of(context).maybePop();
                      }
                    },
                    child: Column(
                      children: [
                        Container(
                          width: 38,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.3),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 2, 12, 0),
                          child: Row(
                            children: [
                              IconButton(
                                onPressed: () {
                                  if (_selecting) {
                                    setState(() {
                                      _selecting = false;
                                      _selected.clear();
                                    });
                                  } else {
                                    Navigator.of(context).maybePop();
                                  }
                                },
                                icon: Icon(
                                  _selecting
                                      ? Icons.close_rounded
                                      : Icons.keyboard_arrow_down_rounded,
                                ),
                                color: Colors.white.withValues(alpha: 0.8),
                                iconSize: 28,
                              ),
                              if (_selecting) ...[
                                Text(
                                  '已选 ${_selected.length} 首',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const Spacer(),
                                // 全选 / 反选：长列表里逐条点太慢，尤其想把
                                // 整个队列丢进歌单、或者只挑没选中的那几首时。
                                _selectAction(
                                  icon: _selected.length == player.queue.length &&
                                          player.queue.isNotEmpty
                                      ? Icons.remove_done_rounded
                                      : Icons.done_all_rounded,
                                  tooltip:
                                      _selected.length == player.queue.length &&
                                              player.queue.isNotEmpty
                                          ? '取消全选'
                                          : '全选',
                                  onTap: () => _toggleSelectAll(player),
                                ),
                                _selectAction(
                                  icon: Icons.swap_horiz_rounded,
                                  tooltip: '反选',
                                  onTap: () => _invertSelection(player),
                                ),
                                // 多选之后出现的红心：一键把勾选的歌批量收藏，
                                // 不必退出多选再逐首长按。
                                _selectAction(
                                  icon: Icons.favorite_rounded,
                                  tooltip: '收藏选中歌曲',
                                  color: const Color(0xFFFF4D6D),
                                  onTap: () =>
                                      _favoriteSelected(player, library),
                                ),
                                TextButton.icon(
                                  onPressed: _selected.isEmpty
                                      ? null
                                      : () => _addToSheet(
                                          context,
                                          player.queue
                                              .where(
                                                (e) =>
                                                    _selected.contains(e.uid),
                                              )
                                              .toList(),
                                          library,
                                        ),
                                  icon: const Icon(
                                    Icons.playlist_add_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('加入歌单'),
                                  style: TextButton.styleFrom(
                                    foregroundColor: Colors.white,
                                  ),
                                ),
                              ] else ...[
                                const Spacer(),
                                Text(
                                  '${player.queue.length} 首',
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.55),
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  _header(track),
                  const SizedBox(height: 14),
                  _modes(player),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Row(
                      children: [
                        const Text(
                          '接下来播放',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${player.queue.length} 首',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.5),
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(width: 4),
                        // 定位到正在播放的那一首（长列表里最常用的操作）
                        IconButton(
                          onPressed: _scrollToCurrent,
                          tooltip: '定位到正在播放',
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.all(6),
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                          icon: Icon(
                            Icons.my_location_rounded,
                            size: 17,
                            color: Colors.white.withValues(alpha: 0.85),
                          ),
                        ),
                        // 播放列表旁的三点：多选 / 加入歌单 / 全选 / 反选 /
                        // 批量收藏统一收在这里；长按单曲只留一键收藏。
                        IconButton(
                          onPressed: () => _queueMore(player, library),
                          tooltip: '播放列表操作',
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.all(6),
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                          icon: Icon(
                            Icons.more_horiz_rounded,
                            size: 19,
                            color: Colors.white.withValues(alpha: 0.85),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                      itemExtent: _rowHeight,
                      itemCount: player.queue.length,
                      itemBuilder: (context, index) {
                        final item = player.queue[index];
                        final current = player.current?.uid == item.uid;
                        return _row(
                          context,
                          player,
                          library,
                          item,
                          index,
                          current,
                        );
                      },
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

  Widget _header(MusicTrack track) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 2, 24, 0),
      child: Row(
        children: [
          // 点左上角这枚小封面（头像）= 返回播放页：和大封面之间的
          // Hero 飞行让「缩回去」这个动作有明确的来路。
          GestureDetector(
            onTap: () => Navigator.of(context).maybePop(),
            child: Hero(
              tag: 'player-cover',
              createRectTween: (begin, end) =>
                  MaterialRectArcTween(begin: begin, end: end),
              child: TrackCover(url: track.cover, size: 60, radius: 12),
            ),
          ),
          const SizedBox(width: 12),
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
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  track.artist.isEmpty ? '未知歌手' : track.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.62),
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _modes(PlayerService player) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        children: [
          _ModePill(
            icon: player.shuffle
                ? Icons.shuffle_rounded
                : Icons.format_list_bulleted_rounded,
            label: player.shuffle ? '随机播放' : '顺序播放',
            active: player.shuffle,
            onTap: player.toggleShuffle,
          ),
          const SizedBox(width: 10),
          // 循环模式恢复可点，状态落盘：退出重开仍保持
          _ModePill(
            icon: player.repeat
                ? Icons.repeat_one_rounded
                : Icons.format_list_numbered_rounded,
            label: player.repeat ? '单曲循环' : '顺序播放',
            active: player.repeat,
            onTap: player.toggleRepeat,
          ),
        ],
      ),
    );
  }

  Widget _selectAction({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color? color,
  }) {
    return IconButton(
      onPressed: onTap,
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.all(4),
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      icon: Icon(
        icon,
        size: 19,
        color: color ?? Colors.white.withValues(alpha: 0.85),
      ),
    );
  }

  /// 全选 / 取消全选：已全选时再点一次就清空并退出多选。
  void _toggleSelectAll(PlayerService player) {
    final all = player.queue.map((e) => e.uid).toList();
    setState(() {
      if (all.isNotEmpty && _selected.length == all.length) {
        _selected.clear();
        _selecting = false;
        return;
      }
      _selecting = true;
      _selected
        ..clear()
        ..addAll(all);
    });
  }

  /// 反选：已选中的取消、没选中的选上；反选后为空则退出多选。
  void _invertSelection(PlayerService player) {
    final next = <String>{
      for (final e in player.queue)
        if (!_selected.contains(e.uid)) e.uid,
    };
    setState(() {
      _selected
        ..clear()
        ..addAll(next);
      _selecting = _selected.isNotEmpty;
    });
  }

  Widget _row(
    BuildContext context,
    PlayerService player,
    LibraryStore library,
    MusicTrack item,
    int index,
    bool current,
  ) {
    final picked = _selected.contains(item.uid);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Material(
        color: picked
            ? Colors.white.withValues(alpha: 0.16)
            : (current
                  ? Colors.white.withValues(alpha: 0.12)
                  : Colors.transparent),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onLongPress: () {
            if (_selecting) {
              setState(() {
                if (!_selected.remove(item.uid)) _selected.add(item.uid);
                if (_selected.isEmpty) _selecting = false;
              });
              return;
            }
            // 长按 = 快捷菜单：收藏放在第一项，一次点击就能收藏，
            // 不用先长按进多选再翻菜单。
            _trackMore(context, item, fromLongPress: true);
          },
          onTap: () {
            if (_selecting) {
              setState(() {
                if (!_selected.remove(item.uid)) _selected.add(item.uid);
                if (_selected.isEmpty) _selecting = false;
              });
              return;
            }
            player.playQueueAt(index);
            library.addRecent(item);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                if (_selecting)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Icon(
                      // 多选时勾选的歌亮红心，一眼看清选了哪些。
                      picked
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      color: picked
                          ? const Color(0xFFFF4D6D)
                          : Colors.white38,
                      size: 22,
                    ),
                  ),
                TrackCover(url: item.cover, size: 46, radius: 10),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: current
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.92),
                          fontSize: 15,
                          fontWeight: current
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        item.artist.isEmpty ? '未知歌手' : item.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.45),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => _trackMore(context, item),
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    size: 20,
                    color: Colors.white.withValues(alpha: 0.55),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _background(String? cover) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 600),
      color: _accent,
      child: cover == null || cover.isEmpty
          ? const SizedBox.expand()
          : ImageFiltered(
              imageFilter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
              child: AutoImage(
                imageUrl: cover,
                httpHeaders: imageHeaders(cover),
                fit: BoxFit.cover,
                // 全屏模糊背景：模糊后看不出细节，按原图解码纯属浪费
                // 内存与 GPU（列表滚动时尤其明显），限到 300px 宽。
                memCacheWidth: 300,
                // 队列页是长列表，背景图不做淡入（省掉一条动画时间轴）
                fadeInDuration: Duration.zero,
                errorWidget: (_, __, ___) => const SizedBox.expand(),
              ),
            ),
    );
  }

  Future<void> _loadAccent(String? url) async {
    final color = await CoverPalette.of(url);
    if (!mounted || _accentSource != url) return;
    setState(() => _accent = color);
  }

  void _scrollToCurrent() {
    final player = context.read<PlayerService>();
    final index = player.index;
    if (index < 0 || !_scroll.hasClients) return;
    final target =
        (index * _rowHeight - _scroll.position.viewportDimension * 0.4)
            .clamp(0.0, _scroll.position.maxScrollExtent)
            .toDouble();
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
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
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('还没有歌单，先去「我的歌单」新建一个')));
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
      setState(() {
        _selecting = false;
        _selected.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已加入「${picked.title}」 ${add.length} 首')),
      );
    }
  }

  /// 播放列表标题旁的三点菜单：多选 / 加入歌单 / 全选 / 反选 / 批量收藏。
  /// 单选长按不再堆一长串，批量类操作统一从这里进。
  void _queueMore(PlayerService player, LibraryStore library) {
    final pickedCount = _selecting ? _selected.length : 0;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1B1B1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 16, 22, 6),
              child: Text(
                '播放列表 · ${player.queue.length} 首'
                '${pickedCount > 0 ? " · 已选 $pickedCount 首" : ""}',
                style: const TextStyle(color: Colors.white54, fontSize: 12.5),
              ),
            ),
            ListTile(
              leading: const Icon(
                Icons.checklist_rounded,
                color: Colors.white70,
              ),
              title: Text(
                _selecting ? '退出多选' : '多选',
                style: const TextStyle(color: Colors.white),
              ),
              subtitle: const Text(
                '勾选多首批量收藏 / 加入歌单',
                style: TextStyle(color: Colors.white38, fontSize: 11),
              ),
              onTap: () {
                Navigator.of(sheetContext).pop();
                setState(() {
                  if (_selecting) {
                    _selecting = false;
                    _selected.clear();
                  } else {
                    _selecting = true;
                    _selected.clear();
                  }
                });
              },
            ),
            ListTile(
              leading: const Icon(
                Icons.playlist_add_rounded,
                color: Colors.white70,
              ),
              title: Text(
                pickedCount > 0
                    ? '加入歌单（已选 $pickedCount 首）'
                    : '加入歌单（整个列表）',
                style: const TextStyle(color: Colors.white),
              ),
              onTap: () {
                Navigator.of(sheetContext).pop();
                final tracks = pickedCount > 0
                    ? player.queue
                        .where((e) => _selected.contains(e.uid))
                        .toList()
                    : List<MusicTrack>.from(player.queue);
                _addToSheet(context, tracks, library);
              },
            ),
            ListTile(
              leading: const Icon(
                Icons.done_all_rounded,
                color: Colors.white70,
              ),
              title: const Text(
                '全选',
                style: TextStyle(color: Colors.white),
              ),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _toggleSelectAll(player);
              },
            ),
            ListTile(
              leading: const Icon(
                Icons.swap_horiz_rounded,
                color: Colors.white70,
              ),
              title: const Text(
                '反选',
                style: TextStyle(color: Colors.white),
              ),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _invertSelection(player);
              },
            ),
            ListTile(
              leading: const Icon(
                Icons.favorite_rounded,
                color: Color(0xFFFF4D6D),
              ),
              title: Text(
                pickedCount > 0
                    ? '收藏选中 $pickedCount 首'
                    : '收藏整个列表',
                style: const TextStyle(color: Colors.white),
              ),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _favoriteSelected(player, library);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// 批量收藏：多选时收藏勾选的歌，未多选时收藏整个队列。
  /// 只补没收藏的；若已全部收藏，再点一次统一取消。
  ///
  /// 走 LibraryStore 的批量接口：一次去重、一次 notify、一次落盘。
  /// 以前这里对 950 首逐条 toggleFavorite，触发 950 次全量写盘直接闪退。
  bool _favBusy = false;

  Future<void> _favoriteSelected(
    PlayerService player,
    LibraryStore library,
  ) async {
    if (_favBusy) return;
    final tracks = _selecting
        ? player.queue.where((e) => _selected.contains(e.uid)).toList()
        : List<MusicTrack>.from(player.queue);
    if (tracks.isEmpty) {
      _toastMsg('还没有选中歌曲');
      return;
    }
    final pending = tracks.where((e) => !library.isFavorite(e)).toList();
    _favBusy = true;
    try {
      if (pending.isEmpty) {
        final n = await library.removeFavoritesBatch(tracks);
        _toastMsg('已取消收藏 $n 首');
      } else {
        final n = await library.addFavoritesBatch(pending);
        _toastMsg('已收藏 $n 首');
      }
    } catch (e) {
      _toastMsg('操作失败，请重试');
    } finally {
      _favBusy = false;
    }
  }

  void _trackMore(
    BuildContext context,
    MusicTrack item, {
    bool fromLongPress = false,
  }) {
    final player = context.read<PlayerService>();
    final library = context.read<LibraryStore>();
    final fav = library.isFavorite(item);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1B1B1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 长按进来时，收藏置顶：一次点击就完成，不再往下翻。
            if (fromLongPress)
              ListTile(
                leading: Icon(
                  fav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                  color: fav ? const Color(0xFFFF4D6D) : Colors.white70,
                ),
                title: Text(
                  fav ? '从我喜欢的音乐移除' : '加入我喜欢的音乐',
                  style: const TextStyle(color: Colors.white),
                ),
                subtitle: Text(
                  fav ? '已在我喜欢的音乐里' : '一键加入「我喜欢的音乐」',
                  style: const TextStyle(color: Colors.white38, fontSize: 11),
                ),
                onTap: () {
                  library.toggleFavorite(item);
                  Navigator.of(sheetContext).pop();
                  _toastMsg(
                    fav
                        ? '已从我喜欢移除「${item.title}」'
                        : '已加入我喜欢的音乐「${item.title}」',
                  );
                },
              ),
            // 「加入歌单 / 多选」从长按快捷菜单移到播放列表旁的三点菜单，
            // 长按只保留一键收藏；单曲级的这两项仍留在行尾三点里。
            if (!fromLongPress)
              ListTile(
                leading: const Icon(
                  Icons.playlist_add_rounded,
                  color: Colors.white70,
                ),
                title: const Text(
                  '加入歌单',
                  style: TextStyle(color: Colors.white),
                ),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _addToSheet(context, [item], library);
                },
              ),
            if (!fromLongPress)
              ListTile(
                leading: const Icon(
                  Icons.checklist_rounded,
                  color: Colors.white70,
                ),
                title: const Text(
                  '多选',
                  style: TextStyle(color: Colors.white),
                ),
                subtitle: const Text(
                  '勾选多首批量加入歌单',
                  style: TextStyle(color: Colors.white38, fontSize: 11),
                ),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  setState(() {
                    _selecting = true;
                    _selected.add(item.uid);
                  });
                },
              ),
            ListTile(
              leading: const Icon(
                Icons.play_arrow_rounded,
                color: Colors.white70,
              ),
              title: const Text('立即播放', style: TextStyle(color: Colors.white)),
              onTap: () {
                final index = player.queue.indexWhere((e) => e.uid == item.uid);
                if (index >= 0) player.playQueueAt(index);
                Navigator.of(sheetContext).pop();
              },
            ),
            if (!fromLongPress)
              ListTile(
                leading: Icon(
                  fav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                  color: fav ? const Color(0xFFFF4D6D) : Colors.white70,
                ),
                title: Text(
                  fav ? '取消收藏' : '收藏',
                  style: const TextStyle(color: Colors.white),
                ),
                onTap: () {
                  library.toggleFavorite(item);
                  Navigator.of(sheetContext).pop();
                },
              ),
            ListTile(
              leading: const Icon(
                Icons.info_outline_rounded,
                color: Colors.white70,
              ),
              title: Text(
                '${item.album.isEmpty ? "未知专辑" : item.album} · '
                '${context.read<PluginManager>().trackSourceName(item)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white54, fontSize: 13),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _toastMsg(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
      );
  }
}

class _ModePill extends StatelessWidget {
  const _ModePill({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: active ? 0.22 : 0.10),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: Colors.white.withValues(alpha: 0.9)),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.9),
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
