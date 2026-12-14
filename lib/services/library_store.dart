import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_sheet.dart';
import '../models/music_track.dart';

/// 收藏、最近播放与导入的歌单（本地持久化）。
///
/// 存储读写全部做了降级保护：某个键损坏或存储不可用时，只丢对应数据，
/// 不会影响启动，也不会把异常抛到界面上（之前点歌单会弹一堆 PlatformException）。
class LibraryStore extends ChangeNotifier {
  LibraryStore() {
    current = this;
  }

  /// 全局实例（媒体通知等没有 UI 上下文的场景要用）。
  static LibraryStore? current;

  static const _favoritesKey = 'library.favorites';
  static const _recentKey = 'library.recent';
  static const _sheetsKey = 'library.sheets';

  /// 用户主动「从我的歌单移除」过的歌单（source|title）。
  /// 只删 id 不够：跨设备同步 / 汽水重扫会再生成一个新 id 的同名歌单，
  /// 表现为「删掉又重复出现」。这里留墓碑，同步路径一律跳过。
  static const _removedKey = 'library.removedSheets';

  /// 用户主动「取消收藏」过的歌曲墓碑（`uid:xxx` / `song:歌名|歌手`）。
  ///
  /// 为什么必须有它：跨设备同步的 push 在服务端是**并集**合并（防止另一台
  /// 设备只持部分数据时被抹掉），pull 又会把云端整份合并回本地。只删本地
  /// 的话，下一次冷启动 pull 就把这首原样补回来 —— 表现就是「取消收藏，
  /// 重启后又是已收藏」。这里记下删除意图，随 push 上报，服务端按墓碑剔除。
  static const _removedFavKey = 'library.removedFavorites';

  /// 墓碑上限与有效期：留最近 2000 条、180 天，避免无限增长。
  static const int _favTombMax = 2000;
  static const int _favTombTtlMs = 180 * 24 * 3600 * 1000;

  /// 文件备份与 prefs 各自记录写入时间戳，启动时取较新者。
  /// prefs 在 Android 上是异步写盘，导入歌单后立刻退出进程会丢写，
  /// 只靠「键缺失才恢复」兜不住（键还在，内容却是旧的）。
  static const _savedAtKey = 'library.savedAt';

  final List<MusicTrack> _favorites = [];
  final List<MusicTrack> _recent = [];
  final List<MusicSheet> _sheets = [];
  final Set<String> _removedKeys = <String>{};
  final Map<String, int> _removedFav = <String, int>{};

  List<MusicTrack> get favorites => List.unmodifiable(_favorites);
  List<MusicTrack> get recent => List.unmodifiable(_recent);
  List<MusicSheet> get sheets => List.unmodifiable(_sheets);

  SharedPreferences? _prefs;

  /// 启动加载完成前，任何写入都必须等待 —— 否则空列表会把已有数据覆盖掉，
  /// 这正是「重启后收藏 / 歌单 / 最近播放全消失」的根源。
  Completer<void> _loadGate = Completer<void>();

