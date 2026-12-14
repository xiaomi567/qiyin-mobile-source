import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../core/app_config.dart';
import '../../models/music_sheet.dart';
import '../../platform/app_form.dart';
import '../../plugins/plugin_manager.dart';
import '../../services/backup_service.dart';
import '../../services/license_service.dart';
import '../../services/library_store.dart';
import '../../services/library_sync_service.dart';
import '../../services/lx_sheet_io.dart';
import '../../services/rank_service.dart';
import '../../services/settings_store.dart';
import '../../services/player_service.dart';
import '../widgets/premium_gate.dart';
import '../widgets/cyshine.dart';
import '../widgets/lxmc_export.dart';
import '../widgets/song_tile.dart';
import '../widgets/track_cover.dart';
import 'daily_page.dart';
import 'cloud_drive_page.dart';
import 'cloud_music_page.dart';
import 'sheet_page.dart';
import 'player_page.dart';

/// 音乐库：「我的歌单」主页（随机歌单 + 新建/导入 + 全部歌单）+ 收藏歌曲。
class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  /// 「导入歌单」对话框里选「从 lxmc 文件导入」时的返回值。
  static const String lxmcPickValue = '__lxmc_file__';

  bool _importing = false;

  /// 上次同步在线歌单的时间（10 分钟内不重复拉，避免每次进页面都打网络）。
  static DateTime? _lastSyncAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // 1.51 设备隔离 / 按需同步：进页面不再全量同步歌单、不再拉跨设备远端。
      // 两个调用都保留但内部已短路（_syncSheets 早退 + syncNow→pull/push 早退），
      // 歌单最新进度只在点进详情页时按需加载。
      _syncSheets();
      LibrarySyncService.instance.syncNow();
    });
    // 卡密就绪后的补同步同样已在内部短路，无需移除监听。
    LicenseService.instance.addListener(_onLicense);
  }

  void _onLicense() {
    if (!mounted) return;
    if (LicenseService.instance.premium) _syncSheets();
  }

  @override
  void dispose() {
    LicenseService.instance.removeListener(_onLicense);
    super.dispose();
  }

  /// 同步进度：歌单 id -> 「正在同步… 当前 N 首 / 已同步 N 首」
  final Map<String, String> _syncNotes = <String, String>{};

  /// 1.51 按需同步：进入音乐库页不再全量同步所有在线歌单。
  ///
  /// 以前这里一进页面就把内置四源 + 插件歌单全部重新拉一遍最新曲目，
  /// 既慢又会让人误以为「打开软件在同步全部歌单」。歌单最新进度改为
  /// 按需加载——只有点进对应歌单详情页时才刷新（见 SheetPage._autoRefresh）。
  /// 复用 LibrarySyncService.deviceIsolated 总开关：true 时整个方法 no-op，
  /// initState 与卡密就绪两个调用点无需改动。
  Future<void> _syncSheets() async {
    if (LibrarySyncService.deviceIsolated) return;
    if (!mounted) return;
    // 未激活卡密：不展示、也不做「同步歌曲进度」（只能看已有歌曲）
    if (!LicenseService.instance.premium) return;
    final now = DateTime.now();
    if (_lastSyncAt != null && now.difference(_lastSyncAt!).inMinutes < 10) {
      return;
    }
    _lastSyncAt = now;
    final manager = context.read<PluginManager>();
    final library = context.read<LibraryStore>();
    final targets = List<MusicSheet>.from(
      library.sheets,
    ).where((e) => _canSync(manager, e)).toList();
    // 以前一张一张串行拉：8 张歌单里只要有两三张接口慢，整轮就要几十秒，
    // 用户盯着「正在同步…」一直转。现在 3 路并发（歌单之间互不依赖），
    // 拉完立刻写库，整轮耗时基本压到原来的 1/3。
    var cursor = 0;
    Future<void> worker() async {
      while (true) {
        final i = cursor++;
        if (i >= targets.length) return;
        if (!mounted) return;
        final sheet = targets[i];
        final localCount = sheet.tracks.length;
        // 进度只有「已拉取」才是真的：拉取是整批返回，不能假装逐首同步。
        setState(
          () => _syncNotes[sheet.id] = '正在同步… 本地 $localCount 首 · 已拉取 0 首',
        );
        try {
          final fresh = await _fetchFresh(manager, sheet).timeout(
            const Duration(seconds: 14),
          );
          if (!mounted) return;
          if (fresh == null || fresh.tracks.isEmpty) {
            _dropNote(sheet.id);
            continue;
          }
          final total = fresh.tracks.length;
          final sameTracks =
              total == localCount &&
              fresh.tracks.every((t) => sheet.tracks.any((e) => e.uid == t.uid));
          // 老数据可能没存封面，或存的是已失效的旧图：拿到新海报就写回去
          final freshCover = (fresh.cover ?? '').trim();
          final coverChanged =
              freshCover.isNotEmpty && freshCover != (sheet.cover ?? '').trim();
          if (!sameTracks || coverChanged) {
            if (!mounted) return;
            await library.addSheet(
              MusicSheet(
                id: sheet.id,
                title: fresh.title.trim().isEmpty ? sheet.title : fresh.title,
                author: fresh.author.trim().isEmpty
                    ? sheet.author
                    : fresh.author,
                cover: (fresh.cover ?? '').isEmpty ? sheet.cover : fresh.cover,
                source: sheet.source,
                tracks: fresh.tracks,
              ),
            );
          }
          _finishNote(sheet.id, total);
        } catch (_) {
          _dropNote(sheet.id);
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < 3 && i < targets.length; i++) worker(),
    ]);
    if (!mounted) return;
    // 兜底补图：同步失败 / 插件未就绪时，网易云歌单仍缺海报的，
    // 直接走官方接口取一张（与首页推荐歌单同一路径）。
    await _repairNeteaseCovers(library);
  }

  /// 同步完成的提示保留 4 秒后收起，不长期占位。
  void _finishNote(String id, int total) {
    if (!mounted) return;
    setState(() => _syncNotes[id] = '已同步 · 共 $total 首');
    Future<void>.delayed(const Duration(seconds: 4), () {
      if (mounted) _dropNote(id);
    });
  }

  void _dropNote(String id) {
    if (!mounted) return;
    if (_syncNotes.remove(id) != null) setState(() {});
  }

  /// 能否在线同步：内置四源 + 导入的 LX / MusicFree 插件来源。
  bool _canSync(PluginManager manager, MusicSheet sheet) {
    final src = sheet.source.trim();
    if (src.isEmpty || src == 'local') return false;
    if (const {'sd', 'wy', 'kg', 'tx'}.contains(src)) return true;
    if (src.startsWith('lx') || src.startsWith('mf:')) return true;
    try {
      return manager.customPlugins.any(
        (e) => e.id == src || src.startsWith('${e.id}:'),
      );
    } catch (_) {
      return false;
    }
  }

  /// 按歌单 id 重新拉一遍（自定义插件歌单走插件歌单接口，失败再退回自动识别）。
  Future<MusicSheet?> _fetchFresh(
    PluginManager manager,
    MusicSheet sheet,
  ) async {
    final id = sheet.id.trim();
    if (id.isEmpty) return null;
    var input = id;
    if (RegExp(r'^\d+$').hasMatch(id)) {
      input = switch (sheet.source) {
        'wy' => 'https://music.163.com/#/playlist?id=$id',
        'kg' => 'https://www.kugou.com/yy/special/single/$id.html',
        _ => id,
      };
    }
    try {
      final direct = await manager.importSheet(input, pluginId: sheet.source);
      if (direct.tracks.isNotEmpty) {
        // 直连兜底拿不到歌单名时（接口只给曲目），沿用本地已存的名字，
        // 避免「汽水歌单」把用户自定义的歌单名覆盖掉。
        final sameQishuiDirect =
            direct.title == '汽水歌单' && sheet.title.trim().isNotEmpty;
        return sameQishuiDirect
            ? MusicSheet(
                id: sheet.id,
                title: sheet.title,
                author: direct.author.trim().isEmpty
                    ? sheet.author
                    : direct.author,
                cover: (direct.cover ?? '').isEmpty ? sheet.cover : direct.cover,
                source: sheet.source,
                tracks: direct.tracks,
              )
            : direct;
      }
    } catch (_) {}
    if (sheet.source != 'auto') {
      try {
        final auto = await manager.importSheet(input);
        if (auto.tracks.isNotEmpty) return auto;
      } catch (_) {}
    }
    return null;
  }

  /// 给我的歌单里缺海报的网易云歌单补图，最多一次修 12 个，避免进页面打太多请求。
  Future<void> _repairNeteaseCovers(LibraryStore library) async {
    final ranks = context.read<RankService>();
    var repaired = 0;
    for (final sheet in List<MusicSheet>.from(library.sheets)) {
      if (repaired >= 12) break;
      if (sheet.source != 'wy') continue;
      if ((sheet.cover ?? '').trim().isNotEmpty) continue;
      final id =
          RegExp(r'^wy-(\d+)$').firstMatch(sheet.id)?.group(1) ??
          RegExp(r'^\d+$').firstMatch(sheet.id)?.group(0);
      if (id == null) continue;
      try {
        final cover = await ranks.fetchPlaylistCover(id);
        if (cover == null || cover.isEmpty) continue;
        if (!mounted) return;
        await library.addSheet(
          MusicSheet(
            id: sheet.id,
            title: sheet.title,
            author: sheet.author,
            cover: cover,
            source: sheet.source,
            tracks: sheet.tracks,
          ),
        );
        repaired++;
      } catch (_) {}
    }
  }

  bool _selecting = false;
  final Set<String> _selected = <String>{};

  /// 收藏歌曲的多选（长按任意一首进入）。和歌单的 [_selecting] 分开：
  /// 两块的批量操作不同（歌单是删除，收藏是取消收藏），共用一个状态
  /// 会让「在收藏里点了多选，歌单卡片也一起变成勾选框」。
  bool _favSelecting = false;
  final Set<String> _favSelected = <String>{};
  String _filter = '全部';

  @override
  Widget build(BuildContext context) {
    final library = context.read<LibraryStore>();
    // 不 watch 整个 LibraryStore：收藏 / 歌单每次落盘都会 notify，
    // 一 notify 就把整页（头部 + 全部歌单卡 + 全部收藏行）重建一遍。
    // 改成按签名订阅，只有条数 / 首项真的变了才重排。
    context.select<LibraryStore, String>((l) {
      final f = l.favorites;
      final s = l.sheets;
      return '${f.length}|${s.length}|'
          '${f.isEmpty ? '' : f.first.uid}|${s.isEmpty ? '' : s.first.id}';
    });
    // 只订阅「当前歌曲 uid / 是否加载中」这两个会真正影响 UI 的值。
    // 以前这里 watch 整个 PlayerService：播放时进度每秒 notify 一次，
    // 整页（头部 + 全部歌单卡 + 全部收藏行）跟着重建一遍，
    // 滑动时掉帧、后台也一直烧电。select 只在值真的变了才重建。
    final currentUid = context.select<PlayerService, String?>(
      (p) => p.current?.uid,
    );
    final loadingUid = context.select<PlayerService, String?>(
      (p) => p.isLoading ? p.current?.uid : null,
    );
    final colors = MiuixTheme.of(context).colors;
    final favorites = library.favorites;

    final allSheets = library.sheets;
    final sheets = _filter == '全部'
        ? allSheets
        : allSheets
              .where((e) => AppConfig.sourceName(e.source) == _filter)
              .toList();
    final random = allSheets.isEmpty
        ? null
        : allSheets[DateTime.now().day % allSheets.length];

    final phone = DeviceForm.current == AppForm.phone;

    final content = ListView(
      // 歌单卡 + 全部收藏一次性构建，滚动时只在缓存区里取样；
      // 1400 的预构建量能把「滑到边界才建下一屏」的停顿吃掉，
      // 也让「往下滑两屏再滑回来」时不必重建卡片、不必重新解码封面。
      cacheExtent: 500,
      padding: EdgeInsets.only(
        // viewPadding 不随系统栏收起变化，滑动时列表不会整体位移跳动。
        top: MediaQuery.viewPaddingOf(context).top,
        bottom: 180,
      ),
      children: [
        // ---------------- 头部 ----------------
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 14, 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'YOUR PLAYLISTS',
                      style: TextStyle(
                        fontSize: 11,
                        letterSpacing: 1.6,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF9AA0A6),
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      '我的音乐库',
                      style: TextStyle(
                        fontSize: 32,
                        height: 1.08,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.6,
                      ),
                    ),
                  ],
                ),
              ),
              GestureDetector(
                onTap: _openSearch,
                child: Container(
                  width: 38,
                  height: 38,
                  margin: const EdgeInsets.only(right: 8),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: colors.surfaceContainer,
                  ),
                  child: Icon(
                    Icons.search_rounded,
                    color: colors.onSurface,
                    size: 20,
                  ),
                ),
              ),
              _HeaderChip(
                icon: _selecting
                    ? Icons.check_circle_rounded
                    : Icons.checklist_rounded,
                label: '多选',
                active: _selecting,
                onTap: () => setState(() {
                  _selecting = !_selecting;
                  if (!_selecting) _selected.clear();
                }),
              ),
              const SizedBox(width: 8),
              _HeaderChip(
                icon: Icons.tune_rounded,
                label: _filter,
                onTap: _cycleFilter,
              ),
            ],
          ),
        ),

        // ---------------- 随机歌单 ----------------
        if (random != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
            child: CsCard(
              radius: Cs.rBig,
              padding: const EdgeInsets.fromLTRB(18, 16, 14, 16),
              onTap: () => _openSheet(random),
              child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'RANDOM · 随机歌单',
                            style: TextStyle(
                              color: colors.onSurfaceVariantSummary,
                              fontSize: 10.5,
                              letterSpacing: 1.4,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            random.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.onSurface,
                              fontSize: 19,
                              height: 1.25,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '${random.count} 首 · ${AppConfig.sourceName(random.source)}',
                            style: TextStyle(
                              color: colors.onSurfaceVariantSummary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Stack(
                      alignment: Alignment.center,
                      children: [
                        TrackCover(
                          url: _posterOf(random),
                          size: 96,
                          radius: 18,
                        ),
                        GestureDetector(
                          onTap: () => _playSheet(random),
                          child: Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.45),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 24,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
            ),
          ),

        // ---------------- 歌单海报栏（可横滑） ----------------
        if (allSheets.isNotEmpty)
          SizedBox(
            height: 148,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
              itemCount: allSheets.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (context, index) {
                final item = allSheets[index];
                return GestureDetector(
                  onTap: () => _openSheet(item),
                  child: SizedBox(
                    width: 104,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Stack(
                          alignment: Alignment.center,
                          children: [
                            TrackCover(
                              url: _posterOf(item),
                              size: 104,
                              radius: 20,
                            ),
                            Container(
                              width: 30,
                              height: 30,
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.38),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.play_arrow_rounded,
                                size: 18,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 7),
                        Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.onSurface,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${item.count} 首 · ${AppConfig.sourceName(item.source)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.onSurfaceVariantSummary,
                            fontSize: 10.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),

        // ---------------- 操作按钮（四个入口同一行） ----------------
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: ListenableBuilder(
            listenable: LicenseService.instance,
            builder: (context, _) => Row(
            children: [
              Expanded(
                child: _ActionButton(
                  icon: Icons.add_rounded,
                  label: '新建歌单',
                  onTap: _createSheet,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _ActionButton(
                  icon: _importing
                      ? Icons.hourglass_top_rounded
                      : Icons.playlist_add_rounded,
                  label: _importing ? '导入中' : '导入歌单',
                  onTap: _importing ? null : _importSheet,
                ),
              ),
              if (LicenseService.instance.premium) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: _ActionButton(
                    icon: Icons.cloud_outlined,
                    label: '网盘歌单',
                    onTap: () async {
                      if (!await ensurePremium(context, '网盘歌单')) return;
                      if (!context.mounted) return;
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const CloudDrivePage(),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _ActionButton(
                    icon: Icons.cloud_download_outlined,
                    label: '云盘歌单',
                    onTap: () async {
                      if (!await ensurePremium(context, '云盘歌单')) return;
                      if (!context.mounted) return;
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const CloudMusicPage(),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
            ),
          ),
        ),

        // ---------------- 全部歌单 ----------------
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 26, 20, 10),
          child: Row(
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
                '全部歌单',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${sheets.length}',
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary,
                  fontSize: 13,
                ),
              ),
              const Spacer(),
              if (_selecting && _selected.isNotEmpty)
                TextButton(
                  onPressed: _deleteSelected,
                  child: Text(
                    '删除选中 (${_selected.length})',
                    style: TextStyle(color: colors.error, fontSize: 12.5),
                  ),
                ),
              // 「全部歌单」右侧的三个点：整包导出成洛雪歌单集
              GestureDetector(
                onTap: sheets.isEmpty ? null : _allSheetsMenu,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.only(left: 8, top: 4, bottom: 4),
                  child: Icon(
                    Icons.more_horiz_rounded,
                    size: 22,
                    color: sheets.isEmpty
                        ? colors.onSurfaceVariantSummary.withValues(alpha: 0.4)
                        : colors.onSurfaceVariantSummary,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (sheets.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '还没有歌单',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '点「新建歌单」或「导入歌单」，也可以直接打开每日推荐',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary.withValues(
                      alpha: 0.8,
                    ),
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 10),
                GestureDetector(
                  onTap: () =>
                      Navigator.of(context).push(appleRoute(const DailyPage())),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.auto_awesome_rounded,
                        size: 15,
                        color: colors.primary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '打开每日推荐',
                        style: TextStyle(
                          color: colors.primary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          )
        else
          for (final sheet in sheets)
            _SheetRow(
              sheet: sheet,
              syncNote: _syncNotes[sheet.id],
              selected: _selected.contains(sheet.id),
              selecting: _selecting,
              onTap: () {
                if (_selecting) {
                  setState(() {
                    if (!_selected.add(sheet.id)) _selected.remove(sheet.id);
                  });
                } else {
                  _openSheet(sheet);
                }
              },
              onPlay: () => _playSheet(sheet),
              onMore: () => _sheetMenu(sheet),
            ),

        // ---------------- 收藏歌曲 ----------------
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 26, 20, 10),
          child: Row(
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
                '收藏歌曲 (${favorites.length})',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const Spacer(),
              if (_favSelecting) ...[
                TextButton(
                  onPressed: favorites.isEmpty
                      ? null
                      : () => setState(() {
                          if (_favSelected.length == favorites.length) {
                            _favSelected.clear();
                          } else {
                            _favSelected
                              ..clear()
                              ..addAll(favorites.map((e) => e.uid));
                          }
                        }),
                  child: Text(
                    _favSelected.length == favorites.length ? '取消全选' : '全选',
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 12.5,
                    ),
                  ),
                ),
                TextButton(
                  onPressed:
                      _favSelected.isEmpty ? null : () => _unfavoriteSelected(),
                  child: Text(
                    '取消收藏 (${_favSelected.length})',
                    style: TextStyle(color: colors.error, fontSize: 12.5),
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() {
                    _favSelecting = false;
                    _favSelected.clear();
                  }),
                  child: Text(
                    '完成',
                    style: TextStyle(color: colors.primary, fontSize: 12.5),
                  ),
                ),
              ] else if (favorites.isNotEmpty)
                GestureDetector(
                  onTap: () => setState(() => _favSelecting = true),
                  behavior: HitTestBehavior.opaque,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8, top: 4, bottom: 4),
                    child: Icon(
                      Icons.checklist_rounded,
                      size: 21,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (favorites.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 26),
            child: Text(
              '还没有收藏歌曲',
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 13,
              ),
            ),
          )
        else
          for (final track in favorites)
            SongTile(
              track: track,
              glass: phone,
              isCurrent: currentUid == track.uid,
              isLoading: loadingUid == track.uid,
              favorite: library.isFavorite(track),
              selectionMode: _favSelecting,
              selected: _favSelected.contains(track.uid),
              onFavorite: () => library.toggleFavorite(track),
              onLongPress: () => setState(() {
                _favSelecting = true;
                _favSelected.add(track.uid);
              }),
              onTap: () {
                if (_favSelecting) {
                  setState(() {
                    if (!_favSelected.add(track.uid)) {
                      _favSelected.remove(track.uid);
                    }
                  });
                  return;
                }
                context.read<PlayerService>().playTrack(
                  track,
                  queue: favorites,
                );
              },
            ),
      ],
    );
    if (!phone) return content;
    // 手机版：CyShine 玻璃卡片排布（渐变 + 强调色光晕背景铺底）。
    return Stack(
      fit: StackFit.expand,
      children: [
        const CsBackdrop(),
        RepaintBoundary(child: content),
      ],
    );
  }

  /// 批量取消收藏：一次去重、一次通知、一次落盘（LibraryStore 里已有批量实现，
  /// 950 首也不会触发 950 次写盘）。
  Future<void> _unfavoriteSelected() async {
    final library = context.read<LibraryStore>();
    final picked = library.favorites
        .where((e) => _favSelected.contains(e.uid))
        .toList();
    if (picked.isEmpty) {
      setState(() {
        _favSelecting = false;
        _favSelected.clear();
      });
      return;
    }
    await library.removeFavoritesBatch(picked);
    if (!mounted) return;
    setState(() {
      _favSelected.clear();
      _favSelecting = false;
    });
  }

  void _cycleFilter() {
    const filters = ['全部', '网易云音乐', '汽水音乐', '酷狗音乐', '酷我音乐'];
    setState(() {
      final index = filters.indexOf(_filter);
      _filter = filters[(index + 1) % filters.length];
    });
  }

  /// 封面渲染兜底：歌单 cover 为空时取第一首歌的封面。
  String? _posterOf(MusicSheet sheet) {
    final c = sheet.cover;
    if (c != null && c.isNotEmpty) return c;
    for (final t in sheet.tracks) {
      final tc = t.cover;
      if (tc != null && tc.isNotEmpty) return tc;
    }
    return null;
  }

  void _openSheet(MusicSheet sheet) {
    Navigator.of(context).push(appleRoute(SheetPage(sheet: sheet)));
  }

  void _playSheet(MusicSheet sheet) {
    if (sheet.tracks.isEmpty) {
      _openSheet(sheet);
      return;
    }
    context.read<PlayerService>().playTrack(
      sheet.tracks.first,
      queue: sheet.tracks,
    );
  }

  /// 搜索按钮：只在本机已导入的歌单里搜（不跳全平台搜索）。
  Future<void> _openSearch() async {
    final library = context.read<LibraryStore>();
    final colors = MiuixTheme.of(context).colors;
    final controller = TextEditingController();
    MusicSheet? picked;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: colors.surfaceContainer,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setLocal) {
          final keyword = controller.text.trim().toLowerCase();
          final results = keyword.isEmpty
              ? library.sheets
              : library.sheets
                    .where((e) => e.title.toLowerCase().contains(keyword))
                    .toList();
          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(context).viewInsets.bottom,
            ),
            child: SizedBox(
              height: 420,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                    child: TextField(
                      controller: controller,
                      autofocus: true,
                      onChanged: (_) => setLocal(() {}),
                      decoration: InputDecoration(
                        hintText: '在我的音乐库里搜索',
                        prefixIcon: const Icon(Icons.search_rounded),
                        filled: true,
                        fillColor: colors.surfaceContainerHighest,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: results.isEmpty
                        ? Center(
                            child: Text(
                              '没有匹配的歌单',
                              style: TextStyle(
                                color: colors.onSurfaceVariantSummary,
                                fontSize: 13,
                              ),
                            ),
                          )
                        : ListView.builder(
                            itemCount: results.length,
                            itemBuilder: (context, index) {
                              final sheet = results[index];
                              return ListTile(
                                leading: TrackCover(
                                  url: sheet.cover,
                                  size: 44,
                                  radius: 10,
                                ),
                                title: Text(
                                  sheet.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${sheet.count} 首 · ${AppConfig.sourceName(sheet.source)}',
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                                onTap: () {
                                  picked = sheet;
                                  Navigator.of(sheetContext).pop();
                                },
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    controller.dispose();
    if (picked != null && mounted) _openSheet(picked!);
  }

  Future<void> _createSheet() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('新建歌单'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: '给歌单起个名字'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    final library = context.read<LibraryStore>();
    final sheet = MusicSheet(
      id: 'local-${DateTime.now().millisecondsSinceEpoch}',
      title: name,
      author: '本地歌单',
      source: 'local',
    );
    await library.addSheet(sheet);
    if (!mounted) return;
    _openSheet(sheet);
  }

  Future<void> _deleteSelected() async {
    final ids = _selected.toList();
    final library = context.read<LibraryStore>();
    // 批量删除：只落一次盘，顺带把同名同源的重复歌单一起清掉
    await library.removeSheets(ids);
    if (!mounted) return;
    setState(() {
      _selected.clear();
      _selecting = false;
    });
  }

  Future<void> _sheetMenu(MusicSheet sheet) async {
    final colors = MiuixTheme.of(context).colors;
    final library = context.read<LibraryStore>();
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: colors.surfaceContainer,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.play_arrow_rounded),
              title: const Text('播放全部'),
              onTap: () => Navigator.of(sheetContext).pop('play'),
            ),
            ListTile(
              leading: const Icon(Icons.ios_share_rounded),
              title: const Text('导出歌单（.lxmc）'),
              subtitle: const Text('洛雪音乐可直接导入的标准歌单文件'),
              onTap: () => Navigator.of(sheetContext).pop('export'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded),
              title: const Text('从我的歌单移除'),
              onTap: () => Navigator.of(sheetContext).pop('delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'play') _playSheet(sheet);
    if (action == 'export') await exportSheetAsLxmc(context, sheet);
    if (action == 'delete') {
      await library.removeSheet(sheet.id);
    }
  }

  /// 「全部歌单」右侧三个点：把全部歌单导出成一个洛雪歌单集。
  Future<void> _allSheetsMenu() async {
    final colors = MiuixTheme.of(context).colors;
    final sheets = context.read<LibraryStore>().sheets;
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: colors.surfaceContainer,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.ios_share_rounded),
              title: const Text('导出全部歌单（.lxmc）'),
              subtitle: Text(
                '${sheets.length} 个歌单 · 洛雪音乐可直接导入',
                style: const TextStyle(fontSize: 12),
              ),
              onTap: () => Navigator.of(sheetContext).pop('all'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action != 'all') return;
    await exportSheetsAsLxmc(context, sheets);
  }

  /// 判断一段字节是不是洛雪歌单文件：
  /// `.lxmc` = gzip（头两字节 1F 8B），`.json` = 明文（首个非空字符是 `{`）。
  /// 不依赖扩展名 —— HyperOS 会把下载下来的文件改成 `xxx.bin` 或干脆
  /// 丢掉扩展名，只看内容才不会误判。
  static bool _looksLikeLxSheet(List<int> bytes) {
    if (bytes.length < 2) return false;
    if (bytes[0] == 0x1f && bytes[1] == 0x8b) return true;
    for (var i = 0; i < bytes.length && i < 64; i++) {
      final b = bytes[i];
      if (b == 0x20 || b == 0x09 || b == 0x0a || b == 0x0d || b == 0xef ||
          b == 0xbb || b == 0xbf) {
        continue; // 空白 / UTF-8 BOM
      }
      return b == 0x7b; // '{'
    }
    return false;
  }

  /// 从洛雪 `.lxmc` 导入歌单：标准歌单（list_part）、歌单集（online_ / 全部歌单）
  /// 与整包备份（backup）都走同一套解析，一次可多选文件。
  Future<void> _importLxmcFiles() async {
    List<PlatformFile> files;
    try {
      // 不能再用 FileType.custom + allowedExtensions:['lxmc']：
      // 小米 HyperOS 4 的自带文件管理收到自定义扩展名后，会按 MIME
      // application/octet-stream 过滤，结果整个列表空白、文件根本选不到
      // （用户看到的就是「导入被系统限制、访问不到特殊格式」）。
      // 改成 FileType.any（*/*）让它先把文件列出来，扩展名与内容
      // 合法性由我们自己校验。
      files = await FilePicker.pickFiles(
        dialogTitle: '选择洛雪歌单文件（.lxmc / .json）',
        type: FileType.any,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('选择文件失败：$e')));
      return;
    }
    if (files.isEmpty || !mounted) return;

    final library = context.read<LibraryStore>();
    final settings = context.read<SettingsStore>();
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _importing = true);

    final added = <MusicSheet>[];
    final errors = <String>[];
    var skipped = 0;
    var wrongType = 0;
    for (final file in files) {
      final LxImportResult result;
      List<int> bytes;
      try {
        // .lxmc 是 gzip 压缩的 JSON，必须按字节读；.json 明文本也能读
        bytes = await file.xFile.readAsBytes();
      } catch (e) {
        errors.add('${file.name}：读取失败');
        continue;
      }
      // 选文件改成了「所有文件」，这里按内容判断是不是歌单文件：
      // gzip 头 1F 8B（.lxmc）或 JSON 文本（首个非空字符是 { ）。
      // 这样即使用户选到 .mp3 / 图片，也只是提示「不是歌单文件」，
      // 不会抛一堆解压异常。
      if (!_looksLikeLxSheet(bytes)) {
        wrongType++;
        continue;
      }
      result = LxSheetCodec.decodeBytes(bytes);
      if (result.error != null) {
        errors.add('${file.name}：${result.error}');
        continue;
      }
      skipped += result.skipped;
      for (final sheet in result.sheets) {
        final fixed = MusicSheet(
          id: sheet.id,
          title: _uniqueTitle(library, sheet),
          author: sheet.author,
          cover: sheet.cover,
          source: sheet.source,
          tracks: sheet.tracks,
        );
        await library.addSheet(fixed);
        added.add(fixed);
      }
    }
    unawaited(BackupService.instance.backupNowIfChanged(library, settings));
    if (!mounted) return;
    setState(() => _importing = false);

    final total = added.fold<int>(0, (sum, sheet) => sum + sheet.count);
    final parts = <String>[
      added.isEmpty ? '没有导入任何歌单' : '已导入 ${added.length} 个歌单 / $total 首',
      if (skipped > 0) '跳过 $skipped 首（本地音乐或缺少 ID）',
      if (wrongType > 0) '$wrongType 个文件不是洛雪歌单',
      if (errors.isNotEmpty) '${errors.length} 个文件失败',
    ];
    messenger.showSnackBar(
      SnackBar(
        content: Text(parts.join(' · ')),
        duration: const Duration(seconds: 5),
      ),
    );
    if (errors.isEmpty) return;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final colors = MiuixTheme.of(dialogContext).colors;
        return AlertDialog(
          backgroundColor: colors.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: Text(
            '部分文件未能导入',
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final error in errors.take(6))
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    '· $error',
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('知道了'),
            ),
          ],
        );
      },
    );
  }

  /// 同名同源的歌单会被 LibraryStore 覆盖，导入前先错开标题。
  String _uniqueTitle(LibraryStore library, MusicSheet sheet) {
    final title = sheet.title.trim();
    if (title.isEmpty) return '洛雪歌单';
    final used = library.sheets
        .where((s) => s.source == sheet.source)
        .map((s) => s.title.trim().toLowerCase())
        .toSet();
    if (!used.contains(title.toLowerCase())) return title;
    var i = 2;
    while (used.contains('$title ($i)'.toLowerCase())) {
      i++;
    }
    return '$title ($i)';
  }

  Future<void> _importSheet() async {
    final controller = TextEditingController();
    var source = 'auto';

    final input = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setLocal) {
          final colors = MiuixTheme.of(context).colors;
          return AlertDialog(
            backgroundColor: colors.surfaceContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            title: Text(
              '导入歌单',
              style: TextStyle(
                color: colors.onSurface,
                fontSize: 17,
                fontWeight: FontWeight.w600,
              ),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 洛雪 .lxmc：标准歌单 / 歌单集 / 整包备份都能读，可多选
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => Navigator.of(dialogContext).pop(lxmcPickValue),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: colors.primary.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.folder_open_rounded,
                          size: 18,
                          color: colors.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '从 lxmc 文件导入',
                                style: TextStyle(
                                  color: colors.primary,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '洛雪标准歌单 / 歌单集 / 备份文件，可多选',
                                style: TextStyle(
                                  color: colors.onSurfaceVariantSummary,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: colors.primary,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  style: TextStyle(color: colors.onSurface, fontSize: 14),
                  decoration: InputDecoration(
                    hintText: '粘贴歌单链接或纯数字 ID',
                    hintStyle: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 13,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '支持 MusicFree 歌单导入：汽水、酷狗、网易云、哔哩哔哩（粘贴歌单 / 收藏夹分享链接）；QQ音乐：选「QQ音乐」后输入 QQ 号（主页需公开）',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 11.5,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '来源',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children:
                      [
                        ('auto', '自动识别'),
                        ('sd', '汽水音乐'),
                        ('kg', '酷狗音乐'),
                        ('wy', '网易云'),
                        ('tx', 'QQ音乐'),
                        ('bili', '哔哩哔哩'),
                      ].map((item) {
                        final selected = source == item.$1;
                        return InkWell(
                          onTap: () => setLocal(() => source = item.$1),
                          borderRadius: BorderRadius.circular(16),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: selected
                                  ? colors.primary
                                  : colors.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Text(
                              item.$2,
                              style: TextStyle(
                                color: selected
                                    ? colors.onPrimary
                                    : colors.onSurface,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                ),
                const SizedBox(height: 10),
                Text(
                  '汽水：分享 → 复制链接（支持汽水视频歌单）；酷狗：粘贴歌单链接或酷狗码（纯数字）。',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 11,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.cloud_done_rounded,
                      size: 13,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        '导入歌单后会自动备份数据，重开软件也不会丢失。',
                        style: TextStyle(
                          color: colors.primary,
                          fontSize: 11.5,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.of(
                  dialogContext,
                ).pop('$source|${controller.text.trim()}'),
                child: const Text('导入'),
              ),
            ],
          );
        },
      ),
    );

    if (input == null || input.isEmpty || !mounted) return;
    if (input == lxmcPickValue) {
      await _importLxmcFiles();
      return;
    }
    final parts = input.split('|');
    final picked = parts.length > 1 ? parts[0] : 'auto';
    final value = parts.length > 1 ? parts.sublist(1).join('|') : input;
    if (value.trim().isEmpty) return;

    final manager = context.read<PluginManager>();
    final library = context.read<LibraryStore>();
    final settings = context.read<SettingsStore>();

    // 纯数字（5~12 位）既可能是 QQ 号，也可能是酷狗码：
    // 先按酷狗码解析一次（一次 POST，几百毫秒；不是酷狗码会立刻返回空），
    // 解析不到再走 QQ 号拉歌单。以前纯数字一律当 QQ 号，
    // 用户输入酷狗码 40358489 就只会看到「导入失败」。
    final isDigits = RegExp(r'^\d{5,12}$').hasMatch(value.trim());
    if (isDigits && (picked == 'auto' || picked == 'kg')) {
      setState(() => _importing = true);
      MusicSheet? kg;
      try {
        kg = await manager.importKugouCode(value.trim());
      } catch (_) {}
      if (!mounted) return;
      if (kg != null && kg.tracks.isNotEmpty) {
        final sheet = LibraryStore.normalizeSheetCover(kg);
        await library.addSheet(sheet);
        unawaited(BackupService.instance.backupNowIfChanged(library, settings));
        if (!mounted) return;
        setState(() => _importing = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '已导入「${sheet.title}」共 ${sheet.count} 首，数据已自动备份',
            ),
          ),
        );
        _openSheet(sheet);
        return;
      }
      setState(() => _importing = false);
      if (picked == 'kg') {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未识别到该酷狗码对应的歌单，请确认酷狗码正确')),
        );
        return;
      }
    }

    // 酷狗码没命中：自动识别时继续按 QQ 号拉歌单（保持老行为）
    if (isDigits && (picked == 'tx' || picked == 'auto')) {
      await _importQqSheets(value.trim(), manager, library, settings);
      return;
    }

    setState(() => _importing = true);

    try {
      final imported = await manager.importSheet(
        value,
        pluginId: picked == 'auto' ? null : picked,
      );
      // 入库前统一规范化封面（空 → 首曲封面 / https / CDN 尺寸参数）
      final sheet = LibraryStore.normalizeSheetCover(imported);
      await library.addSheet(sheet);
      // 导入即备份：退出重进也能从最新一份恢复，不怕丢歌单
      unawaited(BackupService.instance.backupNowIfChanged(library, settings));
      if (!mounted) return;
      setState(() => _importing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已导入「${sheet.title}」共 ${sheet.count} 首，数据已自动备份'),
        ),
      );
      _openSheet(sheet);
    } catch (e) {
      if (!mounted) return;
      setState(() => _importing = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  /// 输入 QQ 号：拉取该用户的 QQ 音乐创建歌单，弹出列表选择导入。
  Future<void> _importQqSheets(
    String qq,
    PluginManager manager,
    LibraryStore library,
    SettingsStore settings,
  ) async {
    setState(() => _importing = true);
    List<Map<String, dynamic>> sheets = [];
    try {
      sheets = await manager.fetchQqUserSheets(qq);
    } catch (_) {}
    if (!mounted) return;
    setState(() => _importing = false);
    if (sheets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未获取到 QQ 音乐歌单（该 QQ 号主页可能未公开）')),
      );
      return;
    }
    final picked = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Text(
                '选择要导入的 QQ 音乐歌单',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
            ),
            for (final s in sheets)
              ListTile(
                leading: '${s['cover']}'.isEmpty
                    ? const Icon(Icons.queue_music_rounded)
                    : ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.network(
                          '${s['cover']}',
                          width: 44,
                          height: 44,
                          cacheWidth: 140,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) =>
                              const Icon(Icons.queue_music_rounded),
                        ),
                      ),
                title: Text(
                  '${s['name']}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text('${s['count']} 首'),
                onTap: () => Navigator.of(sheetContext).pop(s),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _importing = true);
    try {
      final sheet = await manager.importQqSheet(
        (picked['tid'] as num).toInt(),
        name: picked['name'] as String?,
        cover: picked['cover'] as String?,
      );
      if (sheet == null) throw Exception('歌单拉取失败，请稍后再试');
      // 入库前统一规范化封面
      final normalized = LibraryStore.normalizeSheetCover(sheet);
      await library.addSheet(normalized);
      // 导入即备份
      unawaited(BackupService.instance.backupNowIfChanged(library, settings));
      if (!mounted) return;
      setState(() => _importing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '已导入「${normalized.title}」共 ${normalized.count} 首，数据已自动备份',
          ),
        ),
      );
      _openSheet(normalized);
    } catch (e) {
      if (!mounted) return;
      setState(() => _importing = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }
}

class _HeaderChip extends StatelessWidget {
  const _HeaderChip({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        decoration: BoxDecoration(
          color: active
              ? colors.primary.withValues(alpha: 0.18)
              : Cs.glassFill(context),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: active
                ? colors.primary.withValues(alpha: 0.36)
                : Cs.glassBorder(context),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: active ? colors.primary : colors.onSurfaceVariantSummary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: active ? colors.primary : colors.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final enabled = onTap != null;
    // 主题黑：图标 / 文字都跟主题前景色（浅色=黑，深色=白），不用强调蓝
    final fg = Theme.of(context).brightness == Brightness.dark
        ? Colors.white
        : Colors.black;
    // 三个入口统一：同底色、同高、同圆角、同字重，只靠图标区分。
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        height: 46,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(23),
          color: Cs.glassFill(context),
          border: Border.all(color: Cs.glassBorder(context)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 15,
              color: enabled
                  ? Cs.accent(context)
                  : colors.onSurface.withValues(alpha: 0.35),
            ),
            const SizedBox(width: 3),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  // 文字统一纯黑 / 深色模式纯白
                  color: enabled
                      ? fg
                      : colors.onSurface.withValues(alpha: 0.35),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SheetRow extends StatelessWidget {
  const _SheetRow({
    required this.sheet,
    required this.selected,
    required this.selecting,
    required this.onTap,
    required this.onPlay,
    required this.onMore,
    this.syncNote,
  });

  final MusicSheet sheet;

  /// 同步进度：「正在同步… 当前 N 首 / 已同步 N 首」/「已同步 · 共 N 首」
  final String? syncNote;
  final bool selected;
  final bool selecting;
  final VoidCallback onTap;
  final VoidCallback onPlay;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
      child: CsSurface(
        radius: Cs.rCard,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(Cs.rCard),
          child: Padding(
        padding: EdgeInsets.fromLTRB(
          12,
          8,
          6,
          8,
        ),
        child: Row(
          children: [
            if (selecting)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Icon(
                  selected
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 20,
                  color: selected ? colors.primary : colors.outline,
                ),
              ),
            TrackCover(
              url: sheet.cover,
              size: MediaQuery.sizeOf(context).width > 800 ? 63 : 56,
              radius: 15,
            ),
            const SizedBox(width: 12),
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
                      color: colors.onSurface,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          AppConfig.sourceName(sheet.source),
                          style: TextStyle(
                            fontSize: 10.5,
                            color: colors.onSurfaceVariantSummary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          syncNote ?? '${sheet.count} 首',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: syncNote != null
                                ? colors.primary
                                : colors.onSurfaceVariantSummary,
                            fontSize: 11.5,
                            fontWeight: syncNote != null
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: onPlay,
              icon: Icon(
                Icons.play_arrow_rounded,
                color: colors.onSurfaceVariantSummary,
                size: 22,
              ),
            ),
            IconButton(
              onPressed: onMore,
              icon: Icon(
                Icons.more_horiz_rounded,
                color: colors.onSurfaceVariantSummary,
                size: 22,
              ),
            ),
          ],
        ),
          ),
        ),
      ),
    );
  }
}
