import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/music_quality.dart';
import '../../models/music_sheet.dart';
import '../../models/music_track.dart';
import '../../services/cloud_drive_service.dart';
import '../../services/library_store.dart';
import '../../services/local_music_service.dart';
import '../../services/player_service.dart';
import '../widgets/cover_palette.dart';
import '../widgets/page_bg.dart';
import '../widgets/quality_badge.dart';
import '../widgets/scan_music_dialog.dart';
import '../widgets/song_actions_sheet.dart';
import '../widgets/track_cover.dart';
import 'player_page.dart';
import 'scan_settings_page.dart';
import 'sheet_page.dart';

/// 媒体排序方式（与「媒体排序」面板一一对应）
enum _LocalSort {
  name('按名称'),
  artist('按艺术家'),
  addedAsc('按添加时间'),
  addedDesc('按添加时间降序'),
  modifiedAsc('按修改时间'),
  modifiedDesc('按修改时间降序'),
  durationAsc('按时长'),
  durationDesc('按时长降序'),
  playAsc('按播放次数'),
  playDesc('按播放次数降序');

  const _LocalSort(this.label);
  final String label;
}

/// 本地音乐：读取设备媒体库，按 歌曲 / 歌手 / 专辑 / 文件夹 / 歌单 浏览。
///
/// 播放复用当前播放页与播放队列（不是独立的小播放器）。
class LocalMusicPage extends StatefulWidget {
  const LocalMusicPage({super.key});

  @override
  State<LocalMusicPage> createState() => _LocalMusicPageState();
}

class _LocalMusicPageState extends State<LocalMusicPage> {
  final LocalMusicService _svc = LocalMusicService.instance;
  final TextEditingController _searchCtrl = TextEditingController();

  bool _loading = true;
  String _error = '';
  String _query = '';
  int _tab = 0;
  _LocalSort _sort = _LocalSort.modifiedDesc;

  /// 长按多选：非空即处于选择模式
  final Set<String> _selected = <String>{};

  /// 封面（songId -> file://路径），全部来自本地文件内嵌图，不联网
  final Map<String, String> _covers = <String, String>{};
  final Set<String> _coverPending = <String>{};

  /// 探测 + 联网都没拿到封面的歌，不再重复请求
  final Set<String> _metaTried = <String>{};

  /// 定位当前播放：滚动控制器 + 各行 BuildContext（用于 ensureVisible）
  final ScrollController _scroll = ScrollController();
  final GlobalKey _headerKey = GlobalKey();
  final Map<String, GlobalKey> _tileKeys = <String, GlobalKey>{};

  /// 高亮态：定位后短暂高亮目标行，1.6s 后清除
  String _highlightId = '';

  /// 悬浮定位按钮的纵向位置（0~1，占屏幕高度的比例），可上下拖动并记住
  double _fabY = 0.62;
  static const String _fabKey = 'local_locate_fab_y';

  /// 背景着色：取当前播放的本地歌曲封面主色
  String? _bgCover;
  Color? _bgColor;

  /// 列表是否正在快速滑动。
  /// 滑动中不做封面 / 采样率探测：以前每滑到一行就同步读一次文件标签
  /// （甚至联网兜底），一屏十几首同时发 IO，帧时间直接被 IO 吃掉。
  /// 现在滑完停 260ms 再统一补，滑动过程中一帧只做绘制。
  bool _scrolling = false;
  Timer? _scrollTimer;

  bool _onScrollNotification(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    if (n is ScrollStartNotification || n is ScrollUpdateNotification) {
      _scrolling = true;
      _scrollTimer?.cancel();
      _scrollTimer = Timer(const Duration(milliseconds: 260), () {
        if (!mounted || !_scrolling) return;
        // 停下来再补探测：setState 让当前可见行重新走一遍 postFrame 逻辑
        setState(() => _scrolling = false);
      });
    } else if (n is ScrollEndNotification) {
      _scrollTimer?.cancel();
      if (_scrolling) setState(() => _scrolling = false);
    }
    return false;
  }

