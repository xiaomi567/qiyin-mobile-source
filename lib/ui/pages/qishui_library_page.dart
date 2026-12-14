import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/music_sheet.dart';
import '../../models/music_track.dart';
import '../../plugins/plugin_manager.dart';
import '../../services/library_store.dart';
import '../../services/player_service.dart';
import '../../services/library_sync_service.dart';
import '../../services/qishui_car.dart';
import '../../services/guazi_api.dart';
import 'player_page.dart';
import 'qishui_account_page.dart';

/// 汽水音乐：我的歌单（全部歌单列表，进入带转场动画）。
class QishuiLibraryPage extends StatefulWidget {
  const QishuiLibraryPage({super.key});

  @override
  State<QishuiLibraryPage> createState() => _QishuiLibraryPageState();
}

class _QishuiLibraryPageState extends State<QishuiLibraryPage> {
  bool _loading = true;
  QishuiCarUser? _user;
  List<QishuiCarPlaylist> _playlists = const [];

  /// 每个歌单上次同步到的曲目数与新增数（本地缓存，用于列表展示）
  final Map<String, int> _syncedCount = {};
  final Map<String, int> _newCount = {};

  /// 「重新扫描」进度：一次扫全部歌单，清掉置灰 / 失效曲目，
  /// 并把结果同步进音乐库里同一张汽水歌单，两边数量保持一致。
  bool _scanning = false;
  int _scanDone = 0;
  int _scanTotal = 0;

  /// 扫描后每个歌单的真实可播首数（已去掉下架 / 无版权）。
  /// 列表优先显示这个数：云端总数包含点不动的灰歌，和音乐库对不上。
  final Map<String, int> _scanCount = {};


  @override
  void initState() {
    super.initState();
    _load();
    // 汽水页也顺手同步一次，收藏的汽水歌单不必等 3 分钟轮询。
    LibrarySyncService.instance.syncNow();
  }

  Future<void> _load() async {
    // 先用本机快照秒开（本机没快照也只是空一下，不影响最终结果）。
    if (_playlists.isEmpty) {
      final cached = await QishuiCar.instance.cachedPlaylists();
      if (cached.isNotEmpty && mounted) {
        setState(() {
          _playlists = cached;
          _user ??= QishuiCar.instance.knownUser;
          _loading = false;
        });
      }
    }
    if (mounted) setState(() => _loading = _playlists.isEmpty);

    // 账号与歌单都在服务端网关的同一份会话里：设备 A 登录后，设备 B
    // 即使从未在本机扫码，也能看到设备 A 登录的那个账号及其歌单。
    // 所以这里不再用「本机是否登录」当门槛——无论 status 结果如何都拉一次
    // 歌单，歌单数据本身仍是该账号云端的，不做任何全局共享。
    final user = await QishuiCar.instance.status();
    final list = await QishuiCar.instance.playlists();
    final prefs = await SharedPreferences.getInstance();
    final synced = <String, int>{};
    final fresh = <String, int>{};
    final scanned = <String, int>{};
    for (final p in list) {
      synced[p.id] = prefs.getInt('qishui.pl.count.${p.id}') ?? 0;
      fresh[p.id] = prefs.getInt('qishui.pl.new.${p.id}') ?? 0;
      if (prefs.getBool('qishui.pl.scanned.${p.id}') == true) {
        scanned[p.id] = synced[p.id] ?? 0;
      }
    }
    if (!mounted) return;
    setState(() {
      if (user != null) _user = user;
      // 未登录不清空：只要服务端账号下能拉到歌单就照常展示，
      // 扫码入口只用来切换账号 / 刷新，不再是歌单可见性的前提。
      if (list.isNotEmpty) _playlists = list;
      _loading = false;
      _syncedCount
        ..clear()
        ..addAll(synced);
      _newCount
        ..clear()
        ..addAll(fresh);
      _scanCount
        ..clear()
        ..addAll(scanned);
    });
  }

