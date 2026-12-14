import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/song_key.dart';
import '../models/music_track.dart';

/// 一条「听过的歌」。
///
/// 和 [PlayLog] 的差别：PlayLog 存的是流水（一条一次，用来算次数趋势），
/// 这里存的是**整首歌的可播放快照**（含 extra，能直接丢给播放器重新取流），
/// 并且按 uid 去重 —— 一首歌听 20 次，这里只有一行，只记 `plays = 20`。
class HistorySong {
  HistorySong({
    required this.track,
    required this.lastPlayed,
    required this.plays,
  });

  final MusicTrack track;
  final DateTime lastPlayed;
  final int plays;

  String get uid => track.uid;

  /// 去重键：同名同歌手算同一首（跨平台也合并），见 [songKeyOf]。
  String get key => songKeyOf(track.title, track.artist);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'k': track.toJson(),
        'at': lastPlayed.millisecondsSinceEpoch,
        'n': plays,
      };

  static HistorySong? fromJson(Map<String, dynamic> m) {
    final raw = m['k'];
    final at = m['at'];
    if (raw is! Map || at is! num) return null;
    final MusicTrack track;
    try {
      track = MusicTrack.fromJson(Map<String, dynamic>.from(raw));
    } catch (_) {
      return null;
    }
    // 没 id 的条目点了也放不出来（本地音乐已删、插件没给 id），不入库。
    if (track.id.trim().isEmpty || track.title.trim().isEmpty) return null;
    return HistorySong(
      track: track,
      lastPlayed: DateTime.fromMillisecondsSinceEpoch(at.toInt()),
      plays: max(1, (m['n'] as num?)?.toInt() ?? 1),
    );
  }
}

/// 本机播放历史：一首歌一行，按「最近听过」倒序。
///
/// 只落在手机本地，不上传。最多保留 400 首不同的歌（不是 400 次）。
class PlayHistory extends ChangeNotifier {
  PlayHistory._();
  static final PlayHistory instance = PlayHistory._();

  static const _key = 'playhistory.v1';
  static const _maxSongs = 400;

  /// 同一首歌 8 秒内重复起播（暂停继续、切音质、缓冲重试）不算新的一次。
  static const _debounce = Duration(seconds: 8);

  final Map<String, HistorySong> _map = <String, HistorySong>{};
  List<HistorySong>? _sortedCache;

  bool _loaded = false;
  bool get loaded => _loaded;

  /// 按最近播放倒序。
  List<HistorySong> get songs {
    final cached = _sortedCache;
    if (cached != null) return cached;
    final list = _map.values.toList()
      ..sort((a, b) => b.lastPlayed.compareTo(a.lastPlayed));
    return _sortedCache = list;
  }

  bool get isEmpty => _map.isEmpty;

  /// 一共听过多少首 —— 按歌去重，同一首听 10 次仍然只算 1 首。
  int get totalSongs => _map.length;

  /// 累计播放次数（含重复）。
  int get totalPlays {
    var sum = 0;
    for (final e in _map.values) {
      sum += e.plays;
    }
    return sum;
  }

  /// 今天听过的不同歌曲数。
  int get todaySongs {
    final now = DateTime.now();
    final today0 = DateTime(now.year, now.month, now.day);
    var n = 0;
    for (final e in _map.values) {
      if (!e.lastPlayed.isBefore(today0)) n++;
    }
    return n;
  }

  /// 常听榜（按次数倒序，次数相同按最近播放排）。
  List<HistorySong> top(int count) {
    final list = _map.values.toList()
      ..sort((a, b) {
        final c = b.plays.compareTo(a.plays);
        return c != 0 ? c : b.lastPlayed.compareTo(a.lastPlayed);
      });
    return list.take(count).toList();
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_key);
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw);
        if (list is List) {
          for (final item in list) {
            if (item is! Map) continue;
            final song =
                HistorySong.fromJson(Map<String, dynamic>.from(item));
            if (song == null) continue;
            // 老数据是按 uid 存的，载入时顺手按歌名归并一次
            final old = _map[song.key];
            _map[song.key] = old == null
                ? song
                : HistorySong(
                    track: song.lastPlayed.isAfter(old.lastPlayed)
                        ? song.track
                        : old.track,
                    lastPlayed: song.lastPlayed.isAfter(old.lastPlayed)
                        ? song.lastPlayed
                        : old.lastPlayed,
                    plays: old.plays + song.plays,
                  );
          }
        }
      }
    } catch (_) {}
    _sortedCache = null;
    notifyListeners();
  }

  /// 一首歌开始播放时调用。
  Future<void> record(MusicTrack track) async {
    if (!_loaded) await load();
    if (track.id.trim().isEmpty) return;
    final now = DateTime.now();
    final key = songKeyOf(track.title, track.artist);
    final old = _map[key];
    if (old != null && now.difference(old.lastPlayed) < _debounce) {
      return;
    }
    _map[key] = HistorySong(
      // 用这次的最新快照：封面换了、时长补齐了都跟着更新
      track: track,
      lastPlayed: now,
      plays: (old?.plays ?? 0) + 1,
    );
    _trim();
    _sortedCache = null;
    notifyListeners();
    await _save();
  }

  Future<void> remove(String key) async {
    if (_map.remove(key) == null) return;
    _sortedCache = null;
    notifyListeners();
    await _save();
  }

  Future<void> clear() async {
    if (_map.isEmpty) return;
    _map.clear();
    _sortedCache = null;
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_key);
    } catch (_) {}
  }

  void _trim() {
    if (_map.length <= _maxSongs) return;
    final list = _map.values.toList()
      ..sort((a, b) => b.lastPlayed.compareTo(a.lastPlayed));
    for (final e in list.skip(_maxSongs)) {
      _map.remove(e.key);
    }
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = jsonEncode(songs.map((e) => e.toJson()).toList());
      await p.setString(_key, s);
    } catch (_) {}
  }
}
