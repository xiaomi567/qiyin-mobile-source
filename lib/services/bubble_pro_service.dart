import 'package:dio/dio.dart';

import '../core/app_config.dart';
import '../models/music_track.dart';

/// 气泡水Pro 汽水数据服务。
///
/// 复用气泡水Pro 客户端同一套公网网关接口，给栖音首页提供：
/// - 三套汽水榜单（热歌榜 / 新歌榜 / 欧美榜）
/// - 汽水推荐流（三种模式 + 按风格漫游）
/// - 汽水精选歌单（不定时切换）
///
/// 注意取流：这里返回的 [MusicTrack] 一律用 source='sd'（栖音自营汽水源），
/// id 就是汽水数字 trackId，与栖音歌单导入汽水歌的方式完全一致，直接可播。
class BubbleProService {
  BubbleProService._();
  static final BubbleProService instance = BubbleProService._();

  late final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 8),
      // 关键：不要用 BubbleWater UA（那会触发签名校验）。用普通客户端头。
      headers: const {
        'Accept': 'application/json',
        'User-Agent': 'Dalvik/2.1.0 (Linux; U; Android 13)',
      },
    ),
  );

  final Map<String, List<BpTrack>> _cache = <String, List<BpTrack>>{};
  final Map<String, DateTime> _cacheAt = <String, DateTime>{};

  /// 发现页元数据单一缓存：榜单结构 / 歌单列表不常变，缓存 5 分钟。
  /// 首页「汽水排行榜」与「精选歌单」两个区块各调一次 discover()，
  /// 以前每次冷启动都并发打两次公网接口 —— 弱网下首屏多等一轮往返、
  /// 还多一份 JSON 解析占主 isolate。这里做 single-flight + 短缓存。
  Future<BpDiscover>? _discoverFuture;
  BpDiscover? _discoverCache;
  DateTime? _discoverAt;

  static BpTrack _trackOf(Map<String, dynamic> m) {
    final ms = (m['duration'] as num?)?.toInt() ?? 0;
    return BpTrack(
      id: '${m['id'] ?? ''}',
      name: '${m['name'] ?? '未知歌曲'}',
      artist: '${m['artist'] ?? ''}',
      album: '${m['album'] ?? ''}',
      cover: (m['cover'] as String?) ?? '',
      durationMs: ms,
    );
  }

  List<BpTrack> _parseTracks(dynamic raw) {
    if (raw is! List) return const <BpTrack>[];
    return raw
        .whereType<Map>()
        .map((e) => _trackOf(Map<String, dynamic>.from(e)))
        .where((t) => t.id.isNotEmpty)
        .toList(growable: false);
  }

  Future<Map<String, dynamic>?> _get(String url) async {
    try {
      final resp = await _dio.get<dynamic>(url);
      final data = resp.data;
      if (data is Map && data['ok'] == true && data['data'] is Map) {
        return Map<String, dynamic>.from(data['data'] as Map);
      }
    } catch (_) {}
    return null;
  }

  /// 发现页：三套榜单元数据 + 精选歌单（榜单只取描述，曲目按需拉取）。
  /// single-flight：并发调用共用同一个 Future，结果缓存 5 分钟。
  Future<BpDiscover> discover({bool force = false}) {
    final at = _discoverAt;
    final cached = _discoverCache;
    if (!force &&
        cached != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 5)) {
      return Future<BpDiscover>.value(cached);
    }
    final pending = _discoverFuture;
    if (pending != null && !force) return pending;
    final future = _fetchDiscover().whenComplete(() => _discoverFuture = null);
    _discoverFuture = future;
    return future;
  }

  Future<BpDiscover> _fetchDiscover() async {
    final data = await _get(AppConfig.bubbleProDiscover);
    if (data == null) {
      // 失败时保留上一次的缓存，避免每次下拉都重新打接口、列表闪一下。
      return _discoverCache ?? BpDiscover.empty();
    }
    final boards = (data['boards'] as List?) ?? const <dynamic>[];
    final playlists = (data['playlists'] as List?) ?? const <dynamic>[];
    final result = BpDiscover(
      boards: boards
          .whereType<Map>()
          .map((e) => BpBoard.fromJson(Map<String, dynamic>.from(e)))
          .where((b) => b.id.isNotEmpty)
          .toList(growable: false),
      playlists: playlists
          .whereType<Map>()
          .map((e) => BpPlaylist.fromJson(Map<String, dynamic>.from(e)))
          .where((p) => p.id.isNotEmpty)
          .toList(growable: false),
    );
    _discoverCache = result;
    _discoverAt = DateTime.now();
    return result;
  }

  /// 榜单整榜曲目（带短缓存，避免重复拉）。
  Future<List<BpTrack>> chart(BpBoard board, {bool force = false}) async {
    final key = 'chart:${board.id}';
    final hit = _cache[key];
    if (!force && hit != null && hit.isNotEmpty) return hit;
    final data = await _get(AppConfig.bubbleProChart(board.id));
    if (data == null) return hit ?? const <BpTrack>[];
    final list = _parseTracks(data['tracks']);
    if (list.isNotEmpty) {
      _cache[key] = list;
      _cacheAt[key] = DateTime.now();
    }
    return list.isNotEmpty ? list : (hit ?? const <BpTrack>[]);
  }

  /// 歌单详情曲目。
  Future<List<BpTrack>> playlist(BpPlaylist pl) async {
    final key = 'pl:${pl.id}';
    final hit = _cache[key];
    if (hit != null && hit.isNotEmpty) return hit;
    final data = await _get(AppConfig.bubbleProPlaylist(pl.id));
    if (data == null) return const <BpTrack>[];
    final list = _parseTracks(data['tracks']);
    if (list.isNotEmpty) _cache[key] = list;
    return list;
  }

  /// 推荐流：preference = fresh / familiar / default，scene 为风格 id。
  ///
  /// [refresh]=true 用于「播完 30 首续下一批」：跳过 5 分钟缓存、URL 带时间戳，
  /// 让网关/客户端都拿到真正的新一批，而不是同一批被 uid 去重后补不进队列、
  /// 播完就停。首屏点模式仍走缓存加速。
  Future<List<BpTrack>> feed({
    String? scene,
    String preference = 'default',
    bool refresh = false,
  }) async {
    final key = 'feed:${scene ?? preference}';
    final hit = _cache[key];
    final at = _cacheAt[key];
    // 推荐流缓存 5 分钟，避免每次点模式都重新拉；续批（refresh）时跳过。
    if (!refresh &&
        hit != null &&
        hit.isNotEmpty &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 5)) {
      return hit;
    }
    final resp = await _dio.get<dynamic>(
      AppConfig.bubbleProFeed(
        scene: scene,
        preference: preference,
        refresh: refresh,
      ),
    );
    final data = resp.data;
    if (data is Map && data['ok'] == true && data['items'] is List) {
      final list = _parseTracks(data['items']);
      if (list.isNotEmpty) {
        _cache[key] = list;
        _cacheAt[key] = DateTime.now();
        return list;
      }
    }
    // 续批拉空时不要回退旧缓存（那正是去重重灾区），交给上层重试。
    if (refresh) return const <BpTrack>[];
    return hit ?? const <BpTrack>[];
  }

  /// 官方场景目录缓存（45 个场景很少变，缓存 30 分钟；失败保留上次结果）。
  Future<List<BpMode>>? _modesFuture;
  List<BpMode>? _modesCache;
  DateTime? _modesAt;

  /// 气泡水Pro 官方「按风格漫游」场景目录（/api/qs/feed/modes，45 个带封面）。
  /// 首页画圈区的场景按钮动态取自这里，点开用 id 作为 scene 拉真实推荐流。
  Future<List<BpMode>> feedModes({bool force = false}) {
    final at = _modesAt;
    final cached = _modesCache;
    if (!force &&
        cached != null &&
        cached.isNotEmpty &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 30)) {
      return Future<List<BpMode>>.value(cached);
    }
    final pending = _modesFuture;
    if (pending != null && !force) return pending;
    final future = _fetchModes().whenComplete(() => _modesFuture = null);
    _modesFuture = future;
    return future;
  }

  Future<List<BpMode>> _fetchModes() async {
    try {
      final resp = await _dio.get<dynamic>(AppConfig.bubbleProModes);
      final data = resp.data;
      if (data is Map && data['ok'] == true && data['data'] is List) {
        final list = (data['data'] as List)
            .whereType<Map>()
            .map((e) => BpMode.fromJson(Map<String, dynamic>.from(e)))
            .where((m) => m.id.isNotEmpty)
            .toList(growable: false);
        if (list.isNotEmpty) {
          _modesCache = list;
          _modesAt = DateTime.now();
          return list;
        }
      }
    } catch (_) {}
    return _modesCache ?? const <BpMode>[];
  }

  /// 把气泡水曲目转成栖音可播曲目（source='sd' 走自营汽水源）。
  static MusicTrack toTrack(BpTrack t) => MusicTrack(
        id: t.id,
        source: 'sd',
        title: t.name,
        artist: t.artist,
        album: t.album,
        cover: t.cover.isEmpty ? null : t.cover,
        duration: t.durationMs > 0
            ? Duration(milliseconds: t.durationMs)
            : null,
      );
}