  Future<void> _login() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const QishuiAccountPage()),
    );
    if (mounted) await _load();
  }

  static String _hm(DateTime t) {
    final l = t.toLocal();
    final now = DateTime.now();
    final sameDay = l.year == now.year && l.month == now.month && l.day == now.day;
    final hh = l.hour.toString().padLeft(2, '0');
    final mm = l.minute.toString().padLeft(2, '0');
    return sameDay ? '$hh:$mm' : '${l.month}-${l.day} $hh:$mm';
  }

  Future<void> _open(QishuiCarPlaylist p) async {    await Navigator.of(context).push(
      appleRoute<void>(QishuiPlaylistPage(playlist: p)),
    );
    if (mounted) await _syncFromCache();
  }

  /// 从本地缓存刷新「已同步 / 新增」展示。
  Future<void> _syncFromCache() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      for (final p in _playlists) {
        _syncedCount[p.id] = prefs.getInt('qishui.pl.count.${p.id}') ?? 0;
        _newCount[p.id] = prefs.getInt('qishui.pl.new.${p.id}') ?? 0;
        if (prefs.getBool('qishui.pl.scanned.${p.id}') == true) {
          _scanCount[p.id] = _syncedCount[p.id] ?? 0;
        }
      }
    });
  }

  MusicTrack _toTrack(QishuiCarSong s) => MusicTrack(
        id: s.id,
        source: 'qishui_car',
        title: s.name,
        artist: s.artist,
        album: s.album,
        cover: s.cover.isEmpty ? null : s.cover,
        duration:
            s.durationMs > 0 ? Duration(milliseconds: s.durationMs) : null,
      );

  /// 重新扫描账号下的全部歌单。
  ///
  /// 以前每个歌单只有在「点进去」时才会拉一遍曲目、做一次版权探测，
  /// 列表上的首数一直是云端标称值（含已下架 / 置灰曲目），和音乐库里
  /// 真正能播的曲目数量对不上。这里做一次全量重扫：
  ///   ① 每个歌单一次拿全量曲目（服务端整单接口，带 10 分钟缓存）；
  ///   ② 3 路并发探测可播性，链接失效 / 无版权 / 已下架的**直接移除**；
  ///   ③ 结果写回本地缓存，并就地替换音乐库里同一张汽水歌单的曲目；
  ///   ④ 列表首数改为扫描后的真实可播数，两边完全一致。
  Future<void> _rescanAll() async {
    if (_scanning || _playlists.isEmpty) return;
    final library = context.read<LibraryStore>();
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _scanning = true;
      _scanDone = 0;
      _scanTotal = _playlists.length;
    });
    var cursor = 0;
    var removedTotal = 0;
    final synced = <String, int>{..._syncedCount};
    final scanned = <String, int>{..._scanCount};

    /// 单张歌单的可播性探测：3 路并发、50 一批。
    Future<Set<String>> probe(List<String> ids) async {
      final dead = <String>{};
      final chunks = <List<String>>[
        for (var i = 0; i < ids.length; i += 50)
          ids.sublist(i, (i + 50).clamp(0, ids.length)),
      ];
      var c = 0;
      Future<void> worker() async {
        while (true) {
          final i = c++;
          if (i >= chunks.length) return;
          try {
            final r = await GuaziApi.instance.probeQishui(chunks[i]);
            r.forEach((id, v) {
              if (!v.ok) dead.add(id);
            });
          } catch (_) {}
        }
      }

      await Future.wait(List.generate(3, (_) => worker()));
      // 整单都被判死 = 探测接口临时不可用，不能把歌单清空
      if (dead.length >= ids.length) return <String>{};
      return dead;
    }

    Future<void> worker() async {
      while (true) {
        final i = cursor++;
        if (i >= _playlists.length) return;
        final p = _playlists[i];
        try {
          final all = await QishuiCar.instance.playlistTracksAll(
            p.id,
            ownerId: p.ownerId,
            total: p.count,
          );
          if (all.ok && all.items.isNotEmpty) {
            final uniq = <QishuiCarSong>[];
            final seen = <String>{};
            for (final s in all.items) {
              if (seen.add(s.id)) uniq.add(s);
            }
            final dead = await probe(uniq.map((e) => e.id).toList());
            final alive =
                uniq.where((s) => !dead.contains(s.id)).toList();
            removedTotal += uniq.length - alive.length;
            // 缓存落地：歌单页再打开直接命中，且不再显示已失效的灰歌
            await prefs.setStringList(
              'qishui.pl.ids.${p.id}',
              alive.map((e) => e.id).toList(),
            );
            await prefs.setInt('qishui.pl.count.${p.id}', alive.length);
            await prefs.setInt('qishui.pl.new.${p.id}', 0);
            await prefs.setBool('qishui.pl.scanned.${p.id}', true);
            await prefs.setStringList(
              'qishui.pl.dead.${p.id}',
              dead.toList(),
            );
            try {
              final snap = alive
                  .take(900)
                  .map((e) => <String, dynamic>{
                        'id': e.id,
                        'name': e.name,
                        'artist': e.artist,
                        'album': e.album,
                        'cover': e.cover,
                        'duration': e.durationMs,
                      })
                  .toList();
              await prefs.setString(
                'qishui.pl.cache.${p.id}',
                jsonEncode(snap),
              );
            } catch (_) {}
            synced[p.id] = alive.length;
            scanned[p.id] = alive.length;
            // 音乐库里导入过同一张歌单：就地换成扫描后的曲目
            final sheetId = 'qishui_car:${p.id}';
            if (library.sheets.any((e) => e.id == sheetId)) {
              await library.replaceSheetTracks(
                sheetId,
                alive.map(_toTrack).toList(),
              );
            }
          }
        } catch (_) {}
        if (mounted) setState(() => _scanDone++);
      }
    }

    await Future.wait(List.generate(3, (_) => worker()));
    if (!mounted) return;
    setState(() {
      _scanning = false;
      _syncedCount
        ..clear()
        ..addAll(synced);
      _scanCount
        ..clear()
        ..addAll(scanned);
    });
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(removedTotal > 0
            ? '扫描完成：${_playlists.length} 个歌单，移除 $removedTotal 首失效 / 无版权曲目'
            : '扫描完成：${_playlists.length} 个歌单，全部曲目可正常播放'),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? const Color(0xFF121214) : const Color(0xFFF2F4F7);

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        elevation: 0,
        centerTitle: true,
        foregroundColor: cs.onSurface,
        title: const Text('汽水音乐',
            style: TextStyle(
                fontSize: 16.5, fontWeight: FontWeight.w600, letterSpacing: 0.2)),
        actions: [
          IconButton(
            onPressed:
                (_loading || _scanning || _playlists.isEmpty) ? null : _rescanAll,
            icon: _scanning
                ? const SizedBox(
                    width: 17,
                    height: 17,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.manage_search_rounded, size: 20),
            tooltip: '重新扫描全部歌单',
          ),
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded, size: 20),
            tooltip: '刷新',
          ),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _load,
          child: _loading
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : (_user == null && _playlists.isEmpty)
                  ? _loggedOut(cs)
                  : _content(cs),
        ),
      ),
    );
  }

  Widget _loggedOut(ColorScheme cs) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 70, 20, 30),
      children: [
        Center(
          child: Container(
            width: 96,
            height: 96,
            decoration: BoxDecoration(
              color: const Color(0xFFFF2D55).withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(28),
            ),
            child: const Icon(Icons.queue_music_rounded,
                size: 46, color: Color(0xFFFF2D55)),
          ),
        ),
        const SizedBox(height: 22),
        Center(
          child: Text('登录后查看我的汽水歌单',
              style: TextStyle(
                  fontSize: 15,
                  color: cs.onSurfaceVariant,
                  fontWeight: FontWeight.w500)),
        ),
        const SizedBox(height: 34),
        SizedBox(
          height: 46,
          child: FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFFF2D55),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(23)),
            ),
            onPressed: _login,
            child: const Text('扫码登录汽水音乐',
                style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
          ),
        ),
      ],
    );
  }

  Widget _content(ColorScheme cs) {
    final u = _user ??
        const QishuiCarUser(nickname: '', avatar: '');
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 28),
      children: [
        // 账号卡（渐变 + 头像 + 歌单统计）
        Container(
          padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[
                const Color(0xFFFF2D55).withValues(alpha: 0.16),
                const Color(0xFFFF7A93).withValues(alpha: 0.06),
              ],
            ),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: const Color(0xFFFF2D55).withValues(alpha: 0.22),
              width: 1.2,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 50,
                height: 50,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFFFF7A93), Color(0xFFFF2D55)],
                  ),
                ),
                padding: const EdgeInsets.all(2),
                child: ClipOval(
                  child: u.avatar.isEmpty
                      ? const ColoredBox(
                          color: Color(0xFFFFF0F3),
                          child: Icon(Icons.person_rounded,
                              size: 26, color: Color(0xFFFF2D55)),
                        )
                      : Image.network(u.avatar,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const ColoredBox(
                                color: Color(0xFFFFF0F3),
                                child: Icon(Icons.person_rounded,
                                    size: 26, color: Color(0xFFFF2D55)),
                              )),
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      u.nickname.isEmpty ? '云端账号歌单' : u.nickname,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.1,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFF2D55).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Text(
                            '${_playlists.length} 个歌单',
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFFFF2D55),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (_syncedCount.isNotEmpty)
                          Text(
                            '已同步 ${_syncedCount.values.fold<int>(0, (a, b) => a + b)} 首',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: cs.onSurfaceVariant.withValues(alpha: 0.85),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _login,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  decoration: BoxDecoration(
                    color: cs.surface.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '切换',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        // 全部歌单标题
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text('全部歌单',
                style: TextStyle(
                    color: cs.onSurface,
                    fontSize: 21,
                    fontWeight: FontWeight.w800)),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: cs.onSurface.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text('${_playlists.length}',
                  style: TextStyle(
                      color: cs.onSurfaceVariant,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600)),
            ),
            const Spacer(),
            // 云端同步时间：跨设备时用来确认「拉到的是账号最新歌单」
            if (QishuiCar.instance.lastSyncAt != null && !_scanning)
              Text(
                '云端同步 ${_hm(QishuiCar.instance.lastSyncAt!)}',
                style: TextStyle(
                  fontSize: 10.5,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.75),
                ),
              ),
            const SizedBox(width: 8),
            // 重新扫描：登录后一次扫完所有歌单，清掉置灰失效曲目，
            // 并把结果同步进音乐库，首数与「我的歌单」保持一致。
            InkWell(
              onTap: _scanning ? null : _rescanAll,
              borderRadius: BorderRadius.circular(9),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF2D55)
                      .withValues(alpha: _scanning ? 0.06 : 0.10),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_scanning)
                      const SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.8,
                          color: Color(0xFFFF2D55),
                        ),
                      )
                    else
                      const Icon(Icons.radar_rounded,
                          size: 13, color: Color(0xFFFF2D55)),
                    const SizedBox(width: 4),
                    Text(
                      _scanning ? '$_scanDone/$_scanTotal' : '重新扫描',
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.2,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFFFF2D55)
                            .withValues(alpha: _scanning ? 0.7 : 1),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_playlists.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Text('还没有歌单，下拉可刷新',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 12.5, height: 1.7, color: cs.onSurfaceVariant)),
          )
        else
          for (var i = 0; i < _playlists.length; i++)
            TweenAnimationBuilder<double>(
              key: ValueKey(_playlists[i].id),
              tween: Tween(begin: 0, end: 1),
              duration: Duration(milliseconds: 260 + i * 22),
              curve: Curves.easeOutCubic,
              builder: (context, v, child) => Opacity(
                opacity: v.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(0, (1 - v) * 10),
                  child: child,
                ),
              ),
              child: _playlistRow(_playlists[i], cs),
            ),
      ],
    );
  }

  Widget _playlistRow(QishuiCarPlaylist p, ColorScheme cs) {
    final synced = _syncedCount[p.id] ?? 0;
    final added = _newCount[p.id] ?? 0;
    final scanned = _scanCount[p.id];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: cs.onSurface.withValues(alpha: 0.045),
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          splashColor: const Color(0xFFFF2D55).withValues(alpha: 0.07),
          highlightColor: const Color(0xFFFF2D55).withValues(alpha: 0.04),
          onTap: () => _open(p),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
            child: Row(
              children: [
                Hero(
                  tag: 'qs_pl_${p.id}',
                  child: _cover(p, 58),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 15,
                              height: 1.25,
                              letterSpacing: 0.1,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurface)),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Icon(Icons.queue_music_rounded,
                              size: 12,
                              color: cs.onSurfaceVariant.withValues(alpha: 0.7)),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              // 扫过的歌单显示「真实可播首数」：云端总数里
                              // 混着已下架 / 置灰曲目，不换掉永远和音乐库对不上。
                              scanned != null
                                  ? '$scanned 首 · 已校验'
                                  : (p.count > 0
                                      ? '${p.count} 首${synced > 0 && synced < p.count ? ' · 已同步 $synced' : ''}'
                                      : (synced > 0
                                          ? '已同步 $synced 首'
                                          : '未同步 · 点击加载')),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 11.5,
                                  color:
                                      cs.onSurfaceVariant.withValues(alpha: 0.85)),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (added > 0)
                  Container(
                    margin: const EdgeInsets.only(right: 6),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF2D55).withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Text('+$added',
                        style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFFFF2D55))),
                  ),
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: cs.onSurface.withValues(alpha: 0.05),
                  ),
                  child: Icon(Icons.play_arrow_rounded,
                      size: 17,
                      color: cs.onSurfaceVariant.withValues(alpha: 0.75)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 封面：汽水 CDN 需要签名，取不到时用首字渐变占位。
  Widget _cover(QishuiCarPlaylist p, double size) {
    final palette = [
      const Color(0xFFFF2D55),
      const Color(0xFFFF6B35),
      const Color(0xFF7A5AF8),
      const Color(0xFF2D9CDB),
      const Color(0xFF17A673),
    ];
    final c = palette[p.name.hashCode.abs() % palette.length];
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c.withValues(alpha: 0.85), c.withValues(alpha: 0.45)],
        ),
        borderRadius: BorderRadius.circular(14),
      ),
      alignment: Alignment.center,
      child: Text(
        p.name.isEmpty ? '♪' : p.name.characters.first,
        style: const TextStyle(
            fontSize: 20, fontWeight: FontWeight.w700, color: Colors.white),
      ),
    );
    final url = p.cover;
    if (url.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Image.network(
        url,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => fallback,
        loadingBuilder: (ctx, child, progress) =>
            progress == null ? child : fallback,
      ),
    );
  }
}

