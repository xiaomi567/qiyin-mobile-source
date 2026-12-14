import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_track.dart';
import 'http_service.dart';

class RankItem {
  const RankItem({
    required this.id,
    required this.name,
    this.cover,
    this.update = '',
    this.count = 0,
    this.platform = 'wy',
  });

  final String id;
  final String name;
  final String? cover;
  final String update;
  final int count;

  /// 榜单所属平台：wy / kg / kw / tx（kg、kw、tx 走 LX 音源取流）。
  final String platform;
}

class RecommendedSheet {
  const RecommendedSheet({
    required this.id,
    required this.name,
    this.cover,
    this.playCount = 0,
  });

  final String id;
  final String name;
  final String? cover;
  final int playCount;

  String get playCountText {
    if (playCount >= 100000000) {
      return '${(playCount / 100000000).toStringAsFixed(1)}亿';
    }
    if (playCount >= 10000) {
      return '${(playCount / 10000).toStringAsFixed(1)}万';
    }
    return '$playCount';
  }
}

/// 推荐歌手（网易云热门歌手）。
class ArtistItem {
  const ArtistItem({required this.id, required this.name, this.avatar});

  final String id;
  final String name;
  final String? avatar;
}

/// 网易云榜单 / 歌单服务（发现页数据源）。
class RankService {
  RankService(this.http);

  final HttpService http;

  static const Map<String, String> _headers = {
    'Referer': 'https://music.163.com/',
    'Origin': 'https://music.163.com',
    'Cookie': 'appver=2.0.2; os=pc;',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
        'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36',
  };

  List<RankItem>? _rankCache;
  List<RecommendedSheet>? _sheetCache;
  List<ArtistItem>? _artistCache;
  final Map<String, List<RecommendedSheet>> _sceneCache = {};
  List<MusicTrack>? _newSongCache;
  String? _dailyDay;
  List<MusicTrack>? _dailyCache;

  /// 首页刷新去重：推荐过的歌单 / 歌曲 / 场景歌单 ID 不再重复出现。
  final Set<String> _seenSheets = <String>{};
  final Set<String> _seenSongs = <String>{};
  final Set<String> _seenScenes = <String>{};

  /// 刷新轮次：每下拉一次 +1，用于让各接口换一段数据取。
  int feedRound = 0;

  /// 下拉刷新：清空首屏缓存，轮次 +1，随后由页面重新取数据。
  /// 去重集合**不清空**，保证刷新出来的内容与上一轮不重复。
  Future<void> refreshFeed() async {
    feedRound++;
    _sheetCache = null;
    _newSongCache = null;
    _dailyCache = null;
    _dailyDay = null;
    _sceneCache.clear();
  }

  /// 今日推荐的日期键（本地时区），每天 0 点自然失效。
  String get _today {
    final now = DateTime.now();
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    return '${now.year}-$month-$day';
  }

  // ------------------------------------------------------------------
  // 榜单
  // ------------------------------------------------------------------
  Future<List<RankItem>> fetchRanks() async {
    final cached = _rankCache;
    if (cached != null && cached.isNotEmpty) return cached;

    List<RankItem> ranks = const [];
    try {
      final json = await http.getJson(
        'https://music.163.com/api/toplist/detail',
        headers: _headers,
      );
      final list = json is Map ? json['list'] : null;
      if (list is List) {
        ranks = list
            .whereType<Map>()
            .map((raw) {
              final item = raw.cast<String, dynamic>();
              final cover = '${item['coverImgUrl'] ?? ''}';
              return RankItem(
                id: '${item['id'] ?? ''}',
                name: '${item['name'] ?? '榜单'}',
                cover: cover.isEmpty ? null : cover,
                update: '${item['updateFrequency'] ?? ''}',
                count: (item['trackCount'] as num?)?.toInt() ?? 0,
              );
            })
            .where((e) => e.id.isNotEmpty)
            .toList();
      }
    } catch (_) {
      ranks = const [];
    }

    // 网易云置顶顺序：飙升 / 新歌 / 原创 / 热歌，其余顺延
    const head = ['飙升榜', '新歌榜', '原创榜', '热歌榜'];
    ranks.sort((a, b) {
      final ai = head.indexOf(a.name);
      final bi = head.indexOf(b.name);
      if (ai >= 0 || bi >= 0) {
        return (ai < 0 ? 99 : ai).compareTo(bi < 0 ? 99 : bi);
      }
      return 0;
    });

    if (ranks.isEmpty) ranks = _fallback;
    _rankCache = ranks;
    return ranks;
  }

  static const List<RankItem> _fallback = [
    RankItem(id: '19723756', name: '飙升榜', update: '每天更新'),
    RankItem(id: '3779629', name: '新歌榜', update: '每天更新'),
    RankItem(id: '2884035', name: '原创榜', update: '每周四更新'),
    RankItem(id: '3778678', name: '热歌榜', update: '每天更新'),
    RankItem(id: '71385702', name: '说唱榜', update: '每周四更新'),
    RankItem(id: '991319590', name: '民谣榜', update: '每周四更新'),
    RankItem(id: '1978921795', name: '电音榜', update: '每周四更新'),
    RankItem(id: '105201066', name: '欧美榜', update: '每周四更新'),
  ];

  // ------------------------------------------------------------------
  // 搜索联想（搜索框输入时下拉提示）
  // ------------------------------------------------------------------
  /// 网易云搜索联想：歌曲「歌名 - 歌手」+ 歌手 / 专辑 / 歌单名，
  /// 按官方 order 顺序返回，最多 10 条。
  Future<List<String>> fetchSuggest(String keyword) async {
    final word = keyword.trim();
    if (word.isEmpty) return const [];
    try {
      final json = await http.getJson(
        'https://music.163.com/api/search/suggest/web',
        query: {'s': word},
        headers: _headers,
      );
      final result = json is Map ? json['result'] : null;
      if (result is! Map) return const [];
      final out = <String>[];
      final order = result['order'] is List
          ? result['order'] as List
          : const ['songs', 'artists', 'albums', 'playlists'];
      for (final type in order) {
        final list = result['$type'];
        if (list is! List) continue;
        for (final raw in list.whereType<Map>()) {
          final item = raw.cast<String, dynamic>();
          final name = '${item['name'] ?? ''}'.trim();
          if (name.isEmpty) continue;
          if (type == 'songs') {
            final artists = item['artists'] is List
                ? (item['artists'] as List)
                      .whereType<Map>()
                      .map((e) => '${e['name'] ?? ''}'.trim())
                      .where((e) => e.isNotEmpty)
                      .join(' / ')
                : '';
            out.add(artists.isEmpty ? name : '$name - $artists');
          } else if (type == 'artists') {
            out.add(name);
          } else if (type == 'albums') {
            final artist = item['artist'] is Map
                ? '${(item['artist'] as Map)['name'] ?? ''}'.trim()
                : '';
            out.add(artist.isEmpty ? '$name（专辑）' : '$name（专辑 · $artist）');
          } else if (type == 'playlists') {
            out.add('$name（歌单）');
          }
        }
      }
      return out.toSet().take(10).toList();
    } catch (_) {
      return const [];
    }
  }