  /// 私有目录里的整份备份：SharedPreferences 丢失/损坏时用来恢复。
  Future<File?> _backupFile() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return File('${dir.path}/miu_library.json');
    } catch (e) {
      debugPrint('获取备份目录失败：$e');
      return null;
    }
  }

  Future<void> _writeBackup() async {
    try {
      // load 完成前内存为空属于「空读」，绝不能覆盖备份；
      // load 完成后即使三个列表都为空（用户主动清空），也要如实写空备份，
      // 否则下次键丢失时会把旧收藏 / 歌单恢复回来。
      if (!_loadGate.isCompleted &&
          _favorites.isEmpty &&
          _recent.isEmpty &&
          _sheets.isEmpty) {
        return;
      }
      final file = await _backupFile();
      if (file == null) return;
      if (await file.exists()) {
        // 保留上一份历史备份，误清空时还能回退一层
        final prev = File('${file.path}.prev');
        try {
          await file.copy(prev.path);
        } catch (_) {}
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      // flush: true 强制刷盘：导入歌单后马上杀进程也不丢
      await file.writeAsString(
        jsonEncode(
          _sanitize({
            'savedAt': now,
            'favorites': _favorites.map((e) => e.toJson()).toList(),
            'recent': _recent.map((e) => e.toJson()).toList(),
            'sheets': _sheets.map((e) => e.toJson()).toList(),
            'removedSheets': _removedKeys.toList(),
            'removedFavorites': _favTombRaw(),
          }),
        ),
        flush: true,
      );
      // prefs 侧同步记下这次写入时间，供下次启动判断谁更新
      final prefs = await _instance();
      await prefs?.setString(_savedAtKey, '$now');
    } catch (e) {
      debugPrint('写备份失败：$e');
    }
  }

  /// 备份文件比 prefs 新时，说明上次 prefs 没落盘，按备份整体恢复。
  Future<void> _preferNewerBackup(SharedPreferences prefs) async {
    try {
      final file = await _backupFile();
      if (file == null || !await file.exists()) return;
      final data = jsonDecode(await file.readAsString());
      if (data is! Map) return;
      final rawAt = data['savedAt'];
      final backupAt = rawAt is num ? rawAt.toInt() : 0;
      if (backupAt <= 0) return;
      final prefsAt = int.tryParse(prefs.getString(_savedAtKey) ?? '') ?? 0;
      if (backupAt <= prefsAt) return;
      final fav = _tracksOf(data['favorites']);
      final rec = _tracksOf(data['recent']);
      final sh = _sheetsOf(data['sheets']);
      final removed = data['removedSheets'];
      if (removed is List) {
        _removedKeys
          ..clear()
          ..addAll(removed.map((e) => '$e').where((e) => e.isNotEmpty));
      }
      _adoptFavTombs(data['removedFavorites']);
      // 备份里没有任何东西时不动内存，避免把正常数据清掉
      if (fav.isEmpty && rec.isEmpty && sh.isEmpty) return;
      _favorites
        ..clear()
        ..addAll(fav.where((t) => !_isFavTombstoned(t)));
      _recent
        ..clear()
        ..addAll(rec);
      _sheets
        ..clear()
        ..addAll(sh);
      debugPrint(
        '备份较新，按备份恢复：${_favorites.length}/${_recent.length}/${_sheets.length}',
      );
      notifyListeners();
      await _persistAll();
    } catch (e) {
      debugPrint('比较备份时间失败：$e');
    }
  }

  List<MusicTrack> _tracksOf(Object? raw) {
    if (raw is! List) return const [];
    final out = <MusicTrack>[];
    for (final item in raw) {
      if (item is! Map) continue;
      try {
        out.add(MusicTrack.fromJson(item.cast<String, dynamic>()));
      } catch (_) {}
    }
    return out;
  }

  List<MusicSheet> _sheetsOf(Object? raw) {
    if (raw is! List) return const [];
    final out = <MusicSheet>[];
    for (final item in raw) {
      if (item is! Map) continue;
      try {
        out.add(
          normalizeSheetCover(
            MusicSheet.fromJson(item.cast<String, dynamic>()),
          ),
        );
      } catch (_) {}
    }
    return out;
  }

  /// load() 是否真的从存储读到了数据（用于区分「真的没数据」与「偶发空读」）。
  bool _loadedFromStorage = false;

  /// 内存改动计数：load 期间用户若已收藏/取消收藏，加载结束时不能再整体覆盖。
  int _mutations = 0;

  /// prefs 键缺失（损坏 / 被清 / 瞬时空读）时，按列表从文件备份恢复。
  /// 注意：prefs 里「存在但为空」的列表视为用户主动清空，不恢复。
  Future<void> _restoreFromBackupIfEmpty(Set<String> missingKeys) async {
    if (missingKeys.isEmpty) return;
    var restored = false;
    try {
      final file = await _backupFile();
      if (file == null || !await file.exists()) return;
      final data = jsonDecode(await file.readAsString());
      if (data is! Map) return;
      if (missingKeys.contains(_favoritesKey) && _favorites.isEmpty) {
        final fav = data['favorites'];
        if (fav is List && fav.isNotEmpty) {
          _favorites.addAll(
            fav.whereType<Map>().map(
              (e) => MusicTrack.fromJson(e.cast<String, dynamic>()),
            ),
          );
          restored = true;
        }
      }
      if (missingKeys.contains(_recentKey) && _recent.isEmpty) {
        final rec = data['recent'];
        if (rec is List && rec.isNotEmpty) {
          _recent.addAll(
            rec.whereType<Map>().map(
              (e) => MusicTrack.fromJson(e.cast<String, dynamic>()),
            ),
          );
          restored = true;
        }
      }
      if (missingKeys.contains(_sheetsKey) && _sheets.isEmpty) {
        final sh = data['sheets'];
        if (sh is List && sh.isNotEmpty) {
          for (final item in sh.whereType<Map>()) {
            try {
              _sheets.add(MusicSheet.fromJson(item.cast<String, dynamic>()));
              restored = true;
            } catch (_) {}
          }
        }
      }
      if (restored) {
        debugPrint(
          '已从文件备份恢复音乐库（键缺失）：${_favorites.length}/${_recent.length}/${_sheets.length}',
        );
        notifyListeners();
        await _persistAll();
      }
    } catch (e) {
      debugPrint('读取备份失败：$e');
    }
  }

  /// 整份替换（备份恢复用）：写入前同样受门控保护。
  Future<void> replaceAll({
    List<MusicTrack>? favorites,
    List<MusicTrack>? recent,
    List<MusicSheet>? sheets,
  }) async {
    if (!_loadGate.isCompleted) await _loadGate.future;
    if (favorites != null) {
      _favorites
        ..clear()
        ..addAll(favorites);
    }
    if (recent != null) {
      _recent
        ..clear()
        ..addAll(recent);
    }
    if (sheets != null) {
      _sheets
        ..clear()
        ..addAll(sheets);
      _dedupeSheets();
    }
    _mutations++;
    notifyListeners();
    await _persistAll();
  }

  /// load() 是否从存储读到了数据（false = 存储里什么都没有）。
  bool get loadedFromStorage => _loadedFromStorage;

  /// 等待 load() 完成（供备份恢复等启动流程等待真实数据）。
  Future<void> get ready => _loadGate.future;

  /// 批量删除播放历史（长按多选删除用）
  Future<void> removeRecentUids(Iterable<String> uids) async {
    final set = uids.toSet();
    if (set.isEmpty) return;
    _recent.removeWhere((e) => set.contains(e.uid));
    notifyListeners();
    await _persistAll();
  }

  /// 把任意结构转成可 JSON 编码的值：插件返回的 extra 里可能混入
  /// 不可序列化对象，直接 jsonEncode 会抛错导致「歌单保存失败、重启消失」。
  Object? _sanitize(Object? value) {
    if (value == null || value is String || value is num || value is bool) {
      return value;
    }
    if (value is List) return value.map(_sanitize).toList();
    if (value is Map) {
      return value.map((k, v) => MapEntry('$k', _sanitize(v)));
    }
    return '$value';
  }

  Future<void> _persistAll() async {
    await _flush(bypassGate: true);
  }

  Future<SharedPreferences?> _instance() async {
    if (_prefs != null) return _prefs;
    try {
      _prefs = await SharedPreferences.getInstance();
    } catch (e) {
      debugPrint('本地存储不可用：$e');
      _prefs = null;
    }
    return _prefs;
  }

  Future<void> load() async {
    // 每次加载重置门控：完成前所有写入挂起，避免空数据覆盖
    _loadGate = Completer<void>();
    _loadedFromStorage = false;
    final startMutations = _mutations;
    final prefs = await _instance();
    if (prefs == null) {
      // SharedPreferences 不可用时，文件备份就是唯一数据源。
      // 之前这里直接 return，等于每次启动都清空 —— 收藏「重启后重置」的元凶之一。
      await _restoreFromBackupIfEmpty({_favoritesKey, _recentKey, _sheetsKey});
      if (!_loadGate.isCompleted) _loadGate.complete();
      return;
    }

    Future<(String?, String?, String?)> readKeys() async {
      try {
        return (
          prefs.getString(_favoritesKey) ??
              prefs.getString('$_favoritesKey.bak'),
          prefs.getString(_recentKey) ?? prefs.getString('$_recentKey.bak'),
          prefs.getString(_sheetsKey) ?? prefs.getString('$_sheetsKey.bak'),
        );
      } catch (e) {
        debugPrint('读取音乐库失败：$e');
        return (null, null, null);
      }
    }

    var (favorites, recent, sheets) = await readKeys();
    // 偶发空读兜底：全部为空时稍等再读一次（getAll 未就绪的已知问题）
    if (favorites == null && recent == null && sheets == null) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      (favorites, recent, sheets) = await readKeys();
    }
    _loadedFromStorage = favorites != null || recent != null || sheets != null;

    final loadedFavorites = _decode(favorites);
    final loadedRecent = _decode(recent);
    final loadedSheets = _decodeSheets(sheets);

    // 被用户移除过的歌单墓碑：同步/重扫写进来的同 key 歌单一律过滤掉
    try {
      final rm = prefs.getStringList(_removedKey);
      if (rm != null) {
        _removedKeys
          ..clear()
          ..addAll(rm.where((e) => e.isNotEmpty));
      }
    } catch (_) {}
    try {
      _adoptFavTombs(prefs.getStringList(_removedFavKey));
    } catch (_) {}

    if (_mutations == startMutations) {
      _favorites
        ..clear()
        // 云端同步 / 旧备份里可能还留着本机删过的收藏，启动时就剔掉。
        ..addAll(loadedFavorites.where((t) => !_isFavTombstoned(t)));
      _recent
        ..clear()
        ..addAll(loadedRecent);
      _sheets
        ..clear()
        ..addAll(loadedSheets);
      // 旧版本存下的封面可能是 http:// 或网易云原图直链，统一规范化
      for (var i = 0; i < _sheets.length; i++) {
        _sheets[i] = normalizeSheetCover(_sheets[i]);
      }
    } else {
      // 加载期间用户已经操作过：合并而不是覆盖，绝不能把刚收藏的歌曲清掉
      for (final track in loadedFavorites) {
        if (_isFavTombstoned(track)) continue;
        if (!_favorites.any((e) => e.uid == track.uid)) _favorites.add(track);
      }
      for (final track in loadedRecent) {
        if (!_recent.any((e) => e.uid == track.uid)) _recent.add(track);
      }
      for (final sheet in loadedSheets) {
        if (_removedKeys.contains(_sheetKey(sheet))) continue;
        final key = _sheetKey(sheet);
        if (!_sheets.any((e) => e.id == sheet.id || _sheetKey(e) == key)) {
          _sheets.add(sheet);
        }
      }
    }
    // 历史数据里可能有同 id / 同名同源的重复歌单：统一收敛一次
    _sheets.removeWhere((e) => _removedKeys.contains(_sheetKey(e)));
    _dedupeSheets();
    // prefs 可能落后于文件备份（异步写盘丢写）：备份更新则按备份恢复，
    // 这是「导入歌单后立刻退出，重进歌单消失」的修复点。
    await _preferNewerBackup(prefs);
    notifyListeners();
    await _restoreFromBackupIfEmpty({
      if (favorites == null) _favoritesKey,
      if (recent == null) _recentKey,
      if (sheets == null) _sheetsKey,
    });
    if (!_loadGate.isCompleted) _loadGate.complete();
  }

  /// 「同一首歌」的比较键：歌名 + 歌手（去掉空白、忽略大小写）。
  ///
  /// 为什么要它：收藏时记的是当时的 uid（`源:id`）。同一首歌换个源播放
  /// （内置小易 / 导入的网易云插件 / 汽水…）uid 就变了，只按 uid 比会判成
  /// 「没收藏」——用户在播放列表里点「取消收藏」，实际执行的是收藏另一个
  /// 版本，原收藏还在，看起来就是「点了没反应」。这里补一条同名同歌手的
  /// 宽松匹配。歌名为空时不做宽松匹配，避免把一堆空标题的歌当成同一首。
  static String? _songKey(MusicTrack t) {
    final title = t.title.trim().toLowerCase();
    if (title.isEmpty) return null;
    return '$title|${t.artist.trim().toLowerCase()}';
  }

  /// 一首歌的墓碑键：uid 一份、同名同歌手一份（换源后 uid 会变）。
  static List<String> _favTombKeysOf(MusicTrack t) {
    final out = <String>[];
    final uid = t.uid.trim();
    if (uid.isNotEmpty) out.add('uid:$uid');
    final k = _songKey(t);
    if (k != null) out.add('song:$k');
    return out;
  }

  List<String> _favTombRaw() =>
      _removedFav.entries.map((e) => '${e.key}|${e.value}').toList();

  void _adoptFavTombs(Object? raw) {
    if (raw is! List) return;
    _removedFav.clear();
    for (final item in raw) {
      final s = '$item';
      final i = s.lastIndexOf('|');
      if (i <= 0) continue;
      final ts = int.tryParse(s.substring(i + 1));
      if (ts == null) continue;
      _removedFav[s.substring(0, i)] = ts;
    }
    _pruneFavTombs();
  }

  void _markFavRemoved(MusicTrack t) {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final k in _favTombKeysOf(t)) {
      _removedFav[k] = now;
    }
    _pruneFavTombs(now);
  }

  void _clearFavRemoved(MusicTrack t) {
    for (final k in _favTombKeysOf(t)) {
      _removedFav.remove(k);
    }
  }

  void _pruneFavTombs([int? at]) {
    final now = at ?? DateTime.now().millisecondsSinceEpoch;
    _removedFav.removeWhere((_, ts) => now - ts > _favTombTtlMs);
    if (_removedFav.length <= _favTombMax) return;
    final keep = _removedFav.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    _removedFav
      ..clear()
      ..addEntries(keep.take(_favTombMax));
  }

  bool _isFavTombstoned(MusicTrack t) {
    for (final k in _favTombKeysOf(t)) {
      if (_removedFav.containsKey(k)) return true;
    }
    return false;
  }

  /// 供跨设备同步上报：本机删过的收藏（服务端据此剔除并集里的旧条目）。
  List<String> get removedFavoriteKeys =>
      _removedFav.keys.toList(growable: false);

  /// 在收藏里定位这首歌：先精确 uid，再按同名同歌手兜底。
  int _favoriteIndex(MusicTrack track) {
    final exact = _favorites.indexWhere((e) => e.uid == track.uid);
    if (exact >= 0) return exact;
    final key = _songKey(track);
    if (key == null) return -1;
    return _favorites.indexWhere((e) => _songKey(e) == key);
  }

  bool isFavorite(MusicTrack track) => _favoriteIndex(track) >= 0;

  Future<void> toggleFavorite(MusicTrack track) async {
    final index = _favoriteIndex(track);
    if (index >= 0) {
      // 同名同歌手的其它换源版本一并删掉：否则点一次「取消收藏」只消掉
      // 一条，另一条（uid 不同）还留着，界面仍旧显示已收藏。
      final keys = _favTombKeysOf(track).toSet();
      _favorites.removeWhere((e) {
        if (e.uid == track.uid) return true;
        final k = _songKey(e);
        return k != null && keys.contains('song:$k');
      });
      _markFavRemoved(track);
    } else {
      _clearFavRemoved(track);
      _favorites.insert(0, track);
    }
    _mutations++;
    notifyListeners();
    // 写盘失败不能让收藏"看起来点了没反应"：先保证内存态已更新，
    // 再重试一次落盘（部分 ROM 上偶发 EACCES / 磁盘忙）。
    try {
      await _save(_favoritesKey, _favorites);
    } catch (_) {
      try {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await _save(_favoritesKey, _favorites);
      } catch (_) {}
    }
  }

  /// 批量收藏：一次去重、一次通知、一次落盘。
  /// 950 首也不卡：不再逐首 toggleFavorite（那样会触发 950 次全量写盘）。
  Future<int> addFavoritesBatch(Iterable<MusicTrack> tracks) async {
    final have = _favorites.map((e) => e.uid).toSet();
    final haveKeys = _favorites.map(_songKey).whereType<String>().toSet();
    final add = <MusicTrack>[];
    for (final t in tracks) {
      if (!have.add(t.uid)) continue;
      final k = _songKey(t);
      // 同名的已经在收藏里就不再重复加（换源版本不重复占位）
      if (k != null && !haveKeys.add(k)) continue;
      add.add(t);
    }
    if (add.isEmpty) return 0;
    for (final t in add) {
      _clearFavRemoved(t);
    }
    _favorites.insertAll(0, add);
    _mutations++;
    notifyListeners();
    await _flush();
    return add.length;
  }

  /// 批量取消收藏：一次 removeWhere、一次通知、一次落盘。
  Future<int> removeFavoritesBatch(Iterable<MusicTrack> tracks) async {
    final ids = <String>{};
    final keys = <String>{};
    for (final t in tracks) {
      ids.add(t.uid);
      final k = _songKey(t);
      if (k != null) keys.add(k);
    }
    if (ids.isEmpty) return 0;
    final before = _favorites.length;
    // 与单曲取消收藏同一口径：uid 命中，或同名同歌手也一并删掉
    _favorites.removeWhere((e) {
      if (ids.contains(e.uid)) return true;
      final k = _songKey(e);
      return k != null && keys.contains(k);
    });
    final removed = before - _favorites.length;
    if (removed == 0) return 0;
    for (final t in tracks) {
      _markFavRemoved(t);
    }
    _mutations++;
    notifyListeners();
    await _flush();
    return removed;
  }

  Future<void> addRecent(MusicTrack track) async {
    _recent.removeWhere((e) => e.uid == track.uid);
    _recent.insert(0, track);
    // 听歌历史保留 120 首：推荐画像与「听过不重推」都吃这份数据，
    // 60 首太短，跨天就丢，导致推荐很快又回到老歌。
    if (_recent.length > 120) {
      _recent.removeRange(120, _recent.length);
    }
    _mutations++;
    notifyListeners();
    await _save(_recentKey, _recent);
  }

  /// 歌单封面规范化：空 → 首曲封面；http → https；网易云 CDN 补尺寸参数。
  /// 在入库入口统一调用，保证任何来源（直连 / 插件 / 旧数据）导入的歌单都有海报。
  static MusicSheet normalizeSheetCover(MusicSheet sheet) {
    var cover = (sheet.cover ?? '').trim();
    if (cover.isEmpty && sheet.tracks.isNotEmpty) {
      cover = sheet.tracks
          .map((e) => e.cover ?? '')
          .firstWhere((e) => e.isNotEmpty, orElse: () => '');
    }
    if (cover.isEmpty) return sheet;
    if (cover.startsWith('http://')) {
      cover = cover.replaceFirst('http://', 'https://');
    }
    if (cover.contains('music.126.net') && !cover.contains('param=')) {
      cover = cover.contains('?')
          ? '$cover&param=240y240'
          : '$cover?param=240y240';
    }
    if (cover == sheet.cover) return sheet;
    return MusicSheet(
      id: sheet.id,
      title: sheet.title,
      author: sheet.author,
      cover: cover,
      tracks: sheet.tracks,
      source: sheet.source,
    );
  }

  /// [fromSync] = true 表示来自跨设备同步 / 汽水重扫，不是用户主动添加：
  /// 命中墓碑（用户移除过的同名同源歌单）时直接忽略，避免「删了又出现」。
  Future<void> addSheet(MusicSheet sheet, {bool fromSync = false}) async {
    sheet = normalizeSheetCover(sheet);
    // 同 id 或同名同源都算同一张：重复「收藏」同一歌单不再多出一行
    final key = _sheetKey(sheet);
    if (fromSync && _removedKeys.contains(key)) return;
    _removedKeys.remove(key); // 用户主动添加 = 重新要回来，清墓碑
    _sheets.removeWhere((e) => e.id == sheet.id || _sheetKey(e) == key);
    _sheets.insert(0, sheet);
    _mutations++;
    notifyListeners();
    await _saveSheets();
  }

  /// 就地替换某张歌单的曲目（重扫汽水歌单用）。
  ///
  /// 不用 addSheet：那会把歌单重新插到列表最前面，用户「我的歌单」的
  /// 顺序会莫名其妙变掉。这里保持位置与封面 / 标题等元数据，只换曲目。
  Future<void> replaceSheetTracks(String id, List<MusicTrack> tracks) async {
    final i = _sheets.indexWhere((e) => e.id == id);
    if (i < 0) return;
    final old = _sheets[i];
    _sheets[i] = normalizeSheetCover(
      MusicSheet(
        id: old.id,
        title: old.title,
        author: old.author,
        cover: old.cover,
        tracks: tracks,
        source: old.source,
      ),
    );
    _mutations++;
    notifyListeners();
    await _saveSheets();
  }

  /// 从我的歌单移除：按 id + 同名同源双条件删，并留墓碑。
  /// 只按 id 删的话，同步/重扫生成的另一份同名歌单会原地冒出来，
  /// 用户看到的就是「移除了又重复出现」。
  Future<void> removeSheet(String id) async {
    final i = _sheets.indexWhere((e) => e.id == id);
    final key = i >= 0 ? _sheetKey(_sheets[i]) : null;
    if (key != null) _removedKeys.add(key);
    final before = _sheets.length;
    _sheets.removeWhere(
      (e) => e.id == id || (key != null && _sheetKey(e) == key),
    );
    if (_sheets.length == before) return;
    _mutations++;
    notifyListeners();
    await _flush();
  }

  /// 批量移除（多选删除）：只落一次盘。
  Future<int> removeSheets(Iterable<String> ids) async {
    final set = ids.toSet();
    if (set.isEmpty) return 0;
    final keys = <String>{
      for (final s in _sheets)
        if (set.contains(s.id)) _sheetKey(s),
    };
    _removedKeys.addAll(keys);
    final before = _sheets.length;
    _sheets.removeWhere(
      (e) => set.contains(e.id) || keys.contains(_sheetKey(e)),
    );
    final removed = before - _sheets.length;
    if (removed == 0) return 0;
    _mutations++;
    notifyListeners();
    await _flush();
    return removed;
  }

  /// 跨设备合并：把远端（手机）的收藏与歌单并进本地。
  /// 收藏按 uid 去重；歌单按 id 覆盖（远端曲目更多时才覆盖）。
  /// 返回是否有变化。
  /// 同名同源视为同一张歌单：跨设备同步 / 重复导入会生成不同 id，
  /// 只按 id 判断就会在「我的音乐库」里堆出好几张一模一样的歌单。
  static String _sheetKey(MusicSheet s) =>
      '${s.source}|${s.title.trim().toLowerCase()}';

  /// 就地去掉重复歌单：同 id 或同名同源只留曲目最多的那张。
  void _dedupeSheets() {
    final out = <MusicSheet>[];
    final byId = <String, int>{};
    final byKey = <String, int>{};
    for (final s in _sheets) {
      final idIdx = byId[s.id];
      if (idIdx != null) {
        if (s.tracks.length > out[idIdx].tracks.length) out[idIdx] = s;
        continue;
      }
      final key = _sheetKey(s);
      final keyIdx = byKey[key];
      if (keyIdx != null) {
        if (s.tracks.length > out[keyIdx].tracks.length) out[keyIdx] = s;
        continue;
      }
      byId[s.id] = out.length;
      byKey[key] = out.length;
      out.add(s);
    }
    if (out.length != _sheets.length) {
      _sheets
        ..clear()
        ..addAll(out);
    }
  }

  Future<bool> mergeRemote({
    required List<MusicTrack> favorites,
    required List<MusicSheet> sheets,
  }) async {
    await _loadGate.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () {},
    );
    var changed = false;
    for (final t in favorites) {
      // 本机主动删过的，云端旧数据不能再补回来（这是「取消收藏重启复位」
      // 的根因：服务端 push 是并集，pull 又整份合并，删除意图不带上就丢）。
      if (_isFavTombstoned(t)) continue;
      if (!_favorites.any((e) => e.uid == t.uid)) {
        _favorites.add(t);
        changed = true;
      }
    }
    for (final s in sheets) {
      final key = _sheetKey(s);
      if (_removedKeys.contains(key)) continue; // 用户移除过，同步不再加回来
      final i = _sheets.indexWhere((e) => e.id == s.id || _sheetKey(e) == key);
      if (i < 0) {
        _sheets.add(s);
        changed = true;
      } else if (s.tracks.length > _sheets[i].tracks.length) {
        _sheets[i] = s;
        changed = true;
      }
    }
    final before = _sheets.length;
    _dedupeSheets();
    if (_sheets.length != before) changed = true;
    if (!changed) return false;
    _mutations++;
    notifyListeners();
    try {
      await _save(_favoritesKey, _favorites);
      await _saveSheets();
    } catch (_) {}
    return true;
  }

  /// 立即落盘（应用进入后台 / 退到最近任务时调用），不做任何节流。
  Future<void> flush() async {
    if (!_loadGate.isCompleted) return;
    await _flush(bypassGate: true);
  }

  /// 逐条解析：单条数据损坏不会连累整个歌单列表。
  List<MusicSheet> _decodeSheets(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw);
      if (list is! List) return const [];
      final result = <MusicSheet>[];
      for (final item in list) {
        if (item is! Map) continue;
        try {
          // 海报兜底 + https 化 + CDN 尺寸参数（统一入口）
          result.add(
            normalizeSheetCover(
              MusicSheet.fromJson(item.cast<String, dynamic>()),
            ),
          );
        } catch (_) {
          // 跳过损坏的一条
        }
      }
      return result;
    } catch (_) {
      return const [];
    }
  }

  Future<void> _saveSheets({bool bypassGate = false}) =>
      _flush(bypassGate: bypassGate);

  // ---------------- 写盘合并（批量收藏闪退的根治点） ----------------
  // 旧实现：批量收藏 950 首 = 950 次 toggleFavorite，每次全量 jsonEncode +
  // 写整份备份 + 两次 SharedPreferences 写，而且并发执行 → 内存与磁盘同时
  // 打满，Activity 直接闪退。现在任何写入只标记 dirty，由单条串行链合并成
  // 一次落盘；批量操作也只 notifyListeners 一次，UI 不再被重复重建。
  bool _dirty = false;
  Future<void>? _saving;

  Future<void> _flush({bool bypassGate = false}) {
    _dirty = true;
    final running = _saving;
    if (running != null) return running;
    final f = _runFlush(bypassGate);
    _saving = f;
    return f;
  }

  Future<void> _runFlush(bool bypassGate) async {
    try {
      if (!bypassGate && !_loadGate.isCompleted) await _loadGate.future;
      while (_dirty) {
        _dirty = false;
        await _writeBackup();
        final prefs = await _instance();
        if (prefs == null) continue;
        try {
          final favRaw = jsonEncode(
            _sanitize(_favorites.map((e) => e.toJson()).toList()),
          );
          final recRaw = jsonEncode(
            _sanitize(_recent.map((e) => e.toJson()).toList()),
          );
          final shRaw = jsonEncode(
            _sanitize(_sheets.map((e) => e.toJson()).toList()),
          );
          await prefs.setString(_favoritesKey, favRaw);
          await prefs.setString('$_favoritesKey.bak', favRaw);
          await prefs.setString(_recentKey, recRaw);
          await prefs.setString('$_recentKey.bak', recRaw);
          await prefs.setString(_sheetsKey, shRaw);
          await prefs.setString('$_sheetsKey.bak', shRaw);
          await prefs.setStringList(_removedKey, _removedKeys.toList());
          await prefs.setStringList(_removedFavKey, _favTombRaw());
        } catch (e) {
          debugPrint('保存音乐库失败：$e');
        }
      }
    } catch (e) {
      debugPrint('保存音乐库失败：$e');
    } finally {
      _saving = null;
    }
  }

  Future<void> clearRecent() async {
    _recent.clear();
    _mutations++;
    notifyListeners();
    await _save(_recentKey, _recent);
  }

  List<MusicTrack> _decode(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw);
      if (list is! List) return const [];
      final result = <MusicTrack>[];
      for (final item in list) {
        if (item is! Map) continue;
        try {
          result.add(MusicTrack.fromJson(item.cast<String, dynamic>()));
        } catch (_) {
          // 跳过损坏的一条
        }
      }
      return result;
    } catch (_) {
      return const [];
    }
  }

  Future<void> _save(
    String key,
    List<MusicTrack> tracks, {
    bool bypassGate = false,
  }) {
    // 统一走合并写盘：key / tracks 参数保留是为了兼容既有调用点，
    // 实际每次落盘都是整包（收藏 + 最近 + 歌单一起写），不会漏字段。
    return _flush(bypassGate: bypassGate);
  }
}
