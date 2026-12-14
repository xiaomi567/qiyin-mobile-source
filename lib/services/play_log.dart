import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/song_key.dart';
import '../models/music_track.dart';

/// 一条听歌记录。
class PlayEvent {
  const PlayEvent({
    required this.uid,
    required this.title,
    required this.artist,
    required this.cover,
    required this.ts,
    this.source = '',
  });

  final String uid;
  final String title;
  final String artist;
  final String cover;
  final String source;
  final DateTime ts;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'u': uid,
        't': title,
        'a': artist,
        'c': cover,
        's': source,
        'ts': ts.millisecondsSinceEpoch,
      };

  static PlayEvent? fromJson(Map<String, dynamic> m) {
    final ts = m['ts'];
    if (ts is! num) return null;
    return PlayEvent(
      uid: '${m['u'] ?? ''}',
      title: '${m['t'] ?? ''}',
      artist: '${m['a'] ?? ''}',
      cover: '${m['c'] ?? ''}',
      source: '${m['s'] ?? ''}',
      ts: DateTime.fromMillisecondsSinceEpoch(ts.toInt()),
    );
  }
}

/// 今日 / 本周 / 本月统计。
class ListenStats {
  const ListenStats({
    required this.today,
    required this.week,
    required this.month,
    required this.last7,
    required this.top,
    required this.total,
  });

  final int today;
  final int week;
  final int month;

  /// 近 7 天，从 6 天前到今天。
  final List<int> last7;
  final List<TopSong> top;
  final int total;
}

class TopSong {
  const TopSong({
    required this.uid,
    required this.title,
    required this.artist,
    required this.cover,
    required this.count,
  });

  final String uid;
  final String title;
  final String artist;
  final String cover;
  final int count;
}

/// 本地听歌流水：只落在手机上，不上传。
///
/// 保留 120 天 / 最多 4000 条，够算今日、本周、本月、近 7 天和最常听。
class PlayLog extends ChangeNotifier {
  PlayLog._();
  static final PlayLog instance = PlayLog._();

  static const _key = 'playlog.events.v1';
  static const _keepDays = 120;
  static const _maxEvents = 4000;

  final List<PlayEvent> _events = <PlayEvent>[];
  List<PlayEvent> get events => List.unmodifiable(_events);

  bool _loaded = false;
  bool get loaded => _loaded;

  Future<void> load() async {
    if (_loaded) return;
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_key);
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw);
        if (list is List) {
          for (final e in list) {
            if (e is Map) {
              final ev = PlayEvent.fromJson(Map<String, dynamic>.from(e));
              if (ev != null) _events.add(ev);
            }
          }
        }
      }
    } catch (_) {}
    _loaded = true;
    notifyListeners();
  }

  /// 一首歌开始播放时调用。30 秒内同一首重复起播（暂停继续 / 切音质）不重复计。
  Future<void> record(MusicTrack track) async {
    if (!_loaded) await load();
    final now = DateTime.now();
    if (_events.isNotEmpty) {
      final last = _events.last;
      if (last.uid == track.uid &&
          now.difference(last.ts).inSeconds < 30) {
        return;
      }
    }
    _events.add(PlayEvent(
      uid: track.uid,
      title: track.title,
      artist: track.artist,
      cover: track.cover ?? '',
      source: track.source,
      ts: now,
    ));
    _trim();
    notifyListeners();
    await _save();
  }

  void _trim() {
    final cut = DateTime.now().subtract(const Duration(days: _keepDays));
    _events.removeWhere((e) => e.ts.isBefore(cut));
    if (_events.length > _maxEvents) {
      _events.removeRange(0, _events.length - _maxEvents);
    }
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      final s = jsonEncode(_events.map((e) => e.toJson()).toList());
      await p.setString(_key, s);
    } catch (_) {}
  }

  Future<void> clear() async {
    _events.clear();
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_key);
    } catch (_) {}
  }

  ListenStats stats() {
    final now = DateTime.now();
    final today0 = DateTime(now.year, now.month, now.day);
    // 一周从周一算起
    final week0 = today0.subtract(Duration(days: today0.weekday - 1));
    final month0 = DateTime(now.year, now.month, 1);

    var today = 0, week = 0, month = 0;
    final last7 = List<int>.filled(7, 0);
    // 按「歌名 + 歌手」归并，不按 uid：同一首歌在 QQ / 酷狗 / 网易云各有 uid，
    // 按 uid 统计会出现同一个歌名连着好几行、次数被拆散（截图里就是这样）。
    final counter = <String, int>{};
    final meta = <String, PlayEvent>{};

    for (final e in _events) {
      final t = e.ts;
      if (!t.isBefore(today0)) today++;
      if (!t.isBefore(week0)) week++;
      if (!t.isBefore(month0)) month++;
      final daysAgo = today0.difference(DateTime(t.year, t.month, t.day)).inDays;
      if (daysAgo >= 0 && daysAgo < 7) {
        last7[6 - daysAgo]++;
      }
      final key = songKeyOf(e.title, e.artist);
      counter[key] = (counter[key] ?? 0) + 1;
      // 保留最近一次出现时的封面（旧记录封面可能是占位图）
      meta[key] = e;
    }

    final top = counter.entries.toList()
      ..sort((a, b) {
        final c = b.value.compareTo(a.value);
        // 次数相同按最近听过排，避免每次刷新顺序乱跳
        return c != 0 ? c : meta[b.key]!.ts.compareTo(meta[a.key]!.ts);
      });
    final topSongs = top.take(20).map((kv) {
      final m = meta[kv.key]!;
      return TopSong(
        uid: m.uid,
        title: m.title,
        artist: m.artist,
        cover: m.cover,
        count: kv.value,
      );
    }).toList();

    return ListenStats(
      today: today,
      week: week,
      month: month,
      last7: last7,
      top: topSongs,
      total: _events.length,
    );
  }
}
