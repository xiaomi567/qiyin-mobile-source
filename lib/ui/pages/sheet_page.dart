import 'dart:async';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../widgets/auto_image.dart';
import '../../core/net_image.dart';
import '../../models/music_sheet.dart';
import '../../models/music_track.dart';
import '../../models/platform_quality.dart';
import '../../plugins/plugin_manager.dart';
import '../../services/library_store.dart';
import '../../services/download_service.dart';
import '../../services/guazi_api.dart';
import '../../services/license_service.dart';
import '../../services/player_service.dart';
import '../../services/rank_service.dart';
import '../widgets/song_tile.dart';
import 'player_page.dart';

/// 歌单详情页（导入的汽水歌单）。
class SheetPage extends StatefulWidget {
  const SheetPage({super.key, required this.sheet});

  final MusicSheet sheet;

  @override
  State<SheetPage> createState() => _SheetPageState();
}

class _SheetPageState extends State<SheetPage> {
  /// 页面持有的歌单（自动同步后会整体替换，UI 随之刷新）。
  late MusicSheet sheet = widget.sheet;
  bool _refreshing = false;

  /// 同步中：页面上直接显示「正在同步」，不用等后台请求默默跑完。
  bool _syncing = false;

  /// 同步完成后的提示（同步了几首 / 新增几首 / 共多少首）。
  String? _syncNote;

  /// 批量选择（长按歌曲进入）：只用于批量下载，不改变播放行为。
  bool _selecting = false;
  final Set<String> _selected = <String>{};
  bool _downloading = false;
  int _dlDone = 0;
  int _dlTotal = 0;

  /// 批量下载自定义音质：null 表示按各音源自己的默认档位。
  String? _pickedQuality;