  void _syncBgColor(MusicTrack? playing) {
    final cover = playing?.source == 'local' ? (playing?.cover ?? '') : '';
    if (cover == _bgCover) return;
    _bgCover = cover;
    if (cover.isEmpty) {
      if (_bgColor == null) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _bgColor = null);
      });
      return;
    }
    CoverPalette.of(cover).then((c) {
      // build 期间不能直接 setState，推到帧末
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _bgCover != cover) return;
        setState(() => _bgColor = c);
      });
    });
  }

  Future<void> _restoreFabY() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getDouble(_fabKey);
      if (v != null && mounted) setState(() => _fabY = v.clamp(0.10, 0.86));
    } catch (_) {}
  }

  Future<void> _saveFabY(double v) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_fabKey, v);
    } catch (_) {}
  }

  /// 扫描面板数据源
  final ValueNotifier<List<String>> _scanNames = ValueNotifier<List<String>>(
    const <String>[],
  );
  final ValueNotifier<bool> _scanDone = ValueNotifier<bool>(false);
  DateTime _scanStart = DateTime.now();
  bool _scanOpen = false;

  static const _tabs = <String>['歌曲', '歌手', '专辑', '文件夹', '歌单'];

  bool get _selecting => _selected.isNotEmpty;

  @override
  void initState() {
    super.initState();
    // 进页面静默加载：不再自动弹「扫描歌曲」面板（用户反馈进软件就弹很烦）。
    // 需要扫描时点右上角刷新（走扫描面板），或在「设置 → 扫描设置」里操作。
    _svc.revision.addListener(_onRevision);
    _restoreFabY();
    unawaited(_bootstrap());
  }

  /// 先用上次的扫描结果秒开列表，再在后台静默刷新媒体库。
  /// 这样切到本地音乐不会看到转圈，也不会每次都从头扫一遍。
  Future<void> _bootstrap() async {
    final cached = await _svc.hydrate();
    if (!mounted) return;
    if (cached) {
      setState(() => _loading = false);
      unawaited(_prefetchCovers(_svc.songs));
    }
    // 3 分钟内刚扫过就不重复扫（切 Tab 不再触发扫描）
    final t = _svc.lastLoadedAt;
    final fresh =
        t != null && DateTime.now().difference(t) < const Duration(minutes: 3);
    if (fresh) return;
    // 有缓存时把刷新推迟一点，先进页面再在后台补，不抢首屏 IO
    if (cached) {
      await Future<void>.delayed(const Duration(milliseconds: 600));
      if (!mounted) return;
    }
    await _load(force: true, silent: cached);
  }

  /// 重新扫描媒体库后，清掉本页的封面缓存，强制重取（修「封面一直是空的」）
  void _onRevision() {
    if (!mounted) return;
    setState(() {
      _covers.clear();
      _metaTried.clear();
      _coverPending.clear();
    });
    unawaited(_prefetchCovers(_svc.songs));
  }

  @override
  void dispose() {
    _scrollTimer?.cancel();
    _svc.revision.removeListener(_onRevision);
    _searchCtrl.dispose();
    _scanNames.dispose();
    _scanDone.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({
    bool force = false,
    bool showScan = false,
    bool silent = false,
  }) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = '';
      });
    }
    if (showScan) {
      _scanNames.value = const <String>[];
      _scanDone.value = false;
      _scanStart = DateTime.now();
      if (mounted && !_scanOpen) {
        _scanOpen = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_openScanDialog());
        });
      }
    }
    final list = await _svc.load(force: force);
    if (!mounted) return;
    // 扫描面板：把扫到的文件名一条条刷出来（原生一次返回，这里分批渲染）
    if (showScan) {
      final names = list.map((e) => e.fileName).toList();
      const step = 60;
      for (var i = 0; i < names.length; i += step) {
        if (!mounted) break;
        final end = (i + step).clamp(0, names.length);
        _scanNames.value = <String>[
          ..._scanNames.value,
          ...names.sublist(i, end),
        ];
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
      _scanDone.value = true;
    }
    setState(() {
      _loading = false;
      _error = _svc.error;
    });
    if (list.isEmpty && _svc.error.isNotEmpty) {
      _toast(_svc.error);
    }
    // 列表就绪后在后台补封面（读文件内嵌图，不联网、不弹窗）
    unawaited(_prefetchCovers(list));
  }

  Future<void> _openScanDialog() async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ScanMusicDialog(
        names: _scanNames,
        done: _scanDone,
        start: _scanStart,
        onClose: () => Navigator.of(context, rootNavigator: true).pop(),
      ),
    );
    _scanOpen = false;
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  // ---------------- 封面（本地文件内嵌图） ----------------

  /// 取封面：先让原生探测文件标签 + 内嵌封面，仍没有才联网搜索
  /// （网易云优先 / iTunes 兜底）。本地图存 `file://`，联网图直接是 http 地址。
  Future<void> _ensureCover(LocalSong s) async {
    if (_covers.containsKey(s.id)) return;
    if (_metaTried.contains(s.id)) return;
    if (!_coverPending.add(s.id)) return;
    try {
      // 目录兜底扫描的歌没有时长/标签，这一次探测顺带补齐
      final probed = await _svc.probeSong(s);
      if (!mounted) return;
      if (probed != null) setState(() {});
      final cur = probed ?? s;
      String? url = cur.coverUrl;
      // 记录里的封面文件可能已被系统清缓存删掉：不存在就当没有，重新抽
      if (url != null && !url.startsWith('http')) {
        final p = url.replaceFirst('file://', '');
        if (!File(p).existsSync()) url = null;
      }
      if (url == null) {
        // 专辑图 / 内嵌图：原生侧再试一次（vivo 上这两条路命中情况不一样）
        final path = await _svc.coverFor(cur);
        if (path != null && path.isNotEmpty) url = 'file://$path';
      }
      if (url == null && cur.title.trim().isNotEmpty) {
        url = await CloudDriveService.instance.coverForLocal(
          cur.title,
          cur.artist,
        );
      }
      if (!mounted) return;
      if (url != null && url.isNotEmpty) {
        setState(() => _covers[s.id] = url!);
      } else {
        _metaTried.add(s.id);
      }
    } finally {
      _coverPending.remove(s.id);
    }
  }

  /// 只预取前 40 首（首屏能看到的），其余滚动到哪补到哪。
  Future<void> _prefetchCovers(List<LocalSong> list) async {
    final todo = list
        .where((s) => s.coverUrl == null || s.durationMs <= 0)
        .take(40)
        .toList();
    for (var i = 0; i < todo.length; i += 4) {
      if (!mounted) break;
      await Future.wait(todo.skip(i).take(4).map(_ensureCover));
    }
  }

  // ---------------- 音质（Hi-Res 需要读文件头的采样率/位深） ----------------

  final Set<String> _qualityTried = <String>{};

  /// 无损文件的封面往往来自专辑图，不会触发探测；这里单独补一次，
  /// 读到 24bit / 96kHz 才能把 SQ 升级成 Hi-Res。
  Future<void> _ensureQuality(LocalSong s) async {
    if (!MusicQuality.needsStreamInfo(s.ext) || s.sampleRate > 0) return;
    if (!_qualityTried.add(s.id)) return;
    final p = await _svc.probeSong(s);
    if (p != null && mounted) setState(() {});
  }

  // ---------------- 排序 / 过滤 ----------------

  List<LocalSong> get _filtered {
    final q = _query.trim().toLowerCase();
    final list = q.isEmpty
        ? List<LocalSong>.from(_svc.songs)
        : _svc.songs
              .where(
                (s) =>
                    s.title.toLowerCase().contains(q) ||
                    s.artist.toLowerCase().contains(q) ||
                    s.album.toLowerCase().contains(q) ||
                    s.fileName.toLowerCase().contains(q),
              )
              .toList();
    list.sort(_compare);
    return list;
  }

  int _compare(LocalSong a, LocalSong b) {
    switch (_sort) {
      case _LocalSort.name:
        return a.title.toLowerCase().compareTo(b.title.toLowerCase());
      case _LocalSort.artist:
        final c = a.artist.toLowerCase().compareTo(b.artist.toLowerCase());
        return c != 0
            ? c
            : a.title.toLowerCase().compareTo(b.title.toLowerCase());
      case _LocalSort.addedAsc:
        return a.addedAt.compareTo(b.addedAt);
      case _LocalSort.addedDesc:
        return b.addedAt.compareTo(a.addedAt);
      case _LocalSort.modifiedAsc:
        return a.modifiedAt.compareTo(b.modifiedAt);
      case _LocalSort.modifiedDesc:
        return b.modifiedAt.compareTo(a.modifiedAt);
      case _LocalSort.durationAsc:
        return a.durationMs.compareTo(b.durationMs);
      case _LocalSort.durationDesc:
        return b.durationMs.compareTo(a.durationMs);
      case _LocalSort.playAsc:
        return _svc.playCountOf(a.id).compareTo(_svc.playCountOf(b.id));
      case _LocalSort.playDesc:
        return _svc.playCountOf(b.id).compareTo(_svc.playCountOf(a.id));
    }
  }

  // ---------------- 播放 ----------------

  MusicTrack _trackOf(LocalSong s) {
    final t = _svc.toTrack(s);
    final cover = _covers[s.id];
    return cover == null ? t : t.copyWith(cover: cover);
  }

  Future<void> _play(List<LocalSong> list, int index) async {
    if (list.isEmpty) return;
    if (_selecting) {
      _toggleSelect(list[index].id);
      return;
    }
    // 先把封面取到，播放页进去就有图
    await _ensureCover(list[index]);
    if (!mounted) return;
    final tracks = list.map(_trackOf).toList();
    final player = context.read<PlayerService>();
    await player.playTrack(tracks[index], queue: tracks);
    if (!mounted) return;
    Navigator.of(context).push(playerRoute<void>());
  }

  void _playAll({bool shuffle = false}) {
    final list = List<LocalSong>.from(_filtered);
    if (list.isEmpty) return;
    if (shuffle) list.shuffle();
    _play(list, 0);
  }

  // ---------------- 定位当前播放 ----------------

  /// 定位当前正在播放的本地歌曲：切到「歌曲」tab、清掉搜索，
  /// 滚动并高亮目标行。当前没播本地歌时给出提示。
  Future<void> _locateCurrent() async {
    final cur = context.read<PlayerService>().current;
    if (cur == null || cur.source != 'local') {
      _toast('当前没有播放本地歌曲');
      return;
    }
    // 切回「歌曲」tab、清空搜索，保证目标一定在列表里
    if (_tab != 0 || _query.isNotEmpty) {
      _searchCtrl.clear();
      setState(() {
        _tab = 0;
        _query = '';
      });
    }
    // 等一帧：setState 触发的重建 + 布局完成后，_scroll 的边界才准确
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final list = _filtered;
    final idx = list.indexWhere((s) => s.id == cur.id);
    if (idx < 0) {
      _toast('当前歌曲不在本地列表中');
      return;
    }
    setState(() => _highlightId = cur.id);
    // 先按估算偏移把目标滚进视口，让它被构建（这样 ensureVisible 才有 context）。
    // 不手动 clamp：animateTo 会按真实边界自动收口。
    final headerH = _headerKey.currentContext?.size?.height ?? 200.0;
    const itemH = 66.0; // 行高（含上下 padding）的估计值
    final target = headerH + idx * itemH;
    await _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeInOut,
    );
    // 此刻目标项已在视口内：精确对齐到偏上位置
    final ctx = _tileKeys[cur.id]?.currentContext;
    if (ctx != null && ctx.mounted) {
      await Scrollable.ensureVisible(
        ctx,
        alignment: 0.25,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeInOut,
      );
    }
    // 高亮 1.6s 后消失
    Future<void>.delayed(const Duration(milliseconds: 1600), () {
      if (mounted && _highlightId == cur.id) {
        setState(() => _highlightId = '');
      }
    });
  }

  // ---------------- 选择 / 歌单 ----------------

  void _toggleSelect(String id, {bool enter = false}) {
    setState(() {
      if (enter) {
        _selected.add(id);
      } else if (_selected.contains(id)) {
        _selected.remove(id);
      } else {
        _selected.add(id);
      }
    });
  }

  void _clearSelect() => setState(() => _selected.clear());

  /// 长按多选后删除：确认一次，再逐首删文件（含同名歌词）并刷新列表。
  Future<void> _deleteSelected() => _confirmDelete(_selectedSongs);

  Future<void> _confirmDelete(List<LocalSong> songs) async {
    if (songs.isEmpty) return;
    final colors = MiuixTheme.of(context).colors;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          '删除 ${songs.length} 首歌曲？',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: colors.onSurface,
          ),
        ),
        content: Text(
          '文件会从设备中移除，删除后无法恢复。',
          style: TextStyle(fontSize: 13, color: colors.onSurfaceVariantSummary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(
              '取消',
              style: TextStyle(color: colors.onSurfaceVariantSummary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除', style: TextStyle(color: Color(0xFFE5484D))),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final n = await _svc.deleteSongs(songs);
    if (!mounted) return;
    setState(_selected.clear);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(n == 0 ? '删除失败，请检查文件权限' : '已删除 $n 首歌曲'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// 长按歌曲 → 底部操作面板（截图样式）
  void _showActions(LocalSong song, String? cover) {
    final player = context.read<PlayerService>();
    showSongActions(
      context,
      song: song,
      cover: cover,
      onAddToSheet: () => _addToSheet(<MusicTrack>[_trackOf(song)]),
      onPlayNext: () {
        unawaited(player.playNext(_trackOf(song)));
        _toast('已添加到下一首播放');
      },
      onArtist: () => _openGroup('艺术家：${song.artist}', byArtist: song.artist),
      onAlbum: () => _openGroup('专辑：${song.album}', byAlbum: song.album),
      onSelect: () => _toggleSelect(song.id, enter: true),
      onDelete: () => _confirmDelete(<LocalSong>[song]),
    );
  }

  /// 打开某个歌手 / 专辑下的本地歌曲
  void _openGroup(String title, {String byArtist = '', String byAlbum = ''}) {
    final list = _svc.songs
        .where(
          (s) =>
              (byArtist.isEmpty || s.artist == byArtist) &&
              (byAlbum.isEmpty || s.album == byAlbum),
        )
        .toList();
    if (list.isEmpty) return;
    Navigator.of(
      context,
    ).push(appleRoute<void>(_GroupSongsPage(title: title, songs: list)));
  }

  List<LocalSong> get _selectedSongs =>
      _svc.songs.where((s) => _selected.contains(s.id)).toList();

  Future<void> _addToSheet(List<MusicTrack> tracks) async {
    if (tracks.isEmpty) return;
    final library = context.read<LibraryStore>();
    final sheets = library.sheets;
    if (sheets.isEmpty) {
      _toast('还没有歌单，先去「我的音乐库」新建一个');
      return;
    }
    final picked = await showModalBottomSheet<MusicSheet>(
      context: context,
      backgroundColor: settingsPageBackground(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) {
        final colors = MiuixTheme.of(ctx).colors;
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 18, 22, 6),
                child: Text(
                  '添加到歌单',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: colors.onSurface,
                  ),
                ),
              ),
              for (final sheet in sheets)
                ListTile(
                  leading: TrackCover(url: sheet.cover, size: 40, radius: 10),
                  title: Text(
                    sheet.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14.5, color: colors.onSurface),
                  ),
                  subtitle: Text(
                    '${sheet.tracks.length} 首',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                  onTap: () => Navigator.of(ctx).pop(sheet),
                ),
            ],
          ),
        );
      },
    );
    if (picked == null) return;
    final exists = picked.tracks.map((e) => e.uid).toSet();
    final add = tracks.where((e) => !exists.contains(e.uid)).toList();
    if (add.isEmpty) {
      _toast('这些歌已经在歌单里了');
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
    _toast('已加入「${picked.title}」 ${add.length} 首');
    _clearSelect();
  }

  void _showSongInfo(List<LocalSong> songs) {
    if (songs.isEmpty) return;
    final s = songs.first;
    final colors = MiuixTheme.of(context).colors;
    final rows = <(String, String)>[
      ('歌曲名', s.title),
      ('歌手', s.artist.isEmpty ? '未知歌手' : s.artist),
      ('专辑', s.album.isEmpty ? '未知专辑' : s.album),
      ('格式', s.ext.isEmpty ? '—' : s.ext.toUpperCase()),
      ('时长', s.durationText),
      ('大小', s.sizeText.isEmpty ? '—' : s.sizeText),
      ('播放次数', '${_svc.playCountOf(s.id)} 次'),
      ('文件夹', s.folderName),
      ('文件路径', s.path),
    ];
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: settingsPageBackground(ctx),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          songs.length > 1 ? '已选 ${songs.length} 首' : '歌曲信息',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: colors.onSurface,
          ),
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final r in rows)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 62,
                        child: Text(
                          r.$1,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: colors.onSurfaceVariantSummary,
                          ),
                        ),
                      ),
                      Expanded(
                        child: SelectableText(
                          r.$2,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            color: colors.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  // ---------------- 界面 ----------------

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    // 只取「当前歌曲」对象：播放进度每秒 notify 时对象引用没变，
    // select 不会重建整个本地音乐页（以前 watch 全量 PlayerService，
    // 播放中滑动列表每秒整页重排一次，就是掉帧的来源）。
    final playing = context.select<PlayerService, MusicTrack?>(
      (p) => p.current,
    );
    final library = context.read<LibraryStore>();
    // 同上：不再 watch 整个音乐库。只有「歌单 / 收藏的条数或首项」变了
    // 才需要重排这一页，否则播放、收藏落盘都会把整页重建一次。
    context.select<LibraryStore, String>((l) {
      final s = l.sheets;
      final f = l.favorites;
      return '${s.length}|${f.length}|'
          '${s.isEmpty ? '' : s.first.id}|${f.isEmpty ? '' : f.first.uid}';
    });
    final canLocate = playing?.source == 'local';
    final size = MediaQuery.sizeOf(context);
    final fabTop = (_fabY * size.height).clamp(
      MediaQuery.paddingOf(context).top + 60,
      size.height - 200,
    );
    // 封面主色 → 背景渐变（换歌时自动过渡）
    _syncBgColor(playing);
    return PopScope(
      // 系统返回键：先退出多选 → 再回到「歌曲」→ 最后才离开页面
      canPop: _tab == 0 && !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selecting) {
          _clearSelect();
          return;
        }
        if (_tab != 0) setState(() => _tab = 0);
      },
      child: Stack(
        children: [
          Positioned.fill(child: _background()),
          RefreshIndicator(
            onRefresh: () => _load(force: true),
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScrollNotification,
              child: CustomScrollView(
                controller: _scroll,
                // 预构建 1200：本地库动辄上千首，上下快滑时默认范围会
                // 「滑到才建行」，一帧里既建行又解码内嵌封面，手感一顿一顿。
                // 行高固定、cell 很轻，放宽后内存代价可控。
                cacheExtent: 500,
                physics: const AlwaysScrollableScrollPhysics(
                  parent: ClampingScrollPhysics(),
                ),
                slivers: [
                  SliverToBoxAdapter(child: _header(colors, playing)),
                  if (_selecting) SliverToBoxAdapter(child: _selectBar(colors)),
                  if (_loading)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (_tab == 4)
                    ..._sheetBody(colors, library)
                  else if (_filtered.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: _empty(colors),
                    )
                  else
                    ..._body(playing),
                  const SliverToBoxAdapter(child: SizedBox(height: 162)),
                ],
              ),
            ),
          ),
          // 悬浮定位按钮：可上下拖动，位置记住
          if (canLocate && !_selecting)
            Positioned(right: 14, top: fabTop, child: _locateFab(colors, size)),
        ],
      ),
    );
  }

  /// 顶部返回 / 系统返回共用：先退多选、再回到「歌曲」，最后才 pop。
  void _goBack() {
    if (_selecting) {
      _clearSelect();
      return;
    }
    if (_tab != 0) {
      setState(() => _tab = 0);
      return;
    }
    Navigator.of(context).maybePop();
  }

  /// 页面背景：默认底色；有封面主色时从上往下铺一层渐隐色
  Widget _background() {
    final base = settingsPageBackground(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tint = _bgColor;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 700),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: tint == null
              ? <Color>[base, base]
              : <Color>[
                  Color.alphaBlend(
                    tint.withValues(alpha: dark ? 0.62 : 0.34),
                    base,
                  ),
                  Color.alphaBlend(
                    tint.withValues(alpha: dark ? 0.26 : 0.13),
                    base,
                  ),
                  base,
                ],
          stops: tint == null ? null : const <double>[0.0, 0.42, 1.0],
        ),
      ),
    );
  }

  /// 悬浮「定位当前播放」按钮（白色圆形准星，可上下拖动）
  Widget _locateFab(MiuixColors colors, Size size) {
    return GestureDetector(
      onTap: _locateCurrent,
      onVerticalDragStart: (_) {},
      onVerticalDragUpdate: (d) {
        setState(() {
          _fabY = (_fabY + d.delta.dy / size.height).clamp(0.10, 0.86);
        });
      },
      onVerticalDragEnd: (_) {
        unawaited(_saveFabY(_fabY));
      },
      child: Container(
        width: 52,
        height: 52,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF3A3A3C)
              : Colors.white,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.16),
              blurRadius: 12,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Icon(
          Icons.gps_fixed_rounded,
          size: 26,
          color: colors.onSurface.withValues(alpha: 0.72),
        ),
      ),
    );
  }

  Widget _header(MiuixColors colors, MusicTrack? playing) {
    return Padding(
      key: _headerKey,
      padding: EdgeInsets.fromLTRB(
        20,
        MediaQuery.paddingOf(context).top + 14,
        20,
        6,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // 返回上一页：在歌手 / 专辑 / 文件夹 / 歌单里先回到「歌曲」，
              // 独立打开（从设置、首页跳进来）时直接退出本页。
              if (Navigator.of(context).canPop() || _tab != 0) ...[
                _roundButton(
                  icon: Icons.arrow_back_ios_new_rounded,
                  onTap: _goBack,
                ),
                const SizedBox(width: 10),
              ],
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '本地音乐',
                    style: TextStyle(
                      fontSize: MediaQuery.sizeOf(context).width > 700
                          ? 32
                          : 24,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.7,
                      color: colors.onSurface,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    'LOCAL MUSIC',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 2.6,
                      color: colors.onSurfaceVariantSummary.withValues(
                        alpha: 0.85,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: colors.onSurface.withValues(alpha: 0.07),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  '${_svc.songs.length} 首',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: colors.onSurface,
                  ),
                ),
              ),
              const Spacer(),
              // 大屏批量管理入口：点一下选中列表第一首进入多选，
              // 之后每点一行就加一首，底部有全选 / 加入歌单 / 歌曲信息。
              if (_filtered.isNotEmpty && !_selecting) ...[
                _roundButton(
                  icon: Icons.checklist_rounded,
                  onTap: () => _toggleSelect(_filtered.first.id, enter: true),
                ),
                const SizedBox(width: 8),
              ],
              _roundButton(icon: Icons.sort_rounded, onTap: _showSortSheet),
              const SizedBox(width: 8),
              _roundButton(
                icon: Icons.refresh_rounded,
                onTap: _loading
                    ? null
                    : () => _load(force: true, showScan: true),
              ),
              const SizedBox(width: 8),
              _roundButton(
                icon: Icons.shuffle_rounded,
                onTap: _filtered.isEmpty ? null : () => _playAll(shuffle: true),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            height: 42,
            decoration: BoxDecoration(
              color: colors.onSurface.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(21),
            ),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _query = v),
              textInputAction: TextInputAction.search,
              style: TextStyle(fontSize: 14, color: colors.onSurface),
              decoration: InputDecoration(
                hintText: '搜索歌名 / 歌手 / 专辑',
                hintStyle: TextStyle(
                  fontSize: 13.5,
                  color: colors.onSurfaceVariantSummary,
                ),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  size: 19,
                  color: colors.onSurfaceVariantSummary,
                ),
                border: InputBorder.none,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                suffixIcon: _query.isEmpty
                    ? null
                    : GestureDetector(
                        onTap: () {
                          _searchCtrl.clear();
                          setState(() => _query = '');
                        },
                        child: Icon(
                          Icons.close_rounded,
                          size: 17,
                          color: colors.onSurfaceVariantSummary,
                        ),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 32,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.zero,
              itemCount: _tabs.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) => _chip(_tabs[i], i == _tab, () {
                setState(() => _tab = i);
              }),
            ),
          ),
        ],
      ),
    );
  }

  /// 选择模式操作条：全选 / 取消 / 添加到歌单 / 歌曲信息
  Widget _selectBar(MiuixColors colors) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
        decoration: BoxDecoration(
          color: colors.onSurface.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Text(
              '已选 ${_selected.length} 首',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: colors.onSurface,
              ),
            ),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: () {
                final all = _filtered.map((e) => e.id).toSet();
                setState(() {
                  if (_selected.length == all.length) {
                    _selected.clear();
                  } else {
                    _selected
                      ..clear()
                      ..addAll(all);
                  }
                });
              },
              child: Text(
                '全选',
                style: TextStyle(
                  fontSize: 12.5,
                  color: colors.onSurfaceVariantSummary,
                ),
              ),
            ),
            const Spacer(),
            GestureDetector(
              onTap: () => _showSongInfo(_selectedSongs),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: colors.onSurface.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '歌曲信息',
                  style: TextStyle(fontSize: 12, color: colors.onSurface),
                ),
              ),
            ),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: _deleteSelected,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFE5484D).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: const Color(0xFFE5484D).withValues(alpha: 0.28),
                  ),
                ),
                child: const Text(
                  '删除',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFFE5484D),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: () => _addToSheet(_selectedSongs.map(_trackOf).toList()),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: colors.primary,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text(
                  '添加到歌单',
                  style: TextStyle(fontSize: 12, color: Colors.white),
                ),
              ),
            ),
            IconButton(
              onPressed: _clearSelect,
              icon: Icon(
                Icons.close_rounded,
                size: 18,
                color: colors.onSurfaceVariantSummary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showSortSheet() {
    final colors = MiuixTheme.of(context).colors;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(
          color: Color(0xFFEDEDED),
          borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        ),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 18),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                '媒体排序',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF3A3A3C),
                ),
              ),
              const SizedBox(height: 18),
              LayoutBuilder(
                builder: (_, c) {
                  final w = (c.maxWidth - 10) / 2;
                  return Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      for (final s in _LocalSort.values)
                        SizedBox(
                          width: w,
                          height: 54,
                          child: GestureDetector(
                            onTap: () {
                              setState(() => _sort = s);
                              Navigator.of(ctx).pop();
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 150),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: s == _sort
                                    ? colors.primary
                                    : Colors.white,
                                borderRadius: BorderRadius.circular(18),
                              ),
                              child: Text(
                                s.label,
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: s == _sort
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: s == _sort
                                      ? Colors.white
                                      : const Color(0xFF3A3A3C),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _roundButton({required IconData icon, VoidCallback? onTap}) {
    final colors = MiuixTheme.of(context).colors;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: colors.onSurface.withValues(alpha: 0.05),
          shape: BoxShape.circle,
        ),
        child: Icon(
          icon,
          size: 19,
          color: onTap == null
              ? colors.onSurfaceVariantSummary
              : colors.onSurface,
        ),
      ),
    );
  }

  Widget _chip(String text, bool selected, VoidCallback onTap) {
    final colors = MiuixTheme.of(context).colors;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? colors.onSurface.withValues(alpha: 0.10)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected
                ? colors.onSurface.withValues(alpha: 0.16)
                : colors.onSurface.withValues(alpha: 0.06),
          ),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected
                ? colors.onSurface
                : colors.onSurface.withValues(alpha: 0.55),
          ),
        ),
      ),
    );
  }

  Widget _empty(MiuixColors colors) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.library_music_outlined,
            size: 52,
            color: colors.onSurfaceVariantSummary.withValues(alpha: 0.4),
          ),
          const SizedBox(height: 14),
          Text(
            _error.isEmpty ? '设备里还没有音乐' : _error,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              height: 1.5,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton.icon(
                onPressed: () => _load(force: true),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重新扫描'),
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: () => Navigator.of(
                  context,
                ).push(appleRoute<void>(const ScanSettingsPage())),
                icon: const Icon(Icons.folder_open_rounded, size: 18),
                label: const Text('扫描设置'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 歌曲 / 歌手 / 专辑 / 文件夹
  List<Widget> _body(MusicTrack? playing) {
    if (_tab == 0) {
      final list = _filtered;
      return [
        SliverList.builder(
          itemCount: list.length,
          itemBuilder: (_, i) =>
              _songTile(list[i], playing, onTap: () => _play(list, i)),
        ),
      ];
    }
    final groups = _grouped();
    return [
      SliverList.builder(
        itemCount: groups.length,
        itemBuilder: (_, i) {
          final entry = groups.entries.elementAt(i);
          return _groupTile(entry.key, entry.value);
        },
      ),
    ];
  }

  /// 歌单列表（复用「我的音乐库」里的歌单数据）
  List<Widget> _sheetBody(MiuixColors colors, LibraryStore library) {
    final sheets = library.sheets;
    if (sheets.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.queue_music_rounded,
                  size: 50,
                  color: colors.onSurfaceVariantSummary.withValues(alpha: 0.4),
                ),
                const SizedBox(height: 12),
                Text(
                  '还没有歌单\n去「我的音乐库」新建一个',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.5,
                    color: colors.onSurfaceVariantSummary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ];
    }
    return [
      SliverList.builder(
        itemCount: sheets.length,
        itemBuilder: (_, i) {
          final sheet = sheets[i];
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
            child: MiuixCard(
              onPressed: () => Navigator.of(
                context,
              ).push(appleRoute<void>(SheetPage(sheet: sheet))),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 9, 12, 9),
                child: Row(
                  children: [
                    TrackCover(url: sheet.cover, size: 46, radius: 12),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            sheet.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                              color: colors.onSurface,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${sheet.tracks.length} 首',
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
                      color: colors.onSurfaceVariantActions.withValues(
                        alpha: 0.7,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ];
  }

  Map<String, List<LocalSong>> _grouped() {
    final map = <String, List<LocalSong>>{};
    for (final s in _filtered) {
      final key = switch (_tab) {
        1 => s.artist.isEmpty ? '未知歌手' : s.artist,
        2 => s.album.isEmpty ? '未知专辑' : s.album,
        _ => s.folderName,
      };
      map.putIfAbsent(key, () => <LocalSong>[]).add(s);
    }
    final entries = map.entries.toList()
      ..sort((a, b) => b.value.length.compareTo(a.value.length));
    return Map<String, List<LocalSong>>.fromEntries(entries);
  }

  Widget _songTile(
    LocalSong song,
    MusicTrack? playing, {
    required VoidCallback onTap,
  }) {
    final colors = MiuixTheme.of(context).colors;
    final active = playing?.source == 'local' && playing?.id == song.id;
    final picked = _selected.contains(song.id);
    final hl = song.id == _highlightId;
    final cover = _covers[song.id] ?? song.coverUrl;
    // 滚动到哪补到哪：探测标签/时长/内嵌封面，探测不到再联网。
    // 滑动中不做（见 _onScrollNotification）：一屏十几首同时读文件会掉帧。
    if (!_scrolling &&
        (cover == null || song.durationMs <= 0) &&
        !_metaTried.contains(song.id)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureCover(song));
    }
    // 无损文件：补一次采样率/位深，判断是不是 Hi-Res
    if (!_scrolling &&
        MusicQuality.needsStreamInfo(song.ext) &&
        song.sampleRate <= 0 &&
        !_qualityTried.contains(song.id)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureQuality(song));
    }
    return Padding(
      key: _tileKeys.putIfAbsent(song.id, GlobalKey.new),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      child: MiuixCard(
        onPressed: onTap,
        onLongPress: () =>
            _selecting ? _toggleSelect(song.id) : _showActions(song, cover),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: picked
                ? Border.all(color: colors.primary, width: 1.4)
                : null,
            color: hl ? colors.primary.withValues(alpha: 0.10) : null,
          ),
          padding: const EdgeInsets.fromLTRB(10, 9, 12, 9),
          child: Row(
            children: [
              if (_selecting)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Icon(
                    picked
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 20,
                    color: picked
                        ? colors.primary
                        : colors.onSurfaceVariantSummary.withValues(alpha: 0.6),
                  ),
                ),
              TrackCover(url: cover, size: 46, radius: 12, shadow: true),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            song.displayTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: active
                                  ? FontWeight.w700
                                  : FontWeight.w600,
                              color: colors.onSurface,
                            ),
                          ),
                        ),
                        if (active) ...[
                          const SizedBox(width: 5),
                          Icon(
                            Icons.graphic_eq_rounded,
                            size: 14,
                            color: colors.onSurface.withValues(alpha: 0.5),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    // 音质标签移到歌名下方、歌手前面：
                    // 歌名不再被标签挤窄，长标题能多显示几个字。
                    Row(
                      children: [
                        if (song.quality.visible) ...[
                          QualityBadge(quality: song.quality, leading: true),
                          const SizedBox(width: 6),
                        ],
                        Flexible(
                          child: Text(
                            <String>[
                              if (song.artist.isNotEmpty) song.artist,
                              if (song.album.isNotEmpty) song.album,
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: colors.onSurfaceVariantSummary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              // 时长未知时整块不显示（原来是 --:--，看着像加载失败）
              if (song.durationMs > 0) ...[
                const SizedBox(width: 8),
                Text(
                  song.durationText,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: colors.onSurfaceVariantSummary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 长按文件夹 → 排除。排除后这个文件夹不再参与扫描，里面的歌也从
  /// 本地列表消失；想恢复去「扫描设置 → 已排除的文件夹」。
  Future<void> _excludeFolder(String name, List<LocalSong> songs) async {
    final dir = songs.isEmpty ? '' : songs.first.folder;
    if (!dir.startsWith('/')) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('这个文件夹没有可排除的本地路径')));
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('排除「$name」？'),
        content: Text(
          '排除后这个文件夹不再参与扫描，里面的 ${songs.length} 首歌会从本地音乐里移除。\n'
          '以后想恢复，可在「扫描设置 → 已排除的文件夹」里点回来。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('排除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final removed = await _svc.excludeFolder(dir);
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('已排除「$name」，移除 $removed 首歌')));
    await _load(force: true);
  }

  Widget _groupTile(String name, List<LocalSong> songs) {
    final colors = MiuixTheme.of(context).colors;
    final art = _covers[songs.first.id] ?? songs.first.coverUrl;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      child: MiuixCard(
        onPressed: () => Navigator.of(
          context,
        ).push(appleRoute<void>(_GroupSongsPage(title: name, songs: songs))),
        // 文件夹 tab：长按可把整个文件夹从扫描范围里排除
        onLongPress: _tab == 3 ? () => _excludeFolder(name, songs) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 9, 12, 9),
          child: Row(
            children: [
              TrackCover(url: art, size: 46, radius: 12),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: colors.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${songs.length} 首',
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
                color: colors.onSurfaceVariantActions.withValues(alpha: 0.7),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 某个歌手 / 专辑 / 文件夹下的歌曲列表。
class _GroupSongsPage extends StatefulWidget {
  const _GroupSongsPage({required this.title, required this.songs});

  final String title;
  final List<LocalSong> songs;

  @override
  State<_GroupSongsPage> createState() => _GroupSongsPageState();
}

class _GroupSongsPageState extends State<_GroupSongsPage> {
  final Map<String, String> _covers = <String, String>{};
  final Map<String, LocalSong> _probed = <String, LocalSong>{};
  final Set<String> _pending = <String>{};
  final Set<String> _tried = <String>{};
  final Set<String> _qualityTried = <String>{};

  @override
  void initState() {
    super.initState();
    // 首屏可见的先补一批
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final s in widget.songs.take(30)) {
        _ensure(s);
      }
    });
  }

  Future<void> _ensure(LocalSong s) async {
    if (_covers.containsKey(s.id) || _tried.contains(s.id)) return;
    if (!_pending.add(s.id)) return;
    try {
      final probed = await LocalMusicService.instance.probeSong(s);
      if (!mounted) return;
      if (probed != null) {
        _probed[s.id] = probed;
        setState(() {});
      }
      final cur = probed ?? s;
      String? url = cur.coverUrl;
      if (url != null && !url.startsWith('http')) {
        final p = url.replaceFirst('file://', '');
        if (!File(p).existsSync()) url = null;
      }
      if (url == null) {
        final path = await LocalMusicService.instance.coverFor(cur);
        if (path != null && path.isNotEmpty) url = 'file://$path';
      }
      if (url == null && cur.title.trim().isNotEmpty) {
        url = await CloudDriveService.instance.coverForLocal(
          cur.title,
          cur.artist,
        );
      }
      if (!mounted) return;
      if (url != null && url.isNotEmpty) {
        setState(() => _covers[s.id] = url!);
      } else {
        _tried.add(s.id);
      }
    } finally {
      _pending.remove(s.id);
    }
  }

  /// 无损文件补采样率/位深，决定标 SQ 还是 Hi-Res
  Future<void> _ensureQuality(LocalSong s) async {
    if (!_qualityTried.add(s.id)) return;
    final p = await LocalMusicService.instance.probeSong(s);
    if (p != null && mounted) setState(() => _probed[s.id] = p);
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final svc = LocalMusicService.instance;
    final songs = widget.songs;
    final title = widget.title;
    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      // 顶栏跟随取色底：默认 Surface 会在最上面留一条异色带。
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(
          title,
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      body: ListView.builder(
        padding: const EdgeInsets.only(top: 8, bottom: 24),
        itemCount: songs.length,
        itemBuilder: (_, i) {
          final raw = songs[i];
          final song = _probed[raw.id] ?? raw;
          final cover = _covers[song.id] ?? song.coverUrl;
          if ((cover == null || song.durationMs <= 0) &&
              !_tried.contains(song.id)) {
            WidgetsBinding.instance.addPostFrameCallback((_) => _ensure(raw));
          }
          if (MusicQuality.needsStreamInfo(song.ext) &&
              song.sampleRate <= 0 &&
              !_qualityTried.contains(song.id)) {
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => _ensureQuality(raw),
            );
          }
          return ListTile(
            leading: TrackCover(url: cover, size: 44, radius: 11),
            // 与主列表保持一致：音质标签放在歌名下方那行，标题行只留歌名
            title: Text(
              song.displayTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14.5),
            ),
            subtitle: Row(
              children: [
                if (song.quality.visible) ...[
                  QualityBadge(quality: song.quality, compact: true, leading: true),
                  const SizedBox(width: 5),
                ],
                Flexible(
                  child: Text(
                    <String>[
                      if (song.artist.isNotEmpty) song.artist,
                      if (song.durationMs > 0) song.durationText,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                ),
              ],
            ),
            trailing: Text(
              song.sizeText,
              style: TextStyle(
                fontSize: 11,
                color: colors.onSurfaceVariantSummary,
              ),
            ),
            onTap: () async {
              await _ensure(song);
              if (!context.mounted) return;
              final tracks = songs.map((e) {
                final t = svc.toTrack(e);
                final c = _covers[e.id];
                return c == null ? t : t.copyWith(cover: c);
              }).toList();
              await context.read<PlayerService>().playTrack(
                tracks[i],
                queue: tracks,
              );
              if (!context.mounted) return;
              Navigator.of(context).push(playerRoute<void>());
            },
          );
        },
      ),
    );
  }
}