  // ------------------------------------------------------------------
  // 推荐歌单
  // ------------------------------------------------------------------
  Future<List<RecommendedSheet>> fetchRecommendedSheets({
    int limit = 6,
    bool force = false,
  }) async {
    final cached = _sheetCache;
    if (!force && cached != null && cached.isNotEmpty) return cached;

    List<RecommendedSheet> sheets = const [];
    try {
      // 多取一批，用来在本地做「刷新不重复」的切片
      final json = await http.getJson(
        'https://music.163.com/api/personalized/playlist',
        query: {'limit': '${limit * 4}', 'total': 'true'},
        headers: _headers,
      );
      final list = json is Map ? json['result'] : null;
      if (list is List) {
        sheets = list
            .whereType<Map>()
            .map((raw) {
              final item = raw.cast<String, dynamic>();
              final cover = '${item['picUrl'] ?? item['coverImgUrl'] ?? ''}';
              return RecommendedSheet(
                id: '${item['id'] ?? ''}',
                name: '${item['name'] ?? ''}',
                cover: cover.isEmpty ? null : cover,
                playCount: (item['playCount'] as num?)?.toInt() ?? 0,
              );
            })
            .where((e) => e.id.isNotEmpty)
            .toList();
      }
    } catch (_) {
      sheets = const [];
    }

    if (sheets.isEmpty) return const [];
    // 过滤掉前几轮已经推过的，只剩 limit 条不到时清空记录重新来
    var fresh = sheets.where((e) => !_seenSheets.contains(e.id)).toList();
    if (fresh.length < limit) {
      _seenSheets.clear();
      fresh = sheets;
    }
    final picked = fresh.take(limit).toList();
    for (final s in picked) {
      _seenSheets.add(s.id);
    }
    if (picked.isNotEmpty) _sheetCache = picked;
    return picked;
  }

  // ------------------------------------------------------------------
  // 场景歌单（网易云分类歌单，卡片不展示播放量）
  // ------------------------------------------------------------------
  Future<List<RecommendedSheet>> fetchSceneSheets({
    String cat = '夜晚',
    int limit = 6,
  }) async {
    final cached = _sceneCache[cat];
    if (cached != null && cached.isNotEmpty) return cached;

    List<RecommendedSheet> sheets = const [];
    try {
      final json = await http.getJson(
        'https://music.163.com/api/playlist/list',
        query: {
          'cat': cat,
          'type': '0',
          'limit': '${limit * 4}',
          'offset': '0',
        },
        headers: _headers,
      );
      final list = json is Map ? json['playlists'] : null;
      if (list is List) {
        sheets = list
            .whereType<Map>()
            .map((raw) {
              final item = raw.cast<String, dynamic>();
              var cover = '${item['coverImgUrl'] ?? item['picUrl'] ?? ''}';
              if (cover.startsWith('http://')) {
                cover = cover.replaceFirst('http://', 'https://');
              }
              return RecommendedSheet(
                id: '${item['id'] ?? ''}',
                name: '${item['name'] ?? ''}',
                cover: cover.isEmpty ? null : cover,
                playCount: (item['playCount'] as num?)?.toInt() ?? 0,
              );
            })
            .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
            .toList();
      }
    } catch (_) {
      sheets = const [];
    }

    if (sheets.isEmpty) return const [];
    var fresh = sheets.where((e) => !_seenScenes.contains(e.id)).toList();
    if (fresh.length < limit) {
      _seenScenes.clear();
      fresh = sheets;
    }
    final picked = fresh.take(limit).toList();
    for (final s in picked) {
      _seenScenes.add(s.id);
    }
    if (picked.isNotEmpty) _sceneCache[cat] = picked;
    return picked;
  }

  // ------------------------------------------------------------------
  // 正在流行（网易云热歌榜，每天 12:00 换一批）
  // ------------------------------------------------------------------
  List<MusicTrack>? _trendingCache;
  String? _trendingSlot;

  /// 刷新档位：以每天 12:00 为界。
  /// 12:00 前仍属于前一天那一档，12:00 一过 key 变化，自动换新。
  String get _trendingSlotKey {
    final now = DateTime.now();
    final d = now.hour < 12 ? now.subtract(const Duration(days: 1)) : now;
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '${d.year}-$m-$day';
  }

