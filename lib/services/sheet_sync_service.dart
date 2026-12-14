import 'dart:async';

import '../models/music_sheet.dart';
import '../plugins/plugin_manager.dart';
import 'library_store.dart';
import 'license_service.dart';

/// 已导入歌单的后台自动同步。
///
/// 以前只有「点进歌单详情页」才会拉一次平台最新列表，所以列表页看到的
/// 永远是导入那一刻的旧数据，新歌必须手动点进去才发现。这里在启动后
/// 静默把所有在线歌单同步一遍，列表页直接就是最新的。
class SheetSyncService {
  SheetSyncService._();
  static final SheetSyncService instance = SheetSyncService._();

  bool _running = false;
  DateTime _lastRun = DateTime.fromMillisecondsSinceEpoch(0);

  /// 上次同步完成时间（列表页可用来显示「刚刚同步」）。
  DateTime get lastRun => _lastRun;

  /// 同步全部在线歌单。[force] 为 true 时忽略 3 分钟节流（手动下拉刷新）。
  Future<void> syncAll(
    PluginManager manager,
    LibraryStore library, {
    bool force = false,
  }) async {
    if (_running) return;
    if (!LicenseService.instance.premium) return;
    if (!force &&
        DateTime.now().difference(_lastRun) < const Duration(minutes: 3)) {
      return;
    }
    _running = true;
    _lastRun = DateTime.now();
    try {
      final snapshot = List<MusicSheet>.from(library.sheets);
      for (final s in snapshot) {
        final src = s.source.trim();
        if (src.isEmpty || src == 'local' || src == 'auto') continue;
        if (s.tracks.isEmpty) continue;
        if (!_syncable(manager, src)) continue;
        try {
          // 单首 8 秒上限，串行跑：后台任务，绝不阻塞 UI / 播放。
          final fresh = await _fetch(manager, s)
              .timeout(const Duration(seconds: 8), onTimeout: () => null);
          if (fresh == null || fresh.tracks.isEmpty) continue;
          // 明显变少（限流 / 只回了部分页）不覆盖，避免同步一次掉歌。
          if (fresh.tracks.length + 8 < s.tracks.length) continue;
          if (_same(s, fresh)) continue;
          await library.addSheet(
            MusicSheet(
              id: s.id,
              title: fresh.title.trim().isEmpty ? s.title : fresh.title,
              author: fresh.author.trim().isEmpty ? s.author : fresh.author,
              cover: (fresh.cover ?? '').isEmpty ? s.cover : fresh.cover,
              source: s.source,
              tracks: fresh.tracks,
            ),
            fromSync: true,
          );
        } catch (_) {
          // 单个歌单失败不影响其他歌单
        }
      }
    } finally {
      _running = false;
    }
  }

  bool _syncable(PluginManager manager, String src) {
    try {
      if (manager.searchableSources.any((e) => e.id == src)) return true;
      return manager.customPlugins.any(
        (e) => e.id == src || src.startsWith('${e.id}:'),
      );
    } catch (_) {
      return false;
    }
  }

  Future<MusicSheet?> _fetch(PluginManager manager, MusicSheet s) async {
    final id = s.id.trim();
    if (id.isEmpty) return null;

    // QQ 歌单有公开直连接口，一次拉完。
    if (s.source.trim() == 'tx') {
      final tid = RegExp(r'^(?:tx-)?(\d+)$').firstMatch(id)?.group(1);
      if (tid != null) {
        try {
          final r = await manager.importQqSheet(int.parse(tid));
          if (r != null && r.tracks.isNotEmpty) return r;
        } catch (_) {}
      }
    }

    final numeric = RegExp(r'^\d+$').hasMatch(id);
    var input = id;
    if (numeric) {
      input = switch (s.source) {
        'wy' => 'https://music.163.com/#/playlist?id=$id',
        'kg' => 'https://www.kugou.com/yy/special/single/$id.html',
        _ => id,
      };
    }
    try {
      final direct = await manager.importSheet(input, pluginId: s.source);
      if (direct.tracks.isNotEmpty) return direct;
    } catch (_) {}
    try {
      final auto = await manager.importSheet(input);
      if (auto.tracks.isNotEmpty) return auto;
    } catch (_) {}
    return null;
  }

  bool _same(MusicSheet a, MusicSheet b) {
    if (a.tracks.length != b.tracks.length) return false;
    if ((a.cover ?? '').isEmpty && (b.cover ?? '').isNotEmpty) return false;
    for (var i = 0; i < b.tracks.length; i++) {
      if (a.tracks[i].uid != b.tracks[i].uid) return false;
    }
    return true;
  }
}