  /// 内置在线来源：这些来源必定可同步。
  static const _remoteSources = {'sd', 'wy', 'kg', 'tx'};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _repairCover();
      _autoRefresh();
      // 稍等一拍再预热：先把歌单画出来，别和「打开即同步」抢网络。
      unawaited(Future<void>.delayed(
        const Duration(milliseconds: 900),
        _warmUp,
      ));
    });
  }

  bool _isSodaTrack(MusicTrack t) {
    final l = t.source.toLowerCase();
    return l.startsWith('sd') || l.startsWith('qs') || l.contains('qishui');
  }

  /// 已预热过的曲目（uid）：切页 / 同步刷新回来不重复打网络。
  final Set<String> _warmed = <String>{};

  /// 用户已经点歌：立刻让出运行时，别让后台预热和「正在起播的这首」抢。
  bool _warmCancelled = false;

  /// 打开歌单就在后台把前几首「先解析一遍」。
  ///
  /// 导入的 LX 类音源（栖音 / 墨澜 / 星辉等）取流时要在服务端**现场转码解密**：
  /// 点歌那一刻才去解析，第一首常常要等 5~10 秒，界面就一直转圈。
  /// 这里趁用户浏览列表的时间窗把前 3 首的直链先取好（串行、低优先、
  /// 绝不与正在起播的那首抢运行时），点「播放」时直接命中缓存，基本点下就出声。
  Future<void> _warmUp() async {
    if (!mounted) return;
    final player = context.read<PlayerService>();
    final manager = context.read<PluginManager>();
    final pending = sheet.tracks
        .where((t) =>
            t.source != 'local' &&
            t.source != 'cloud' &&
            t.source != 'cloudmusic' &&
            t.id.trim().isNotEmpty)
        .take(5)
        .toList();
    if (pending.isEmpty) return;
    // 一次批量预热前 16 首汽水曲的播放直链：服务端并发解析写缓存，
    // 用户点这些歌时 /lx/url 直接命中，不再现场拉歌曲（冷曲 0.7~8 秒）。
    try {
      final sodaIds = sheet.tracks
          .where((t) {
            final l = t.source.toLowerCase();
            return l.startsWith('sd') ||
                l.startsWith('qs') ||
                l.contains('qishui');
          })
          .take(16)
          .map((e) => e.id.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (sodaIds.isNotEmpty) {
        await GuaziApi.instance.warmQueue(sodaIds, quality: player.quality);
      }
    } catch (_) {}
    if (_warmCancelled) return;
    try {
      // 插件体系还没建好就先建（幂等）：没 ready 的插件 prefetch 会直接放弃
      await manager
          .bootstrap()
          .timeout(const Duration(seconds: 8), onTimeout: () {});
    } catch (_) {}
    for (final t in pending) {
      if (!mounted || _warmCancelled) return;
      if (!_warmed.add(t.uid)) continue;
      // 正在播 / 正在起播的这首不碰：预热只服务「还没点的那几首」
      if (player.current?.uid == t.uid &&
          (player.isPlaying || player.isLoading)) {
        continue;
      }
      try {
        // 先让服务端把各档文件落盘，再取一条直链塞进缓存
        await manager.warmTrackTiers(t);
        final q = manager.preferredQuality(t.source, player.quality);
        await manager.prefetchUrl(t, q);
      } catch (_) {}
    }
  }

  /// 老数据没有海报 / 海报失效：直接走网易云官方接口补一张，
  /// 取图逻辑与首页推荐歌单完全一致，不依赖插件。
  Future<void> _repairCover() async {
    if (sheet.source != 'wy') return;
    if ((sheet.cover ?? '').trim().isNotEmpty) return;
    final id =
        RegExp(r'^wy-(\d+)$').firstMatch(sheet.id)?.group(1) ??
        RegExp(r'^\d+$').firstMatch(sheet.id)?.group(0);
    if (id == null) return;
    try {
      final cover = await context.read<RankService>().fetchPlaylistCover(id);
      if (!mounted || cover == null || cover.isEmpty) return;
      final updated = MusicSheet(
        id: sheet.id,
        title: sheet.title,
        author: sheet.author,
        cover: cover,
        source: sheet.source,
        tracks: sheet.tracks,
      );
      final library = context.read<LibraryStore>();
      if (library.sheets.any((e) => e.id == sheet.id)) {
        await library.addSheet(updated);
      }
      if (!mounted) return;
      setState(() => sheet = updated);
    } catch (_) {}
  }

  /// 能否在线同步。
  ///
  /// 以前只认内置四个源 + lx 前缀，外部导入的歌单（MusicFree 插件源，
  /// source 形如 `mf:xxx` / 自定义 sourceKey）被排除在外，表现为
  /// 「不显示同步进度、总数也不更新」。这里改为：只要是当前已加载
  /// 插件能识别的来源，都参与同步。
  bool _canSync(PluginManager manager) {
    final src = sheet.source.trim();
    if (src.isEmpty) return false;
    if (_remoteSources.contains(src)) return true;
    if (src.startsWith('lx') || src.startsWith('mf:')) return true;
    try {
      if (manager.searchableSources.any((e) => e.id == src)) return true;
      // 导入的插件（LX 脚本 / MusicFree 插件）也要参与同步，
      // 否则外部歌单的总数永远停在导入那一刻。
      return manager.customPlugins.any(
        (e) => e.id == src || src.startsWith('${e.id}:'),
      );
    } catch (_) {
      return false;
    }
  }

  /// 打开歌单时自动同步：平台上新增的歌曲不用重新导入即可看到。
  /// 失败静默（网络不通 / 插件未就绪时保持原样）。
  Future<void> _autoRefresh() async {
    if (!mounted) return;
    // 未激活卡密：不做在线同步（只能看歌单里已有歌曲）
    if (!LicenseService.instance.premium) return;
    final manager = context.read<PluginManager>();
    final library = context.read<LibraryStore>();
    // 页面持有的可能是一份旧副本（列表页已同步过）：先用库里最新的覆盖，
    // 避免「重启后打开歌单，总数还是旧的」。
    try {
      MusicSheet? inLib;
      for (final e in library.sheets) {
        if (e.id == sheet.id) {
          inLib = e;
          break;
        }
      }
      if (inLib != null && inLib.tracks.length != sheet.tracks.length) {
        if (!mounted) return;
        setState(() => sheet = inLib!);
      }
    } catch (_) {}
    if (!_canSync(manager) || _refreshing) return;
    // 已同步过的歌单（外部列表已显示「已同步」）：详情页不再展示「正在同步 /
    // 已同步」标记，直接展示同步完成后的最新歌曲列表，后台静默刷新即可。
    final alreadySynced = sheet.tracks.isNotEmpty;
    _refreshing = true;
    if (!alreadySynced) setState(() => _syncing = true);
    try {
      // QQ 歌单有公开直连接口：一次拉完，不走「链接→纯ID→自动识别」
      // 三段重试（那是 3 次串行超时，页面就一直挂着「正在同步」）。
      final fresh = sheet.source.trim() == 'tx'
          ? await _fetchQq()
          : await _fetchFresh(manager, preferLink: true) ??
                await _fetchFresh(manager, preferLink: false);
      if (!mounted || fresh == null || fresh.tracks.isEmpty) return;
      // 拉回来的数量明显少于歌单现有数量（接口限流 / 只回了部分页）：
      // 不覆盖，避免「同步一次掉一半歌」。
      if (fresh.tracks.length + 8 < sheet.tracks.length) {
        if (mounted && !alreadySynced) {
          setState(
            () => _syncNote = '已同步 · 共 ${sheet.tracks.length} 首',
          );
        }
        return;
      }
      final before = sheet.tracks.map((e) => e.uid).toSet();
      final added = fresh.tracks.where((e) => !before.contains(e.uid)).length;
      final changed = _looksChanged(fresh);
      final merged = MusicSheet(
        id: sheet.id,
        title: fresh.title.trim().isEmpty ? sheet.title : fresh.title,
        author: fresh.author.trim().isEmpty ? sheet.author : fresh.author,
        cover: (fresh.cover ?? '').isEmpty ? sheet.cover : fresh.cover,
        source: sheet.source,
        tracks: fresh.tracks,
      );
      // 数量 / 顺序 / 封面任一变化都写回库并落盘；
      // 即使无变化也把页面数据对齐到库里的最新副本。
      if (changed && library.sheets.any((e) => e.id == sheet.id)) {
        await library.addSheet(merged);
      }
      if (!mounted) return;
      setState(() {
        sheet = merged;
        if (alreadySynced) {
          _syncNote = null;
        } else {
          _syncNote = added > 0
              ? '已同步 ${merged.tracks.length} 首 · 新增 $added 首'
              : '已同步 · 共 ${merged.tracks.length} 首';
        }
      });
    } catch (_) {
      // 静默：同步失败不影响正常浏览
    } finally {
      _refreshing = false;
      if (mounted) setState(() => _syncing = false);
      // 同步可能整体替换了曲目：对新列表里的前几首补一次预热
      unawaited(_warmUp());
    }
  }

  /// QQ 歌单直连同步：tid 从 `tx-<tid>` 或纯数字里取，一次请求到位。
  Future<MusicSheet?> _fetchQq() async {
    final id = sheet.id.trim();
    final tid = RegExp(r'^(?:tx-)?(\d+)$').firstMatch(id)?.group(1);
    if (tid == null) return null;
    try {
      final manager = context.read<PluginManager>();
      return await manager
          .importQqSheet(int.parse(tid))
          .timeout(const Duration(seconds: 12));
    } catch (_) {
      return null;
    }
  }

  Future<MusicSheet?> _fetchFresh(
    PluginManager manager, {
    required bool preferLink,
  }) async {
    final id = sheet.id.trim();
    if (id.isEmpty) return null;
    final numeric = RegExp(r'^\d+$').hasMatch(id);
    String input = id;
    if (preferLink && numeric) {
      input = switch (sheet.source) {
        'wy' => 'https://music.163.com/#/playlist?id=$id',
        'kg' => 'https://www.kugou.com/yy/special/single/$id.html',
        _ => id,
      };
    }
    try {
      final direct = await manager.importSheet(input, pluginId: sheet.source);
      if (direct.tracks.isNotEmpty) return direct;
    } catch (_) {}
    // 指定源解析不了（导入的 LX 脚本没有歌单接口、或插件被停用）：
    // 退回自动识别，让汽水 / 酷狗 / 网易云直连把歌单重新拉一遍。
    if (sheet.source != 'auto') {
      try {
        final auto = await manager.importSheet(input);
        if (auto.tracks.isNotEmpty) return auto;
      } catch (_) {}
    }
    return null;
  }

  bool _looksChanged(MusicSheet fresh) {
    if (fresh.tracks.length != sheet.tracks.length) return true;
    // 之前导入的老歌单可能没有封面：拿到海报也算变化
    if ((sheet.cover ?? '').isEmpty && (fresh.cover ?? '').isNotEmpty) {
      return true;
    }
    final oldIds = sheet.tracks.map((e) => e.uid).toList();
    for (var i = 0; i < fresh.tracks.length; i++) {
      if (fresh.tracks[i].uid != oldIds[i]) return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final library = context.watch<LibraryStore>();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF33353F),
        body: Stack(
          fit: StackFit.expand,
          children: [
            _cover(),
            Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x0D000000),
                    Color(0x33000000),
                    Color(0xB823242B),
                    Color(0xFF33353F),
                  ],
                  stops: [0.0, 0.42, 0.72, 1.0],
                ),
              ),
            ),
            SafeArea(
              child: MiuixTheme(
                data: MiuixThemeData.dark(),
                // 懒加载：头部 6 项固定，其余按需构建歌曲行。
                // 长歌单（几百首）不再一次性建完，滑动更顺、内存更低。
                child: ListView.builder(
                  padding: const EdgeInsets.only(bottom: 140),
                  itemCount: sheet.tracks.length + 6,
                  itemBuilder: (context, index) {
                    switch (index) {
                      case 0:
                        return _topBar(context);
                      case 1:
                        return const SizedBox(height: 150);
                      case 2:
                        return _headline();
                      case 3:
                        return const SizedBox(height: 18);
                      case 4:
                        return _actions(context, player, library);
                      case 5:
                        return const SizedBox(height: 18);
                    }
                    final track = sheet.tracks[index - 6];
                    return SongTile(
                      track: track,
                      showSource: false,
                      isCurrent: player.current?.uid == track.uid,
                      isLoading:
                          player.isLoading && player.current?.uid == track.uid,
                      selectionMode: _selecting,
                      selected: _selected.contains(track.uid),
                      onLongPress: LicenseService.instance.premium
                          ? () {
                              setState(() => _selecting = true);
                              if (!_selected.contains(track.uid)) {
                                _toggleSelect(track);
                              }
                            }
                          : null,
                      onTap: () {
                        // 多选态：点一下只勾选，不切歌
                        if (_selecting) {
                          _toggleSelect(track);
                          return;
                        }
                        _warmCancelled = true;
                        if (_isSodaTrack(track)) {
                          try {
                            unawaited(GuaziApi.instance.warmQueue(
                              [track.id.trim()],
                              quality: player.quality,
                            ));
                          } catch (_) {}
                        }
                        context.read<PlayerService>().playTrack(
                          track,
                          queue: sheet.tracks,
                        );
                        context.read<LibraryStore>().addRecent(track);
                        Navigator.of(
                          context,
                        ).push(
                          // 歌单点播：车机端也用手机横屏版式（经典 / Apple Music /
                          // 流光 / 光波 / 澄光），这几套已做过横屏适配。
                          playerRoute(),
                        );
                      },
                      trailing:
                          _selecting ? null : _moreButton(context, track),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _toggleSelect(MusicTrack track) {
    setState(() {
      if (!_selected.add(track.uid)) _selected.remove(track.uid);
      if (_selected.isEmpty) _selecting = false;
    });
  }

  /// 长按批量选择时的「自定义音质」弹窗，档位与下载页一致。
  Future<void> _pickBatchQuality() async {
    final colors = MiuixTheme.of(context).colors;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Text(
                '批量下载 · 选择音质',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            InkWell(
              onTap: () => Navigator.of(ctx).pop(''),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '跟随各音源默认',
                        style: TextStyle(color: colors.onSurface, fontSize: 14.5),
                      ),
                    ),
                    if (_pickedQuality == null)
                      Icon(
                        Icons.check_circle_rounded,
                        size: 20,
                        color: colors.primary,
                      ),
                  ],
                ),
              ),
            ),
            for (final key in DownloadService.qualities)
              InkWell(
                onTap: () => Navigator.of(ctx).pop(key),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          qualityLabelOf(key),
                          style: TextStyle(
                            color: colors.onSurface,
                            fontSize: 14.5,
                          ),
                        ),
                      ),
                      if (_pickedQuality == key)
                        Icon(
                          Icons.check_circle_rounded,
                          size: 20,
                          color: colors.primary,
                        ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _pickedQuality = picked.isEmpty ? null : picked);
  }

  Future<void> _downloadSelected() async {
    if (_downloading || _selected.isEmpty) return;
    final tracks = sheet.tracks
        .where((t) => _selected.contains(t.uid))
        .toList();
    if (tracks.isEmpty) return;
    final manager = context.read<PluginManager>();
    setState(() {
      _downloading = true;
      _dlDone = 0;
      _dlTotal = tracks.length;
    });
    final ok = await DownloadService.instance.startBatch(
      tracks,
      manager,
      qualityOverride: _pickedQuality,
      onProgress: (done, total) {
        if (!mounted) return;
        setState(() {
          _dlDone = done;
          _dlTotal = total;
        });
      },
    );
    if (!mounted) return;
    setState(() {
      _downloading = false;
      _selecting = false;
      _selected.clear();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('批量下载完成 $ok / ${tracks.length} 首')),
    );
  }

  Widget _cover() {
    final cover = sheet.cover;
    if (cover == null || cover.isEmpty) {
      return const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF3A3F52), Color(0xFF14151A)],
          ),
        ),
      );
    }
    return AutoImage(
      imageUrl: cover,
      httpHeaders: imageHeaders(cover),
      fadeInDuration: const Duration(milliseconds: 180),
      fit: BoxFit.cover,
      // 歌单封面：最大也就铺满一屏，按 540px 解码足够清晰，避免原图
      // （常见 1080/2000px）在列表里反复解码吃内存。
      memCacheWidth: 540,
      errorWidget: (_, __, ___) => const ColoredBox(color: Color(0xFF1A1B20)),
    );
  }

  Widget _topBar(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Row(
        children: [
          GestureDetector(
            onTap: () {
              if (_selecting) {
                setState(() {
                  _selecting = false;
                  _selected.clear();
                });
              } else {
                Navigator.of(context).maybePop();
              }
            },
            child: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.black.withValues(alpha: 0.35),
                border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
              ),
              child: Icon(
                _selecting
                    ? Icons.close_rounded
                    : Icons.arrow_back_ios_new_rounded,
                size: 17,
                color: Colors.white,
              ),
            ),
          ),
          if (_selecting) ...[
            const SizedBox(width: 12),
            Text(
              '已选 ${_selected.length} 首',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            GestureDetector(
              onTap: () => setState(() {
                if (_selected.length == sheet.tracks.length) {
                  _selected.clear();
                } else {
                  _selected
                    ..clear()
                    ..addAll(sheet.tracks.map((e) => e.uid));
                }
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text(
                  _selected.length == sheet.tracks.length ? '取消全选' : '全选',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.85),
                    fontSize: 13,
                  ),
                ),
              ),
            ),
            if (LicenseService.instance.premium) ...[
              const SizedBox(width: 2),
              GestureDetector(
                onTap: _downloading ? null : _pickBatchQuality,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                  child: Text(
                    '音质${_pickedQuality == null ? '' : '·${qualityLabelOf(_pickedQuality!)}'}',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.85),
                      fontSize: 13,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              GestureDetector(
                onTap: _downloading ? null : _downloadSelected,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: colors.primary,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(
                    _downloading ? '$_dlDone/$_dlTotal' : '下载',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _headline() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Column(
        children: [
          Text(
            sheet.title,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 24,
              fontWeight: FontWeight.w700,
              height: 1.25,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            sheet.author.isEmpty ? '汽水音乐' : sheet.author,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.68),
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            _syncing ? '正在同步… 当前 ${sheet.count} 首' : '${sheet.count} 首歌曲',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.45),
              fontSize: 12,
            ),
          ),
          if (_syncNote != null) ...[
            const SizedBox(height: 3),
            Text(
              _syncNote!,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.38),
                fontSize: 11,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _actions(
    BuildContext context,
    PlayerService player,
    LibraryStore library,
  ) {
    final tracks = sheet.tracks;
    final saved = library.sheets.any((e) => e.id == sheet.id);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _CircleAction(
            icon: Icons.shuffle_rounded,
            onTap: () {
              if (!player.shuffle) player.toggleShuffle();
              if (tracks.isNotEmpty) {
                _warmCancelled = true;
                final index =
                    DateTime.now().millisecondsSinceEpoch % tracks.length;
                player.playTrack(tracks[index], queue: tracks);
              }
            },
          ),
          const SizedBox(width: 14),
          Expanded(
            child: GestureDetector(
              onTap: tracks.isEmpty
                  ? null
                  : () {
                      _warmCancelled = true;
                      player.playTrack(tracks.first, queue: tracks);
                    },
              child: Container(
                height: 46,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(23),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.22),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: const [
                    Icon(
                      Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 24,
                    ),
                    SizedBox(width: 4),
                    Text(
                      '播放',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
          _CircleAction(
            icon: saved
                ? Icons.bookmark_rounded
                : Icons.bookmark_border_rounded,
            onTap: () {
              if (saved) {
                library.removeSheet(sheet.id);
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(const SnackBar(content: Text('已从音乐库移除')));
              } else {
                library.addSheet(sheet);
              }
            },
          ),
          const SizedBox(width: 14),
          _CircleAction(
            icon: Icons.more_horiz_rounded,
            onTap: () => _sheetMore(context, library),
          ),
        ],
      ),
    );
  }

  Widget _moreButton(BuildContext context, MusicTrack track) {
    return IconButton(
      onPressed: () => _trackMore(context, track),
      icon: Icon(
        Icons.more_horiz_rounded,
        size: 20,
        color: Colors.white.withValues(alpha: 0.55),
      ),
    );
  }

  void _trackMore(BuildContext context, MusicTrack track) {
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
            ListTile(
              leading: const Icon(
                Icons.play_circle_outline_rounded,
                color: Colors.white70,
              ),
              title: const Text('播放', style: TextStyle(color: Colors.white)),
              onTap: () {
                context.read<PlayerService>().playTrack(
                  track,
                  queue: sheet.tracks,
                );
                Navigator.of(sheetContext).pop();
              },
            ),
            ListTile(
              leading: const Icon(
                Icons.favorite_border_rounded,
                color: Colors.white70,
              ),
              title: const Text('收藏', style: TextStyle(color: Colors.white)),
              onTap: () {
                context.read<LibraryStore>().toggleFavorite(track);
                Navigator.of(sheetContext).pop();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// 分享歌单：文本形式（歌单名 + 曲目列表），走系统分享面板。
  Future<void> _shareSheet() async {
    final buffer = StringBuffer()
      ..writeln('《${sheet.title}》')
      ..writeln(
        '${sheet.author.isEmpty ? '栖音音乐' : sheet.author} · ${sheet.count} 首',
      );
    final max = sheet.tracks.length > 30 ? 30 : sheet.tracks.length;
    for (var i = 0; i < max; i++) {
      final t = sheet.tracks[i];
      buffer.writeln(
        '${i + 1}. ${t.title}${t.artist.isEmpty ? '' : ' - ${t.artist}'}',
      );
    }
    if (sheet.tracks.length > max) {
      buffer.writeln('… 还有 ${sheet.tracks.length - max} 首');
    }
    buffer.writeln('\n—— 来自栖音音乐');
    await SharePlus.instance.share(
      ShareParams(text: buffer.toString(), subject: sheet.title),
    );
  }

  void _sheetMore(BuildContext context, LibraryStore library) {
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
            ListTile(
              leading: const Icon(
                Icons.ios_share_rounded,
                color: Colors.white70,
              ),
              title: const Text('分享歌单', style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _shareSheet();
              },
            ),
            ListTile(
              leading: const Icon(
                Icons.delete_outline_rounded,
                color: Color(0xFFFF6B6B),
              ),
              title: const Text(
                '从音乐库移除',
                style: TextStyle(color: Color(0xFFFF6B6B)),
              ),
              onTap: () {
                library.removeSheet(sheet.id);
                Navigator.of(sheetContext).pop();
                Navigator.of(context).maybePop();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

class _CircleAction extends StatelessWidget {
  const _CircleAction({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 46,
        height: 46,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withValues(alpha: 0.12),
          border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
        ),
        child: Icon(icon, size: 21, color: Colors.white),
      ),
    );
  }
}