/// 汽水歌单详情：苹果音乐风格（大封面 + 渐变 + 胶囊播放 + 悬浮返回）。
class QishuiPlaylistPage extends StatefulWidget {
  const QishuiPlaylistPage({super.key, required this.playlist});

  final QishuiCarPlaylist playlist;

  @override
  State<QishuiPlaylistPage> createState() => _QishuiPlaylistPageState();
}

class _QishuiPlaylistPageState extends State<QishuiPlaylistPage> {
  static const _pageSize = 100;
  static const _bg = Color(0xFF0D1012);
  static const _accent = Color(0xFFFF2D55);

  final ScrollController _scroll = ScrollController();
  final List<QishuiCarSong> _songs = [];
  bool _loading = true;
  bool _hasMore = true;
  int _added = 0;
  String _playingId = '';
  String? _heroCover;

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }



  /// 每首歌各档真实字节（/lx/probe 批量带回，下载页零网络直接用）
  final Map<String, Map<String, int>> _sizesOf = {};

  /// 本次探测「确认可播」的曲目 id。
  /// 用来把 dead 集合里已经恢复版权的歌重新放出来，不然一首歌失效过一次
  /// 就永远被当成失效，歌单只会越来越少。
  final Set<String> _aliveIds = <String>{};

  /// 同步完成后校验版权：官方链接失效 / 无版权 / 已下架的曲目直接从列表里
  /// 摘掉（返回被摘掉的 id 集合，供调用方持久化为 dead，重开不再当作新增），
  /// 顺便把每首的真实字节缓存下来（下载页不再发一次网络请求）。
  Future<Set<String>> _pruneUnplayable() async {
    final ids = _songs.map((e) => e.id).toList();
    if (ids.isEmpty) return const <String>{};
    final dead = <String>{};
    _aliveIds.clear();
    // 3 路并发探测：700 首按 50 一批本来要 14 次串行往返，
    // 现在只要 5 轮，尾部的「正在校验版权」不再拖几十秒。
    final chunks = <List<String>>[
      for (var i = 0; i < ids.length; i += 50)
        ids.sublist(i, (i + 50).clamp(0, ids.length)),
    ];
    var cursor = 0;
    Future<void> worker() async {
      while (cursor < chunks.length) {
        final chunk = chunks[cursor++];
        try {
          final r = await GuaziApi.instance.probeQishui(chunk);
          r.forEach((id, v) {
            if (!v.ok) {
              dead.add(id);
            } else {
              _aliveIds.add(id);
              if (v.sizes.isNotEmpty) _sizesOf[id] = v.sizes;
            }
          });
        } catch (_) {}
      }
    }

    await Future.wait(List.generate(3, (_) => worker()));
    if (!mounted) return dead;
    if (!mounted) return dead;
    // 防御：若探测把整单都判成无效（多为探测接口临时不可用 / 断网），
    // 不做清理，避免把整个歌单误删。
    if (dead.isNotEmpty && dead.length >= ids.length) {
      debugPrint('[qishui] 版权探测疑似整体失败，跳过本次清理');
      return const <String>{};
    }
    if (dead.isEmpty) {
      setState(() {});
      return dead;
    }
    setState(() {
      _songs.removeWhere((s) => dead.contains(s.id));
    });
    debugPrint('[qishui] 已从歌单移除无版权/失效曲目 ${dead.length} 首');
    return dead;
  }

  /// 一次把整个歌单读完（与首页场景歌单一致）：首屏先出 100 首，随后持续补齐。
  ///
  /// 修复：按 id 去重避免重复页把列表撑爆；「新增」只算「上次同步后真多出来的歌」，
  /// 已下架/无版权（被 _pruneUnplayable 摘掉的）记为 dead，重开歌单不再被当成
  /// 「新增 N 首」反复跳动；空页或整页都重复时立刻收尾，进度显示不再异常。
  Future<void> _loadAll() async {
    final prefs = await SharedPreferences.getInstance();
    final id = widget.playlist.id;
    final prev = (prefs.getStringList('qishui.pl.ids.$id'))?.toSet() ?? <String>{};
    final dead = (prefs.getStringList('qishui.pl.dead.$id'))?.toSet() ?? <String>{};
    final seen = <String>{};
    final addedIds = <String>{};
    final pages = <int, List<QishuiCarSong>>{};
    final moreFlags = <int, bool>{};

    // ① 上次的全量曲目先落地：进页面就有完整列表可点，0 网络等待。
    //    后台再拉一次服务端整单刷新，用户完全感知不到「加载中」。
    final cached = prefs.getString('qishui.pl.cache.$id');
    if (cached != null && cached.isNotEmpty && mounted) {
      try {
        final raw = jsonDecode(cached) as List;
        final list = raw
            .whereType<Map>()
            .map((e) => QishuiCarSong.fromMap(e.cast<String, dynamic>()))
            .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
            // 上次已判定失效 / 无版权的曲目不再露出来：缓存是旧的，
            // 不筛的话重进歌单又看到一屏点不动的灰歌。
            .where((e) => !dead.contains(e.id))
            .toList();
        if (list.isNotEmpty) {
          setState(() {
            _songs
              ..clear()
              ..addAll(list);
            _loading = false;
            _hasMore = true;
            if (_heroCover == null && widget.playlist.cover.isNotEmpty) {
              _heroCover = widget.playlist.cover;
            }
          });
          _warmBatch(list);
        }
      } catch (_) {}
    }

    // ② 服务端整单一次返回（内部 6 路并发 + 10 分钟结果缓存）。
    //    774 首从「13 秒逐页加载」变成一次请求约 1~5 秒（再进 0.2 秒）。
    final all = await QishuiCar.instance.playlistTracksAll(
      id,
      ownerId: widget.playlist.ownerId,
      total: widget.playlist.count,
    );
    if (all.ok) {
      if (!mounted) return;
      final dedup = <QishuiCarSong>[];
      for (final s in all.items) {
        if (!seen.add(s.id)) continue;
        dedup.add(s);
        if (!prev.contains(s.id) && !dead.contains(s.id)) addedIds.add(s.id);
      }
      setState(() {
        _songs
          ..clear()
          ..addAll(dedup);
        _loading = false;
        _hasMore = false;
      });
      _warmBatch(dedup);
      await _finishLoad(prefs, id, dead, addedIds);
      return;
    }
    // ③ 老网关 / 整单接口失败：退回「首屏 + 6 路并发分页」兜底。

    void merge() {
      final ordered = pages.keys.toList()..sort();
      final out = <QishuiCarSong>[];
      final nowSeen = <String>{};
      for (final off in ordered) {
        for (final s in pages[off]!) {
          if (!nowSeen.add(s.id)) continue;
          out.add(s);
        }
      }
      if (!mounted) return;
      setState(() {
        _songs
          ..clear()
          ..addAll(out);
        _hasMore = moreFlags.values.any((e) => e);
      });
    }

    QishuiCarSong? take(QishuiCarSong s) {
      if (!seen.add(s.id)) return null;
      if (!prev.contains(s.id) && !dead.contains(s.id)) addedIds.add(s.id);
      return s;
    }

    // ① 第一页先到先显示：1 秒内就能看到曲目、可以直接点播，
    //    不再等整单 700+ 首都拉完（以前要干等 10~20 秒）。
    try {
      final r = await QishuiCar.instance.playlistTracksPage(
        id,
        ownerId: widget.playlist.ownerId,
        limit: _pageSize,
        offset: 0,
      );
      pages[0] = r.items.map(take).whereType<QishuiCarSong>().toList();
      moreFlags[0] = r.hasMore;
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (_heroCover == null && widget.playlist.cover.isNotEmpty) {
          _heroCover = widget.playlist.cover;
        }
      });
      merge();
      if (!r.hasMore) {
        await _finishLoad(prefs, id, dead, addedIds);
        return;
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _hasMore = false;
      });
      return;
    }

    // ② 其余分页并发拉（6 路）：车机接口单页上限 100 首、每页约 1 秒，
    //    串行 8 页就是 8~20 秒；并发后整体只受最慢那一页限制。
    final total = widget.playlist.count;
    if (total <= _pageSize) {
      // 未知总量（外部歌单 / 老数据）：退回串行翻页，宁慢也不漏歌
      var off = _pageSize;
      while (off < 5000) {
        try {
          final r = await QishuiCar.instance.playlistTracksPage(
            id,
            ownerId: widget.playlist.ownerId,
            limit: _pageSize,
            offset: off,
          );
          if (r.items.isEmpty) break;
          pages[off] = r.items.map(take).whereType<QishuiCarSong>().toList();
          moreFlags[off] = r.hasMore;
          merge();
          if (!r.hasMore) break;
        } catch (_) {
          break;
        }
        off += _pageSize;
      }
      await _finishLoad(prefs, id, dead, addedIds);
      return;
    }
    final targetPages = ((total + _pageSize - 1) ~/ _pageSize).clamp(2, 50);
    final offsets = <int>[
      for (var i = 1; i < targetPages; i++) i * _pageSize,
    ];
    var cursor = 0;
    // 已知的「最后一页」offset：比它更远的页不用再请求（并行页乱序回来时
    // 不能直接停掉整个池子，否则会漏掉还在排队的前几页）。
    var lastOffset = 1 << 30;
    Future<void> worker() async {
      while (true) {
        final i = cursor++;
        if (i >= offsets.length) return;
        final off = offsets[i];
        if (off > lastOffset) return;
        try {
          final r = await QishuiCar.instance.playlistTracksPage(
            id,
            ownerId: widget.playlist.ownerId,
            limit: _pageSize,
            offset: off,
          );
          if (!mounted) return;
          if (r.items.isEmpty) {
            // 越界了：这条线到此为止，别的页继续
            if (off < lastOffset) lastOffset = off;
            return;
          }
          pages[off] = r.items.map(take).whereType<QishuiCarSong>().toList();
          moreFlags[off] = r.hasMore;
          if (!r.hasMore && off < lastOffset) lastOffset = off;
          merge();
        } catch (_) {}
      }
    }

    await Future.wait(List.generate(6, (_) => worker()));
    await _finishLoad(prefs, id, dead, addedIds);
  }

  /// 批量预热前 16 首的播放直链：服务端并发解析写缓存，
  /// 用户点这些歌时 /lx/url 直接命中，播放页不再现场拉歌曲。
  void _warmBatch(List<QishuiCarSong> songs) {
    if (songs.isEmpty) return;
    try {
      final ids = songs.take(16).map((e) => e.id).toList();
      final q = context.read<PlayerService>().quality;
      unawaited(GuaziApi.instance.warmQueue(ids, quality: q));
    } catch (_) {}
  }

  /// 全量落地后的收尾：校验版权、落盘歌单 id 列表与新增计数。
  Future<void> _finishLoad(
    SharedPreferences prefs,
    String id,
    Set<String> dead,
    Set<String> addedIds,
  ) async {
    if (!mounted) return;
    setState(() {
      _loading = false;
      _hasMore = false;
      _added = addedIds.length;
    });
    // 版权校验放到首屏之后：别和列表加载抢连接
    final removed = await _pruneUnplayable();
    if (!mounted) return;
    // 已恢复的曲目从黑名单里放出来，避免「失效过一次就永久消失」。
    final nowDead = <String>{...dead, ...removed}..removeAll(_aliveIds);
    if (removed.isNotEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text('已移除 ${removed.length} 首失效 / 无版权曲目'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
    await prefs.setStringList('qishui.pl.ids.$id', _songs.map((e) => e.id).toList());
    await prefs.setInt('qishui.pl.count.$id', _songs.length);
    // 全量曲目落本地缓存：下次进这个歌单先秒显，再后台刷新
    try {
      final snap = _songs
          .take(900)
          .map((e) => <String, dynamic>{
                'id': e.id,
                'name': e.name,
                'artist': e.artist,
                'album': e.album,
                'cover': e.cover,
                'duration': e.durationMs,
              })
          .toList();
      await prefs.setString('qishui.pl.cache.$id', jsonEncode(snap));
    } catch (_) {}
    await prefs.setInt('qishui.pl.new.$id', addedIds.length);
    await prefs.setStringList('qishui.pl.dead.$id', nowDead.toList());
  }

  Future<void> _play(QishuiCarSong s, {bool queueAll = true}) async {
    final player = context.read<PlayerService>();
    // 点的是当前正在播的歌：直接回到播放页，不重新开始
    if (player.current?.uid == 'qishui_car:${s.id}') {
      await Navigator.of(context).push(phonePlayerRoute<void>());
      return;
    }
    setState(() => _playingId = s.id);
    // 点的是列表靠后的歌（不在批量预热范围）：立刻补一次单首预热，
    // 取流和预热并行跑，不等它回包。
    try {
      final q = context.read<PlayerService>().quality;
      unawaited(GuaziApi.instance.warmQueue([s.id], quality: q));
    } catch (_) {}
    try {
      final src = _playSource;
      final track = MusicTrack(
        id: s.id,
        source: src,
        title: s.name,
        artist: s.artist,
        album: s.album,
        cover: s.cover.isEmpty ? null : s.cover,
        duration:
            s.durationMs > 0 ? Duration(milliseconds: s.durationMs) : null,
        extra: {
          if (_sizesOf[s.id] != null) 'sizes': _sizesOf[s.id],
        },
      );
      // 不再「先取一次流、再交给 playTrack」：那是两次串行等待，
      // 点下去要等网关回包才跳页。现在直接起播、同时把播放页推出来，
      // 取流在播放页里并行转（与歌单页 / 搜索页的表现一致）。
      final opening = player.playTrack(
        track,
        queue: queueAll ? _queue : null,
      );
      if (mounted) unawaited(Navigator.of(context).push(phonePlayerRoute<void>()));
      await opening;
    } finally {
      if (mounted) setState(() => _playingId = '');
    }
  }

  /// 播放源：能走原版汽水插件就走插件（与原版播放一致），否则退回车机直链。
  String get _playSource {
    try {
      final m = context.read<PluginManager>();
      if (m.pluginForSource('sd') != null) return 'sd';
      if (m.pluginForSource('sd2') != null) return 'sd2';
      if (m.pluginForSource('sd3') != null) return 'sd3';
    } catch (_) {}
    return 'qishui_car';
  }

  /// 歌单曲目 → 播放队列（整单连续播放，播完自动下一首）
  List<MusicTrack> get _queue => _songs
      .map((s) => MusicTrack(
            id: s.id,
            source: _playSource,
            title: s.name,
            artist: s.artist,
            album: s.album,
            cover: s.cover.isEmpty ? null : s.cover,
            duration:
                s.durationMs > 0 ? Duration(milliseconds: s.durationMs) : null,
            extra: {
              if (_sizesOf[s.id] != null) 'sizes': _sizesOf[s.id],
            },
          ))
      .toList();

  Future<void> _playAll() async {
    if (_songs.isEmpty) return;
    await _play(_songs.first, queueAll: true);
  }

  void _shuffle() {
    if (_songs.isEmpty) return;
    final i = DateTime.now().millisecondsSinceEpoch % _songs.length;
    _play(_songs[i], queueAll: true);
  }

  @override
  Widget build(BuildContext context) {
    final playing = context.watch<PlayerService>().current?.uid;

    return Scaffold(
      backgroundColor: _bg,
      body: Stack(
        children: [
          CustomScrollView(
            controller: _scroll,
            slivers: [
              SliverToBoxAdapter(child: _header()),
              if (_loading)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 40),
                    child: Center(
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white54),
                    ),
                  ),
                )
              else if (_songs.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 40),
                    child: Center(
                      child: Text('没有取到歌曲',
                          style: TextStyle(
                              fontSize: 13, color: Colors.white54)),
                    ),
                  ),
                )
              else
                SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, i) {
                      if (i >= _songs.length) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(vertical: 18),
                          child: Center(
                            child: SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 1.8, color: Colors.white38),
                            ),
                          ),
                        );
                      }
                      final s = _songs[i];
                      final current = playing == 'qishui_car:${s.id}';
                      return _songRow(s, current);
                    },
                    childCount: _songs.length + (_hasMore ? 1 : 0),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 30)),
            ],
          ),
          // 悬浮返回按钮（苹果风圆形毛玻璃）
          Positioned(
            left: 12,
            top: MediaQuery.of(context).padding.top + 6,
            child: _circleButton(
              icon: Icons.arrow_back_ios_new_rounded,
              onTap: () => Navigator.of(context).pop(),
              size: 38,
            ),
          ),
        ],
      ),
    );
  }

  /// 收藏到「我的歌单」：把汽水歌单连同已加载曲目存进音乐库。
  Future<void> _saveToLibrary() async {
    if (_songs.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('歌曲还没加载完，稍后再试')),
      );
      return;
    }
    final library = context.read<LibraryStore>();
    final tracks = _songs
        .map((s) => MusicTrack(
              id: s.id,
              source: 'qishui_car',
              title: s.name,
              artist: s.artist,
              album: s.album,
              cover: s.cover.isEmpty ? null : s.cover,
              duration:
                  s.durationMs > 0 ? Duration(milliseconds: s.durationMs) : null,
              // 汽水歌单曲目永久标记：加入音乐库后音质页固定汽水三档。
              extra: const {'qishui': true},
            ))
        .toList();
    final sheet = MusicSheet(
      id: 'qishui_car:${widget.playlist.id}',
      title: widget.playlist.name,
      author: '汽水音乐',
      cover: widget.playlist.cover.isEmpty ? null : widget.playlist.cover,
      tracks: tracks,
      source: 'qishui_car',
    );
    await library.addSheet(sheet);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已收藏到我的歌单（${tracks.length} 首）')),
    );
  }

  Widget _circleButton({
    required IconData icon,
    required VoidCallback onTap,
    double size = 44,
  }) {
    return ClipOval(
      child: Material(
        color: Colors.white.withValues(alpha: 0.16),
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(icon, size: size * 0.42, color: Colors.white),
          ),
        ),
      ),
    );
  }

  Widget _header() {
    final name = widget.playlist.name;
    return Stack(
      children: [
        // 背景封面 + 渐隐
        Positioned.fill(
          child: _heroCover == null
              ? Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xFF2A2F36), _bg],
                    ),
                  ),
                )
              : Image.network(
                  _heroCover!,
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                  errorBuilder: (_, __, ___) => const SizedBox(),
                ),
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  _bg.withValues(alpha: 0.35),
                  _bg.withValues(alpha: 0.55),
                  _bg.withValues(alpha: 0.92),
                  _bg,
                ],
                stops: const [0, 0.35, 0.72, 1],
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(24, MediaQuery.of(context).padding.top + 60, 24, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Hero(
                tag: 'qs_pl_${widget.playlist.id}',
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: SizedBox(
                    width: 168,
                    height: 168,
                    child: _heroCover == null
                        ? _coverFallback(widget.playlist.name)
                        : Image.network(_heroCover!,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) =>
                                _coverFallback(widget.playlist.name)),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                name,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 23,
                  height: 1.25,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _loading
                    ? '正在同步…'
                    : '${_songs.length}${widget.playlist.count > 0 ? ' / ${widget.playlist.count}' : ''} 首歌曲${_hasMore ? ' · 加载中' : ''}',
                style: TextStyle(
                    fontSize: 12.5, color: Colors.white.withValues(alpha: 0.6)),
              ),
              if (_added > 0) ...[
                const SizedBox(height: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: _accent.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text('新增 $_added 首',
                      style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFFF7A93))),
                ),
              ],
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _circleButton(icon: Icons.shuffle_rounded, onTap: _shuffle),
                  const SizedBox(width: 12),
                  SizedBox(
                    height: 46,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(horizontal: 26),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(23)),
                      ),
                      onPressed: _loading ? null : _playAll,
                      icon: const Icon(Icons.play_arrow_rounded, size: 22),
                      label: const Text('播放',
                          style: TextStyle(
                              fontSize: 15, fontWeight: FontWeight.w600)),
                    ),
                  ),
                  const SizedBox(width: 12),
                  _circleButton(
                    icon: Icons.bookmark_border_rounded,
                    onTap: _saveToLibrary,
                  ),
                  const SizedBox(width: 12),
                  _circleButton(
                    icon: Icons.more_horiz_rounded,
                    onTap: () => ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('$name · ${_songs.length} 首')),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ],
    );
  }

  Widget _coverFallback(String name) {
    final palette = [
      const Color(0xFFFF2D55),
      const Color(0xFFFF6B35),
      const Color(0xFF7A5AF8),
      const Color(0xFF2D9CDB),
      const Color(0xFF17A673),
    ];
    final c = palette[name.hashCode.abs() % palette.length];
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c.withValues(alpha: 0.9), c.withValues(alpha: 0.5)],
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        name.isEmpty ? '♪' : name.characters.first,
        style: const TextStyle(
            fontSize: 60, fontWeight: FontWeight.w700, color: Colors.white),
      ),
    );
  }

  Widget _songRow(QishuiCarSong s, bool current) {
    return InkWell(
      onTap: () => _play(s),
      child: Container(
        color: current ? Colors.white.withValues(alpha: 0.05) : null,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: SizedBox(
                width: 46,
                height: 46,
                child: s.cover.isEmpty
                    ? _songCoverFallback(s.name)
                    : Image.network(s.cover,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            _songCoverFallback(s.name),
                        loadingBuilder: (c, child, p) =>
                            p == null ? child : _songCoverFallback(s.name)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: current ? FontWeight.w600 : FontWeight.w500,
                      color: current ? _accent : Colors.white,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    s.artist.isEmpty ? s.album : s.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12,
                        color: Colors.white.withValues(alpha: 0.5)),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _playingId == s.id
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white54),
                  )
                : Icon(
                    current
                        ? Icons.graphic_eq_rounded
                        : Icons.more_horiz_rounded,
                    size: 20,
                    color: Colors.white.withValues(alpha: 0.45),
                  ),
          ],
        ),
      ),
    );
  }

  Widget _songCoverFallback(String name) {
    final palette = [
      const Color(0xFFFF2D55),
      const Color(0xFFFF6B35),
      const Color(0xFF7A5AF8),
      const Color(0xFF2D9CDB),
      const Color(0xFF17A673),
    ];
    final c = palette[name.hashCode.abs() % palette.length];
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c.withValues(alpha: 0.8), c.withValues(alpha: 0.4)],
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        name.isEmpty ? '♪' : name.characters.first,
        style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: Colors.white),
      ),
    );
  }
}

/// 汽水车机音质 → App 统一音质档位（与插件源共用一套文案）。
String qishuiQualityKey(String quality) {
  switch (quality) {
    case 'high':
      return '320k';
    case 'lossless':
      return 'flac';
    case 'hires':
      return 'hires';
    case 'standard':
      return '128k';
    default:
      return quality.isEmpty ? '' : quality;
  }
}

/// 汽水车机音质 → 文案（对齐汽水 App 的官方叫法）。
String qishuiQualityLabel(String quality) {
  switch (quality) {
    case 'high':
      return '高品';
    case 'lossless':
      return '无损';
    case 'hires':
      return '录音室';
    case 'standard':
      return '标准';
    default:
      return quality.isEmpty ? '音质识别中' : quality;
  }
}