/// 气泡水Pro 官方场景（按风格漫游）：id 作为 scene 拉推荐流，cover 为封面。
class BpMode {
  final String id;
  final String name;
  final String group;
  final String cover;

  const BpMode({
    required this.id,
    required this.name,
    required this.group,
    required this.cover,
  });

  static String _coverUrl(dynamic c) {
    if (c is! Map) return '';
    final urls = (c['urls'] as List?) ?? const <dynamic>[];
    final uri = '${c['uri'] ?? ''}';
    if (urls.isEmpty || uri.isEmpty) return '';
    return '${urls.first}$uri';
  }

  factory BpMode.fromJson(Map<String, dynamic> m) => BpMode(
        id: '${m['id'] ?? ''}',
        name: '${m['name'] ?? ''}',
        group: '${m['group'] ?? ''}',
        cover: _coverUrl(m['coverUrl']),
      );
}

class BpTrack {
  final String id;
  final String name;
  final String artist;
  final String album;
  final String cover;
  final int durationMs;

  const BpTrack({
    required this.id,
    required this.name,
    required this.artist,
    required this.album,
    required this.cover,
    required this.durationMs,
  });
}

class BpBoard {
  final String id;
  final String name;
  final String desc;
  final String cover;

  const BpBoard({
    required this.id,
    required this.name,
    required this.desc,
    required this.cover,
  });

  factory BpBoard.fromJson(Map<String, dynamic> m) => BpBoard(
        id: '${m['id'] ?? ''}',
        name: '${m['name'] ?? '榜单'}',
        desc: '${m['desc'] ?? ''}',
        cover: '${m['cover'] ?? ''}',
      );
}

class BpPlaylist {
  final String id;
  final String name;
  final String cover;
  final int count;

  const BpPlaylist({
    required this.id,
    required this.name,
    required this.cover,
    required this.count,
  });

  factory BpPlaylist.fromJson(Map<String, dynamic> m) => BpPlaylist(
        id: '${m['id'] ?? ''}',
        name: '${m['name'] ?? '精选歌单'}',
        cover: '${m['cover'] ?? ''}',
        count: (m['count'] as num?)?.toInt() ?? 0,
      );
}

class BpDiscover {
  final List<BpBoard> boards;
  final List<BpPlaylist> playlists;

  const BpDiscover({required this.boards, required this.playlists});

  factory BpDiscover.empty() => const BpDiscover(
        boards: <BpBoard>[],
        playlists: <BpPlaylist>[],
      );
}