  Future<List<MusicTrack>> fetchTrendingSongs({
    int limit = 6,
    bool force = false,
  }) async {
    final slot = _trendingSlotKey;
    if (!force &&
        _trendingSlot == slot &&
        (_trendingCache?.isNotEmpty ?? false)) {
      return _trendingCache!;
    }

    // 同一档位内重启 App 也复用同一批（12:00 前不跳变）。
    // 只保留一条记录（slot + 当批歌曲），避免每天新增 key 撑大 prefs。
    const key = 'rank.trending.v1';
    if (!force) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(key);
        if (raw != null && raw.isNotEmpty) {
          final obj = jsonDecode(raw);
          if (obj is Map && obj['slot'] == slot && obj['tracks'] is List) {
            final tracks = (obj['tracks'] as List)
                .whereType<Map>()
                .map((e) => MusicTrack.fromJson(e.cast<String, dynamic>()))
                .where((e) => e.id.isNotEmpty)
                .toList();
            if (tracks.isNotEmpty) {
              _trendingSlot = slot;
              _trendingCache = tracks;
              return tracks;
            }
          }
        }
      } catch (_) {}
    }

    try {
      // 网易云热歌榜：当前正在流行的歌，带专辑封面
      final json = await http.getJson(
        'https://music.163.com/api/v6/playlist/detail',
        query: {'id': '3778678', 'n': '200', 's': '8'},
        headers: _headers,
      );
      final playlist = json is Map ? json['playlist'] : null;
      final list = playlist is Map ? playlist['tracks'] : null;
      if (list is! List) return const [];

      final all = list
          .whereType<Map>()
          .map((raw) {
            final s = raw.cast<String, dynamic>();
            final album = s['al'] is Map
                ? (s['al'] as Map).cast<String, dynamic>()
                : (s['album'] is Map
                      ? (s['album'] as Map).cast<String, dynamic>()
                      : const <String, dynamic>{});
            final artists = s['ar'] is List
                ? s['ar'] as List
                : (s['artists'] is List ? s['artists'] as List : const []);
            final artist = artists
                .whereType<Map>()
                .map((e) => '${e['name'] ?? ''}')
                .where((e) => e.isNotEmpty)
                .join(' / ');
            var cover = '${album['picUrl'] ?? s['picUrl'] ?? ''}';
            if (cover.startsWith('http://')) {
              cover = cover.replaceFirst('http://', 'https://');
            }
            return MusicTrack(
              id: '${s['id'] ?? ''}',
              source: 'wy',
              title: '${s['name'] ?? '未知歌曲'}',
              artist: artist,
              album: '${album['name'] ?? ''}',
              cover: cover.isEmpty ? null : cover,
              duration: Duration(
                milliseconds:
                    (s['dt'] as num? ?? s['duration'] as num?)?.toInt() ?? 0,
              ),
              extra: {'id': '${s['id'] ?? ''}', 'source': 'wy'},
            );
          })
          .where((e) => e.id.isNotEmpty)
          .toList();

      if (all.isEmpty) return const [];

      // 只在前 40 名里轮换，保证「流行」属性；每天 12:00 换一段，
      // 6 首一组共 6 组，6 天一轮，不会长期重复。
      final pool = all.length > 40 ? all.sublist(0, 40) : all;
      final maxStart = pool.length - limit;
      int start = 0;
      if (maxStart > 0) {
        final date = DateTime.parse(slot);
        final seed = date.difference(DateTime(2024, 1, 1)).inDays;
        start = ((seed % 6) * limit) % (maxStart + 1);
      }
      final picked = pool.sublist(
        start,
        start + limit > pool.length ? pool.length : start + limit,
      );

      _trendingSlot = slot;
      _trendingCache = picked;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          key,
          jsonEncode({
            'slot': slot,
            'tracks': picked.map((e) => e.toJson()).toList(),
          }),
        );
      } catch (_) {}
      return picked;
    } catch (_) {
      return const [];
    }
  }

  // ------------------------------------------------------------------
  // 新歌首发
  // ------------------------------------------------------------------
  Future<List<MusicTrack>> fetchNewSongs({int limit = 6}) async {
    final cached = _newSongCache;
    if (cached != null && cached.isNotEmpty) return cached;

    try {
      final json = await http.getJson(
        'https://music.163.com/api/personalized/newsong',
        query: {'limit': '$limit', 'type': 'recommend'},
        headers: _headers,
      );
      final list = json is Map ? json['result'] : null;
      if (list is! List) return const [];

      final tracks = list
          .whereType<Map>()
          .map((raw) {
            final song = raw['song'] is Map
                ? (raw['song'] as Map).cast<String, dynamic>()
                : raw.cast<String, dynamic>();
            final album = song['album'] is Map
                ? (song['album'] as Map).cast<String, dynamic>()
                : const <String, dynamic>{};
            final artists = song['artists'] is List
                ? (song['artists'] as List)
                : (song['ar'] is List ? song['ar'] as List : const []);
            final artist = artists
                .whereType<Map>()
                .map((e) => '${e['name'] ?? ''}')
                .where((e) => e.isNotEmpty)
                .join(' / ');
            var cover = '${album['picUrl'] ?? raw['picUrl'] ?? ''}';
            if (cover.startsWith('http://')) {
              cover = cover.replaceFirst('http://', 'https://');
            }
            return MusicTrack(
              id: '${song['id'] ?? ''}',
              source: 'wy',
              title: '${song['name'] ?? '未知歌曲'}',
              artist: artist,
              album: '${album['name'] ?? ''}',
              cover: cover.isEmpty ? null : cover,
              duration: Duration(
                milliseconds: (song['duration'] as num?)?.toInt() ?? 0,
              ),
              extra: {'id': '${song['id'] ?? ''}', 'source': 'wy'},
            );
          })
          .where((e) => e.id.isNotEmpty)
          .toList();

      if (tracks.isNotEmpty) _newSongCache = tracks;
      return tracks;
    } catch (_) {
      return const [];
    }
  }

  // ------------------------------------------------------------------
  // 推荐歌手（热门歌手）
  // ------------------------------------------------------------------
  Future<List<ArtistItem>> fetchArtists({int limit = 12}) async {
    final cached = _artistCache;
    if (cached != null && cached.isNotEmpty) return cached;

    List<ArtistItem> artists = const [];
    try {
      final json = await http.getJson(
        'https://music.163.com/api/artist/list',
        query: {'type': '-1', 'area': '-1', 'initial': '-1', 'limit': '$limit'},
        headers: _headers,
      );
      final list = json is Map ? json['artists'] : null;
      if (list is List) {
        artists = list
            .whereType<Map>()
            .map((raw) {
              final item = raw.cast<String, dynamic>();
              var avatar = '${item['img1v1Url'] ?? item['picUrl'] ?? ''}';
              // 接口返回 http://，Android 9+ 默认禁止明文，统一升级为 https
              if (avatar.startsWith('http://')) {
                avatar = avatar.replaceFirst('http://', 'https://');
              }
              return ArtistItem(
                id: '${item['id'] ?? ''}',
                name: '${item['name'] ?? ''}',
                avatar: avatar.isEmpty ? null : avatar,
              );
            })
            .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
            .toList();
      }
    } catch (_) {
      artists = const [];
    }

    if (artists.isNotEmpty) _artistCache = artists;
    return artists;
  }

  /// 歌手热门歌曲（点击歌手卡片时加载）。
  Future<List<MusicTrack>> fetchArtistSongs(String artistId) async {
    final json = await http.getJson(
      'https://music.163.com/api/v1/artist/$artistId',
      headers: _headers,
    );
    final list = json is Map ? json['hotSongs'] : null;
    if (list is! List) return const [];

    return list
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          final album = item['al'] is Map
              ? (item['al'] as Map).cast<String, dynamic>()
              : (item['album'] is Map
                    ? (item['album'] as Map).cast<String, dynamic>()
                    : const <String, dynamic>{});
          final artists = item['ar'] is List
              ? item['ar'] as List
              : (item['artists'] is List ? item['artists'] as List : const []);
          final artist = artists
              .whereType<Map>()
              .map((e) => '${e['name'] ?? ''}')
              .where((e) => e.isNotEmpty)
              .join(' / ');
          final durationMs =
              (item['dt'] as num?)?.toInt() ??
              (item['duration'] as num?)?.toInt() ??
              0;
          return MusicTrack(
            id: '${item['id'] ?? ''}',
            source: 'wy',
            title: '${item['name'] ?? '未知歌曲'}',
            artist: artist,
            album: '${album['name'] ?? ''}',
            cover: '${album['picUrl'] ?? ''}'.isEmpty
                ? null
                : '${album['picUrl']}',
            duration: Duration(milliseconds: durationMs),
            extra: {'id': '${item['id'] ?? ''}', 'source': 'wy'},
          );
        })
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  // ------------------------------------------------------------------
  // 今日推荐（每日新歌推荐）
  // ------------------------------------------------------------------
  Future<List<MusicTrack>> fetchDailySongs({int limit = 12}) async {
    final day = _today;
    if (_dailyDay == day && (_dailyCache?.isNotEmpty ?? false)) {
      return _dailyCache!;
    }

    // 当天已拉取过就复用（重启也有效），0 点后 key 变化自动重新请求；
    // 下拉刷新（feedRound > 0）时跳过本地缓存，换取新的一批。
    final key = 'rank.daily.$day';
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = feedRound == 0 ? prefs.getString(key) : null;
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw);
        if (list is List && list.isNotEmpty) {
          final tracks = list
              .whereType<Map>()
              .map((e) => MusicTrack.fromJson(e.cast<String, dynamic>()))
              .where((e) => e.id.isNotEmpty)
              .toList();
          if (tracks.isNotEmpty) {
            _dailyDay = day;
            _dailyCache = tracks;
            return tracks;
          }
        }
      }
    } catch (_) {}

    final json = await http.getJson(
      'https://music.163.com/api/personalized/newsong',
      query: {'limit': '${limit * 4}', 'type': 'recommend'},
      headers: _headers,
    );
    final list = json is Map ? json['result'] : null;
    if (list is! List) return const [];

    final all = list
        .whereType<Map>()
        .map((raw) {
          final song = raw['song'] is Map
              ? (raw['song'] as Map).cast<String, dynamic>()
              : raw.cast<String, dynamic>();
          final album = song['album'] is Map
              ? (song['album'] as Map).cast<String, dynamic>()
              : const <String, dynamic>{};
          final artists = song['artists'] is List
              ? (song['artists'] as List)
              : (song['ar'] is List ? song['ar'] as List : const []);
          final artist = artists
              .whereType<Map>()
              .map((e) => '${e['name'] ?? ''}')
              .where((e) => e.isNotEmpty)
              .join(' / ');
          final cover = '${album['picUrl'] ?? ''}';
          return MusicTrack(
            id: '${song['id'] ?? ''}',
            source: 'wy',
            title: '${song['name'] ?? '未知歌曲'}',
            artist: artist,
            album: '${album['name'] ?? ''}',
            cover: cover.isEmpty ? null : cover,
            duration: Duration(
              milliseconds: (song['duration'] as num?)?.toInt() ?? 0,
            ),
            extra: {'id': '${song['id'] ?? ''}', 'source': 'wy'},
          );
        })
        .where((e) => e.id.isNotEmpty)
        .toList();

    // 刷新去重：跳过前几轮已经推过的歌，不足时清空记录重新来
    var fresh = all.where((e) => !_seenSongs.contains(e.uid)).toList();
    if (fresh.length < limit) {
      _seenSongs.clear();
      fresh = all;
    }
    final result = fresh.take(limit).toList();
    for (final t in result) {
      _seenSongs.add(t.uid);
    }

    _dailyDay = day;
    _dailyCache = result;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        key,
        jsonEncode(result.map((e) => e.toJson()).toList()),
      );
    } catch (_) {}
    return result;
  }

  // ------------------------------------------------------------------
  // 歌曲
  // ------------------------------------------------------------------
  /// 只取歌单海报：我的歌单里导入的网易云歌单缺图 / 旧数据没存封面时兜底。
  /// 走的是和首页推荐歌单同一个官方接口，无需插件。
  Future<String?> fetchPlaylistCover(String id) async {
    try {
      final json = await http.getJson(
        'https://music.163.com/api/v6/playlist/detail',
        query: {
          'id': id,
          'n': '0',
          's': '0',
          'timestamp': '${DateTime.now().millisecondsSinceEpoch}',
        },
        headers: _headers,
      );
      final playlist = json is Map ? json['playlist'] : null;
      if (playlist is! Map) return null;
      var cover =
          '${playlist['coverImgUrl'] ?? playlist['coverUrl'] ?? playlist['picUrl'] ?? ''}'
              .trim();
      if (cover.isEmpty) return null;
      if (cover.startsWith('http://')) {
        cover = cover.replaceFirst('http://', 'https://');
      }
      if (!cover.contains('param=')) {
        cover = cover.contains('?')
            ? '$cover&param=240y240'
            : '$cover?param=240y240';
      }
      return cover;
    } catch (_) {
      return null;
    }
  }

  Future<List<MusicTrack>> fetchSongs(
    String playlistId, {
    int limit = 200,
  }) async {
    final json = await http.getJson(
      'https://music.163.com/api/v6/playlist/detail',
      query: {'id': playlistId, 'n': '$limit', 's': '8'},
      headers: _headers,
    );
    final playlist = json is Map ? json['playlist'] : null;
    final tracks = playlist is Map ? playlist['tracks'] : null;
    if (tracks is! List) return const [];

    return tracks
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          final album = item['al'] is Map
              ? (item['al'] as Map).cast<String, dynamic>()
              : (item['album'] is Map
                    ? (item['album'] as Map).cast<String, dynamic>()
                    : const <String, dynamic>{});
          final artists = item['ar'] is List
              ? (item['ar'] as List)
              : (item['artists'] is List ? item['artists'] as List : const []);
          final artist = artists
              .whereType<Map>()
              .map((e) => '${e['name'] ?? ''}')
              .where((e) => e.isNotEmpty)
              .join(' / ');
          final durationMs =
              (item['dt'] as num?)?.toInt() ??
              (item['duration'] as num?)?.toInt() ??
              0;
          return MusicTrack(
            id: '${item['id'] ?? ''}',
            source: 'wy',
            title: '${item['name'] ?? '未知歌曲'}',
            artist: artist,
            album: '${album['name'] ?? ''}',
            cover: '${album['picUrl'] ?? ''}'.isEmpty
                ? null
                : '${album['picUrl']}',
            duration: Duration(milliseconds: durationMs),
            extra: {'id': '${item['id'] ?? ''}', 'source': 'wy'},
          );
        })
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  // ------------------------------------------------------------------
  // 多平台榜单：网易云 + 酷狗 / 酷我 / QQ（后三者走 LX 音源取流）
  // ------------------------------------------------------------------

  /// 全部榜单：网易云 4 个 + QQ / 酷狗 / 苹果 / 汽水 各 3 个。
  Future<List<RankItem>> fetchAllRanks() async {
    final result = <RankItem>[];
    try {
      result.addAll((await fetchRanks()).take(4));
    } catch (_) {}
    result.addAll([
      // QQ 音乐（topid 已验证：4 流行指数 / 26 热歌 / 62 飙升）
      RankItem(id: '4', name: 'QQ 流行指数', platform: 'tx', update: '每周更新'),
      RankItem(id: '26', name: 'QQ 热歌榜', platform: 'tx', update: '每天更新'),
      RankItem(id: '62', name: 'QQ 飙升榜', platform: 'tx', update: '每天更新'),
      // 酷狗（8888 TOP500 / 6666 飙升 / 23784 新歌）
      RankItem(id: '8888', name: '酷狗 TOP500', platform: 'kg', update: '每天更新'),
      RankItem(id: '6666', name: '酷狗飙升榜', platform: 'kg', update: '每天更新'),
      RankItem(id: '23784', name: '酷狗新歌榜', platform: 'kg', update: '每天更新'),
      // 苹果（全部走中国区 most-played，三榜按名次分段，互不重复）
      RankItem(
        id: 'cn#0',
        name: 'Apple 中国热歌 1-30',
        platform: 'apple',
        update: '每天更新',
      ),
      RankItem(
        id: 'cn#30',
        name: 'Apple 中国热歌 31-60',
        platform: 'apple',
        update: '每天更新',
      ),
      RankItem(
        id: 'cn#60',
        name: 'Apple 中国热歌 61-90',
        platform: 'apple',
        update: '每天更新',
      ),
      // 汽水（无公开榜单目录）：按官方榜单名检索，结果按官方返回顺序，
      // 不再混推荐流 —— 之前每次点开顺序都不一样，看起来完全不像榜单。
      RankItem(id: 'hot', name: '汽水热歌榜', platform: 'qs', update: '每天更新'),
      RankItem(id: 'fresh', name: '汽水新歌榜', platform: 'qs', update: '每天更新'),
      RankItem(id: 'rise', name: '汽水飙升榜', platform: 'qs', update: '每天更新'),
    ]);
    // 兜底过滤：华为 / Embeat 不再出现在任何榜单列表里（含远端返回的）。
    return result
        .where((r) => rankPlatformVisible(r.platform))
        .toList(growable: false);
  }

  /// 各平台榜单（名称与顺序对齐小米音乐「排行榜」）。
  ///
  /// 小米音乐自己的榜单接口需要客户端签名，公网拿不到；它展示的其实就是
  /// 各平台官方榜（QQ / 酷狗 / 网易云 / 酷我），所以这里直接对接各平台
  /// 官方榜源，曲目与小米音乐里看到的同一份。
  static const Map<String, List<RankItem>> platformCharts = {
    'tx': [
      RankItem(id: '62', name: '飙升榜', platform: 'tx', update: '每天更新'),
      RankItem(id: '27', name: '新歌榜', platform: 'tx', update: '每天更新'),
      RankItem(id: '26', name: '热歌榜', platform: 'tx', update: '每天更新'),
      RankItem(id: '4', name: '流行指数榜', platform: 'tx', update: '每周更新'),
      RankItem(id: '63', name: 'DJ舞曲榜', platform: 'tx', update: '每周更新'),
      RankItem(id: '3', name: '欧美榜', platform: 'tx', update: '每周更新'),
      RankItem(id: '5', name: '内地榜', platform: 'tx', update: '每周更新'),
      RankItem(id: '6', name: '港台榜', platform: 'tx', update: '每周更新'),
    ],
    'wy': [
      RankItem(id: '19723756', name: '飙升榜', platform: 'wy', update: '每天更新'),
      RankItem(id: '3779629', name: '新歌榜', platform: 'wy', update: '每天更新'),
      RankItem(id: '3778678', name: '热歌榜', platform: 'wy', update: '每天更新'),
      RankItem(id: '2884035', name: '原创榜', platform: 'wy', update: '每周四更新'),
      RankItem(id: '71385702', name: '说唱榜', platform: 'wy', update: '每周四更新'),
      RankItem(id: '991319590', name: '民谣榜', platform: 'wy', update: '每周四更新'),
      RankItem(id: '1978921795', name: '电音榜', platform: 'wy', update: '每周四更新'),
      RankItem(id: '105201066', name: '欧美榜', platform: 'wy', update: '每周四更新'),
    ],
    'kg': [
      RankItem(id: '8888', name: 'TOP500', platform: 'kg', update: '每天更新'),
      RankItem(id: '6666', name: '飙升榜', platform: 'kg', update: '每天更新'),
      RankItem(id: '24971', name: 'DJ热歌榜', platform: 'kg', update: '每天更新'),
      RankItem(id: '52144', name: '短视频热歌榜', platform: 'kg', update: '每天更新'),
      RankItem(id: '37361', name: '酷狗识曲榜', platform: 'kg', update: '每天更新'),
      RankItem(id: '31308', name: '内地榜', platform: 'kg', update: '每周更新'),
      RankItem(id: '31313', name: '香港地区榜', platform: 'kg', update: '每周更新'),
    ],
  };

  /// 榜单预览缓存：同一榜单 15 分钟内只拉一次（首页卡片用前几首）。
  final Map<String, List<MusicTrack>> _chartCache = {};
  final Map<String, DateTime> _chartAt = {};

  /// 首页卡片：每个榜单的前 [limit] 首（并发拉，失败的榜直接跳过）。
  Future<List<({RankItem rank, List<MusicTrack> songs})>> fetchChartPreviews(
    String platform, {
    int limit = 3,
    bool force = false,
  }) async {
    if (!rankPlatformVisible(platform)) return const [];
    final charts = platformCharts[platform] ?? const <RankItem>[];
    if (charts.isEmpty) return const [];
    final all = await Future.wait(
      charts.map((rank) async {
        // 单榜最多等 8 秒：某个平台的接口挂了也不会拖住整屏。
        final songs = await _chartSongs(
          rank,
          limit: limit,
          force: force,
        ).timeout(const Duration(seconds: 8), onTimeout: () => const []);
        return (rank: rank, songs: songs);
      }),
    );
    return all.where((e) => e.songs.isNotEmpty).toList();
  }

  /// 单榜前 [limit] 首（带缓存；limit <= 0 表示全量）。
  Future<List<MusicTrack>> _chartSongs(
    RankItem rank, {
    int limit = 3,
    bool force = false,
  }) async {
    final key = '${rank.platform}|${rank.id}|$limit';
    final at = _chartAt[key];
    final cached = _chartCache[key];
    if (!force &&
        cached != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 15)) {
      return cached;
    }
    try {
      final songs = await fetchRankSongs(rank);
      final picked = limit > 0 ? songs.take(limit).toList() : songs;
      _chartCache[key] = picked;
      _chartAt[key] = DateTime.now();
      return picked;
    } catch (_) {
      return cached ?? const [];
    }
  }

  /// 榜单广场 / 单榜页：一次拿某榜全部曲目（不进缓存，避免占内存）。
  Future<List<MusicTrack>> fetchChartSongs(RankItem rank) =>
      fetchRankSongs(rank);

  /// 榜单不再支持的平台：华为音乐 / Embeat（音乐台综合源）。
  /// 它们的榜单要么接口需要登录、要么只是别的平台的聚合结果，
  /// 点进去经常整榜放不出声，产品要求从所有榜单入口里移除。
  static const Set<String> hiddenRankPlatforms = <String>{
    'hw',
    'huawei',
    'emb',
    'embeat',
    'gdemb',
    'gd',
  };

  /// 该平台是否允许出现在榜单里。
  static bool rankPlatformVisible(String platform) =>
      !hiddenRankPlatforms.contains(platform.trim().toLowerCase());

  Future<List<MusicTrack>> fetchRankSongs(RankItem rank) {
    if (!rankPlatformVisible(rank.platform)) {
      return Future.value(const <MusicTrack>[]);
    }
    switch (rank.platform) {
      case 'kg':
        return _kugouRank(rank.id);
      case 'kw':
        return int.tryParse(rank.id) != null
            ? _kuwoRank(rank.id)
            : _kuwoSearch(rank.id);
      case 'tx':
        return _qqRank(rank.id);
      case 'apple':
        return _appleRank(rank.id);
      default:
        return fetchSongs(rank.id);
    }
  }

  /// Apple 榜单缓存：RSS 一次返回 100 首，三个榜共用同一次请求，
  /// 避免点一个榜等一次网络（之前每榜各请求一次，慢且容易超时）。
  final Map<String, Future<List<MusicTrack>>> _appleFutures = {};

  Future<List<MusicTrack>> _appleAll(String country) {
    final key = country.isEmpty ? 'cn' : country;
    return _appleFutures.putIfAbsent(key, () => _fetchApple(key));
  }

  /// Apple Music 榜单（官方 marketing tools RSS，无需 token）。
  /// 只取中国区：RSS 的美区/日区在国内网络经常超时，
  /// 三个榜用 `国家#起始名次` 把中国区 Top100 切成三段，互不重复。
  Future<List<MusicTrack>> _appleRank(String id) async {
    final parts = id.split('#');
    final country = parts.first.isEmpty ? 'cn' : parts.first;
    final skip = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
    final tracks = await _appleAll(country);
    if (skip <= 0) return tracks.take(30).toList();
    if (skip >= tracks.length) return const [];
    return tracks.skip(skip).take(30).toList();
  }

  Future<List<MusicTrack>> _fetchApple(String country) async {
    final json = await http.getJson(
      'https://rss.applemarketingtools.com/api/v2/$country/music/'
      'most-played/100/songs.json',
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
      },
    );
    final feed = json is Map ? json['feed'] : null;
    final list = feed is Map ? feed['results'] : null;
    if (list is! List) return const [];

    final tracks = list
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          var cover = '${item['artworkUrl100'] ?? ''}';
          if (cover.contains('100x100')) {
            cover = cover.replaceAll('100x100', '300x300');
          }
          return MusicTrack(
            id: '${item['id'] ?? ''}',
            source: 'apple',
            title: '${item['name'] ?? '未知歌曲'}'.trim(),
            artist: '${item['artistName'] ?? ''}'.trim(),
            album: '${item['collectionName'] ?? item['albumName'] ?? ''}'
                .trim(),
            cover: cover.isEmpty ? null : cover,
            extra: {'region': country, 'preview': ''},
          );
        })
        .where((e) => e.id.isNotEmpty)
        .toList();

    return tracks;
  }

  /// 酷我按榜名词取歌：官方 musicList 现在要求 CSRF 签名，
  /// 改用老的 search 接口（无需鉴权，返回 MUSICRID 可直接取流）。
  Future<List<MusicTrack>> _kuwoSearch(String keyword) async {
    final raw = await http.getJson(
      'https://search.kuwo.cn/r.s',
      headers: {'User-Agent': 'Mozilla/5.0'},
      query: {
        'all': keyword,
        'ft': 'music',
        'itemset': 'web_2013',
        'client': 'kt',
        'pn': '0',
        'rn': '30',
        'rformat': 'json',
        'encoding': 'utf8',
        'vipver': '1',
      },
    );
    if (raw == null) return const [];
    dynamic decoded = raw;
    if (raw is String) {
      if (raw.isEmpty) return const [];
      try {
        decoded = jsonDecode(raw);
      } catch (_) {
        // 接口返回的是宽松 JSON（单引号），做一次简单替换再试
        try {
          decoded = jsonDecode(raw.replaceAll("'", '"'));
        } catch (_) {
          return const [];
        }
      }
    }
    final list = decoded is Map ? decoded['abslist'] : null;
    if (list is! List) return const [];

    String clean(String value) =>
        value.replaceAll('&nbsp;', ' ').replaceAll('&amp;', '&').trim();

    return list
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          final rid = '${item['MUSICRID'] ?? item['DC_TARGETID'] ?? ''}'
              .replaceAll('MUSIC_', '')
              .trim();
          var pic =
              '${item['web_albumpic_short'] ?? item['web_artistpic_short'] ?? ''}';
          if (pic.startsWith('/')) {
            pic = 'https://img4.kuwo.cn/star/albumcover$pic';
          }
          return MusicTrack(
            id: rid,
            source: 'kw',
            title: clean('${item['SONGNAME'] ?? '未知歌曲'}'),
            artist: clean('${item['ARTIST'] ?? ''}'),
            album: clean('${item['ALBUM'] ?? ''}'),
            cover: pic.isEmpty ? null : pic,
            duration: Duration(
              seconds: (item['DURATION'] as num?)?.toInt() ?? 0,
            ),
            extra: {
              'rid': rid,
              'musicrid': 'MUSIC_$rid',
              'id': rid,
              'songmid': rid,
              'hash': rid,
              'name': clean('${item['SONGNAME'] ?? ''}'),
              'singer': clean('${item['ARTIST'] ?? ''}'),
              'album': clean('${item['ALBUM'] ?? ''}'),
              'source': 'kw',
            },
          );
        })
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  Future<List<MusicTrack>> _kugouRank(String rankId) async {
    // mobilecdn 已基本不可用（请求直接超时），改用移动端榜单页的 JSON 接口，
    // 字段更全（带 hash / album_id / 歌手数组），取流也走同一套。
    dynamic json = await http.getJson(
      'https://m.kugou.com/rank/info/',
      query: {'rankid': rankId, 'page': '1', 'json': 'true'},
      headers: {
        'User-Agent':
            'Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) '
            'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 Mobile/15E148',
      },
    );
    // 酷狗在 JSON 外面包了一层 <!--KG_TAG_RES_START--> 注释，需要剥掉
    if (json is String) {
      final start = json.indexOf('{');
      final end = json.lastIndexOf('}');
      if (start >= 0 && end > start) {
        try {
          json = jsonDecode(json.substring(start, end + 1));
        } catch (_) {}
      }
    }
    final root = _asMapOf(json);
    var info = root['songs'];
    if (info is Map) info = info['list'];
    if (info is! List) info = _asMapOf(root['data'])['info'];
    if (info is! List) return const [];

    String artistOf(Map item) {
      final authors = item['authors'];
      if (authors is List) {
        final names = authors
            .whereType<Map>()
            .map((e) => '${e['author_name'] ?? ''}'.trim())
            .where((e) => e.isNotEmpty)
            .join('、');
        if (names.isNotEmpty) return names;
      }
      return '${item['singername'] ?? ''}';
    }

    return info
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          final hash = '${item['hash'] ?? ''}';
          final albumId = '${item['album_id'] ?? ''}';
          var title = '${item['songname'] ?? item['filename'] ?? '未知歌曲'}';
          final filename = '${item['filename'] ?? ''}';
          if (title.contains(' - ') && filename.isNotEmpty) {
            title = filename.split(' - ').last;
          }
          final singer = artistOf(item);
          return MusicTrack(
            id: hash,
            source: 'kg',
            title: title,
            artist: singer,
            album: '${item['album_name'] ?? ''}',
            cover: albumId.isEmpty
                ? null
                : 'https://imge.kugou.com/stdmusic/240/$albumId.jpg',
            duration: Duration(
              seconds: (item['duration'] as num?)?.toInt() ?? 0,
            ),
            extra: {
              'hash': hash,
              'album_id': albumId,
              'audio_id': item['audio_id'],
              'songname': '${item['songname'] ?? ''}',
              'singername': singer,
              'source': 'kg',
            },
          );
        })
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  Future<List<MusicTrack>> _kuwoRank(String bangId) async {
    // 酷我接口要求 Cookie 与 csrf 携带同一个 kw_token；
    // 用随机 token 双写即可通过校验（社区通用做法）。
    final token = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
    final json = await http.getJson(
      'https://www.kuwo.cn/api/www/bang/bang/musicList',
      query: {'bangId': bangId, 'pn': '1', 'rn': '30', 'httpsStatus': '1'},
      headers: {
        'Cookie': 'kw_token=$token',
        'csrf': token,
        'Referer': 'https://www.kuwo.cn/rankList',
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
      },
    );
    final list = _asMapOf(_asMapOf(json)['data'])['musicList'];
    if (list is! List) return const [];

    String clean(String value) =>
        value.replaceAll('&nbsp;', ' ').replaceAll('&amp;', '&').trim();

    return list
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          final rid = '${item['rid'] ?? item['musicrid'] ?? ''}'
              .replaceAll('MUSIC_', '')
              .trim();
          final pic = '${item['pic'] ?? ''}';
          return MusicTrack(
            id: rid,
            source: 'kw',
            title: clean('${item['name'] ?? '未知歌曲'}'),
            artist: clean('${item['artist'] ?? ''}'),
            album: clean('${item['album'] ?? ''}'),
            cover: pic.isEmpty
                ? null
                : (pic.startsWith('http://')
                      ? pic.replaceFirst('http://', 'https://')
                      : pic),
            duration: Duration(
              seconds: (item['duration'] as num?)?.toInt() ?? 0,
            ),
            extra: {
              'rid': rid,
              'musicrid': 'MUSIC_$rid',
              'id': rid,
              'songmid': rid,
              'hash': rid,
              'name': clean('${item['name'] ?? ''}'),
              'singer': clean('${item['artist'] ?? ''}'),
              'album': clean('${item['album'] ?? ''}'),
              'source': 'kw',
            },
          );
        })
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  Future<List<MusicTrack>> _qqRank(String topId) async {
    final json = await http.getJson(
      'https://c.y.qq.com/v8/fcg-bin/fcg_v8_toplist_cp.fcg',
      query: {
        'topid': topId,
        'format': 'json',
        'page': 'detail',
        'type': 'top',
        'song_begin': '0',
        'song_num': '30',
        'tpl': '3',
        'new_json': '1',
      },
      headers: {
        'Referer': 'https://y.qq.com/',
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
      },
    );
    final songlist = _asMapOf(json)['songlist'];
    if (songlist is! List) return const [];

    return songlist
        .whereType<Map>()
        .map((raw) {
          final item = _asMapOf(raw['data']).isEmpty
              ? raw.cast<String, dynamic>()
              : _asMapOf(raw['data']);
          final mid = '${item['songmid'] ?? item['mid'] ?? ''}';
          final album = _asMapOf(item['album']);
          final albumMid = '${item['albummid'] ?? album['mid'] ?? ''}';
          final singers = item['singer'];
          final artist = singers is List
              ? singers
                    .whereType<Map>()
                    .map((e) => '${e['name'] ?? ''}')
                    .where((e) => e.isNotEmpty)
                    .join(' / ')
              : '';
          return MusicTrack(
            id: mid,
            source: 'tx',
            title: '${item['songname'] ?? item['title'] ?? '未知歌曲'}',
            artist: artist,
            album: '${item['albumname'] ?? album['name'] ?? ''}',
            cover: albumMid.isEmpty
                ? null
                : 'https://y.gtimg.cn/music/photo_new/T002R150x150M000$albumMid.jpg',
            duration: Duration(
              seconds: (item['interval'] as num?)?.toInt() ?? 0,
            ),
            extra: {
              'songmid': mid,
              'hash': mid,
              'albumMid': albumMid,
              'strMediaMid': '${_asMapOf(item['file'])['media_mid'] ?? mid}',
              'source': 'tx',
            },
          );
        })
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  Map<String, dynamic> _asMapOf(dynamic value) {
    if (value is Map) return value.cast<String, dynamic>();
    return const <String, dynamic>{};
  }

  // ------------------------------------------------------------------
  // 分类搜索（歌手 / 专辑 / 歌单）
  // ------------------------------------------------------------------
  Future<List<ArtistItem>> searchArtists(
    String keyword, {
    int limit = 20,
  }) async {
    final json = await http.getJson(
      'https://music.163.com/api/search/get/web',
      query: {
        's': keyword,
        'type': '100',
        'offset': '0',
        'limit': '$limit',
        'total': 'true',
      },
      headers: _headers,
    );
    final result = json is Map ? json['result'] : null;
    final list = result is Map ? result['artists'] : null;
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          final pic = '${item['picUrl'] ?? item['img1v1Url'] ?? ''}';
          return ArtistItem(
            id: '${item['id'] ?? ''}',
            name: '${item['name'] ?? '未知歌手'}',
            avatar: pic.isEmpty
                ? null
                : (pic.startsWith('http://')
                      ? pic.replaceFirst('http://', 'https://')
                      : pic),
          );
        })
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  Future<List<RecommendedSheet>> searchPlaylists(
    String keyword, {
    int limit = 20,
  }) async {
    final json = await http.getJson(
      'https://music.163.com/api/search/get/web',
      query: {
        's': keyword,
        'type': '1000',
        'offset': '0',
        'limit': '$limit',
        'total': 'true',
      },
      headers: _headers,
    );
    final result = json is Map ? json['result'] : null;
    final list = result is Map ? result['playlists'] : null;
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          final pic = '${item['coverImgUrl'] ?? item['picUrl'] ?? ''}';
          return RecommendedSheet(
            id: '${item['id'] ?? ''}',
            name: '${item['name'] ?? '未知歌单'}',
            cover: pic.isEmpty
                ? null
                : (pic.startsWith('http://')
                      ? pic.replaceFirst('http://', 'https://')
                      : pic),
            playCount: (item['playCount'] as num?)?.toInt() ?? 0,
          );
        })
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  Future<List<MusicTrack>> fetchAlbumSongs(String albumId) async {
    final json = await http.getJson(
      'https://music.163.com/api/v1/album/$albumId',
      headers: _headers,
    );
    final album = json is Map ? json['album'] : null;
    final songs = album is Map ? album['songs'] : null;
    if (songs is! List) return const [];
    return songs
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          final artists = item['ar'] is List
              ? item['ar'] as List
              : (item['artists'] is List ? item['artists'] as List : const []);
          final artist = artists
              .whereType<Map>()
              .map((e) => '${e['name'] ?? ''}')
              .where((e) => e.isNotEmpty)
              .join(' / ');
          return MusicTrack(
            id: '${item['id'] ?? ''}',
            source: 'wy',
            title: '${item['name'] ?? '未知歌曲'}',
            artist: artist,
            album: '${album['name'] ?? ''}',
            cover: '${album['picUrl'] ?? ''}'.isEmpty
                ? null
                : '${album['picUrl']}',
            duration: Duration(
              milliseconds: (item['dt'] as num?)?.toInt() ?? 0,
            ),
            extra: {'id': '${item['id'] ?? ''}', 'source': 'wy'},
          );
        })
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  Future<List<RecommendedSheet>> searchAlbums(
    String keyword, {
    int limit = 20,
  }) async {
    final json = await http.getJson(
      'https://music.163.com/api/search/get/web',
      query: {
        's': keyword,
        'type': '10',
        'offset': '0',
        'limit': '$limit',
        'total': 'true',
      },
      headers: _headers,
    );
    final result = json is Map ? json['result'] : null;
    final list = result is Map ? result['albums'] : null;
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((raw) {
          final item = raw.cast<String, dynamic>();
          final pic = '${item['picUrl'] ?? item['blurPicUrl'] ?? ''}';
          return RecommendedSheet(
            id: '${item['id'] ?? ''}',
            name: '${item['name'] ?? '未知专辑'}',
            cover: pic.isEmpty
                ? null
                : (pic.startsWith('http://')
                      ? pic.replaceFirst('http://', 'https://')
                      : pic),
          );
        })
        .where((e) => e.id.isNotEmpty)
        .toList();
  }
}
