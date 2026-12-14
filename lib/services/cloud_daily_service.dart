import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/music_track.dart';
import 'cloud_music_service.dart';
import 'qishui_car.dart';

/// 云播推荐的四家平台（汽水与汽水漫游共用同一套车机网关登录）。
enum CloudDailyProvider { qq, netease, kugou, qishui }

extension CloudDailyProviderX on CloudDailyProvider {
  /// 曲目音源标识：与曲库一致（QQ = tx / 网易 = wy / 酷狗 = kg / 汽水 = qishui_car）。
  String get source => switch (this) {
    CloudDailyProvider.qq => 'tx',
    CloudDailyProvider.netease => 'wy',
    CloudDailyProvider.kugou => 'kg',
    CloudDailyProvider.qishui => 'qishui_car',
  };

  String get label => switch (this) {
    CloudDailyProvider.qq => 'QQ音乐',
    CloudDailyProvider.netease => '网易云音乐',
    CloudDailyProvider.kugou => '酷狗音乐',
    CloudDailyProvider.qishui => '汽水音乐',
  };

  String get shortLabel => switch (this) {
    CloudDailyProvider.qq => 'QQ',
    CloudDailyProvider.netease => '网易云',
    CloudDailyProvider.kugou => '酷狗',
    CloudDailyProvider.qishui => '汽水',
  };

  /// 登录页 / 凭据校验用的平台标识（汽水走网关会话，没有 Cookie 概念）。
  CloudMusicProvider? get cloud => switch (this) {
    CloudDailyProvider.netease => CloudMusicProvider.netease,
    CloudDailyProvider.kugou => CloudMusicProvider.kugou,
    CloudDailyProvider.qq => null,
    CloudDailyProvider.qishui => null,
  };

  /// 是否与「云盘」共用同一份登录态。
  bool get usesCloudCookie => cloud != null;
}

/// 云播推荐：拉取各家平台的「每日 30 首」。
///
/// 三家都靠用户自己登录（Cookie / 网页扫码）后才有真正的个性化日推，
/// 所以这里统一用 Cookie 做鉴权，不碰账号密码：
/// - 网易云：`MUSIC_U`，走 `/api/v3/discovery/recommend/songs`；
/// - QQ音乐：`uin` + `qm_keyst`，走 musicu.fcg 的
///   `music.recommend.RecommendFeed/get_recommend_feed`，卡片 subtype 510
///   是当天的「每日 30 首」，再按 disstid 取歌单详情；
/// - 酷狗：`userid` + `token`，走 `api/v3/recommend/songs`。
///
/// 未登录 / 接口临时抽风时退回该平台的热歌榜（同样是 30 首真实在架歌曲），
/// 页面不会开天窗，只是文案会说明「登录后为专属日推」。
class CloudDailyService {
  CloudDailyService._();

  static final CloudDailyService instance = CloudDailyService._();

  static const String _qqCookieKey = 'clouddaily.qq.cookie';

  static const String _musicu = 'https://u.y.qq.com/cgi-bin/musicu.fcg';

  static const Map<String, String> _wyHeaders = {
    'Referer': 'https://music.163.com/',
    'Origin': 'https://music.163.com',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
  };

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 18),
      sendTimeout: const Duration(seconds: 10),
      followRedirects: true,
      validateStatus: (int? code) => code != null && code < 500,
    ),
  );

  final Map<CloudDailyProvider, List<MusicTrack>> _cache = {};
  final Map<CloudDailyProvider, String> _cacheDay = {};
  final Map<CloudDailyProvider, String> _cacheKind = {};
  final Map<CloudDailyProvider, bool> _rotated = {};

  /// 手动刷新时用来「换一批」的备用池（各平台热歌榜前 30）。
  final Map<CloudDailyProvider, List<MusicTrack>> _pool = {};

  /// 最近一次手动刷新的结果说明，UI 直接拿去提示用户。
  ///
  /// 之前刷新失败会直接把列表清空，看起来就是「点了一下刷新，歌全没了」；
  /// 现在失败保留旧结果，并通过这句话告诉用户为什么没变化。
  String lastRefreshHint = '';

  /// 当前这批是不是手动刷新「换」出来的（不是平台当天原样下发）。
  bool isRotated(CloudDailyProvider p) => _rotated[p] ?? false;

  /// 当天日期键（按本地 0 点翻转）。
  static String get today {
    final now = DateTime.now();
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '${now.year}-$m-$d';
  }

  // ------------------------------------------------------------- 登录凭据

  Future<String> cookie(CloudDailyProvider p) async {
    final cloud = p.cloud;
    if (cloud != null) {
      // 与「云盘」共用同一份登录态：用户在云盘里登过，这里直接可用。
      return CloudMusicService.instance.cookie(cloud);
    }
    if (p == CloudDailyProvider.qishui) {
      // 汽水没有 Cookie 概念：登录态存在车机网关（与汽水漫游同一套会话），
      // 这里只回一个非空占位，真正的鉴权由 QishuiCar 在请求头里带。
      final u = await QishuiCar.instance.status();
      return u == null ? '' : 'sessionid:${u.nickname}';
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_qqCookieKey) ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> setCookie(CloudDailyProvider p, String value) async {
    final text = value.trim();
    final cloud = p.cloud;
    if (cloud != null) {
      await CloudMusicService.instance.setCookie(cloud, text);
      return;
    }
    if (p == CloudDailyProvider.qishui) {
      // 汽水的「退出登录」直接断网关会话；写入没有意义。
      if (text.isEmpty) await QishuiCar.instance.logout();
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    if (text.isEmpty) {
      await prefs.remove(_qqCookieKey);
    } else {
      await prefs.setString(_qqCookieKey, text);
    }
  }

  Future<void> clearCookie(CloudDailyProvider p) => setCookie(p, '');

  bool looksValid(CloudDailyProvider p, String raw) {
    if (p == CloudDailyProvider.qishui) return raw.isNotEmpty;
    final cloud = p.cloud;
    if (cloud != null) {
      return CloudMusicService.instance.looksValid(cloud, raw);
    }
    return _qqUin(raw).isNotEmpty && _cookie(raw, 'qm_keyst').isNotEmpty;
  }

  Future<bool> hasLogin(CloudDailyProvider p) async {
    if (p == CloudDailyProvider.qishui) {
      return await QishuiCar.instance.status() != null;
    }
    return looksValid(p, await cookie(p));
  }

  /// 已登录时的账号昵称 / uid（只用来在卡片上显示，取不到就空）。
  Future<String> accountName(CloudDailyProvider p) async {
    if (p == CloudDailyProvider.qishui) {
      final u = await QishuiCar.instance.status();
      return u?.nickname ?? '';
    }
    final ck = await cookie(p);
    if (ck.isEmpty) return '';
    switch (p) {
      case CloudDailyProvider.qq:
        final uin = _qqUin(ck);
        return uin.isEmpty ? '' : 'QQ $uin';
      case CloudDailyProvider.kugou:
        final uid = _cookie(ck, 'userid');
        return uid.isEmpty ? '' : '酷狗 $uid';
      case CloudDailyProvider.netease:
        return '网易云已连接';
      case CloudDailyProvider.qishui:
        return '';
    }
  }

  // ------------------------------------------------------------- 取每日 30 首

  /// [force] = true 时无视当天缓存（手动点刷新）。
  ///
  /// 刷新的两条硬规则：
  /// 1. 请求失败**不清空**已有结果，回退上次缓存并给出提示；
  /// 2. 当天接口下发的还是同一批时，从同平台备用池**换一批**——每日推荐
  ///    本身每天 0 点才整体更新，不换的话用户点刷新会觉得「没反应」。
  Future<List<MusicTrack>> fetchDaily(
    CloudDailyProvider provider, {
    int limit = 30,
    bool force = false,
  }) async {
    final day = today;
    if (!force &&
        _cacheDay[provider] == day &&
        (_cache[provider]?.isNotEmpty ?? false)) {
      return _take(_cache[provider]!, limit);
    }

    final prefs = await SharedPreferences.getInstance();
    if (!force) {
      final cached = _readCached(prefs, provider, day);
      if (cached != null && cached.isNotEmpty) return _take(cached, limit);
    }

    final ck = await cookie(provider);
    final fresh = await _fetchFresh(provider, ck);
    final old = _cacheDay[provider] == day
        ? (_cache[provider] ?? const <MusicTrack>[])
        : (_readCached(prefs, provider, day) ?? const <MusicTrack>[]);

    if (!force) {
      if (fresh.tracks.isEmpty) return const [];
      _remember(provider, day, fresh.tracks, fresh.kind, rotated: false);
      await _persist(prefs, provider, day, fresh.tracks, fresh.kind,
          rotated: false);
      return _take(fresh.tracks, limit);
    }

    // ---------------------------------------------------------- 手动刷新
    if (fresh.tracks.isEmpty) {
      // 接口临时抽风 / 风控 / Cookie 失效：宁可留旧数据，也不要把页面刷空。
      if (old.isNotEmpty) {
        lastRefreshHint = '刷新失败，已保留上次结果';
        return _take(old, limit);
      }
      lastRefreshHint = '刷新失败，请稍后再试';
      return const [];
    }

    var list = fresh.tracks;
    var rotated = false;
    if (old.isNotEmpty && _overlap(list, old) >= 0.9) {
      final pool = await _fallbackPool(provider, ck);
      final next = _rotate(list, pool, limit: 30);
      if (next.length >= 8 && _overlap(next, old) < 0.9) {
        list = next;
        rotated = true;
        lastRefreshHint = '已为你换一批 · 每天 0 点整体更新';
      } else {
        lastRefreshHint = '今日推荐每天 0 点更新，今天的内容没有变化';
      }
    } else {
      lastRefreshHint = old.isEmpty ? '已刷新今日推荐' : '已更新今日推荐';
    }

    _remember(provider, day, list, fresh.kind, rotated: rotated);
    await _persist(prefs, provider, day, list, fresh.kind, rotated: rotated);
    return _take(list, limit);
  }

  /// 这一批是「真·日推」还是「热歌榜兜底」。
  bool isChart(CloudDailyProvider p) => _cacheKind[p] == 'chart';

  /// 取「当天最新」的一批：日推优先，接口异常时仍然走热歌榜兜底。
  ///
  /// 以前整个 switch 套在一个 try 里，日推接口一抛异常就直接落到
  /// `tracks = const []`，热歌榜兜底根本没机会执行 —— 刷新后页面变空
  /// 就是这个原因。
  Future<({List<MusicTrack> tracks, String kind})> _fetchFresh(
    CloudDailyProvider provider,
    String ck,
  ) async {
    switch (provider) {
      case CloudDailyProvider.netease:
        final daily = await _guard(() => _neteaseDaily(ck));
        if (daily.isNotEmpty) return (tracks: daily, kind: 'daily');
        return (tracks: await _guard(_neteaseChart), kind: 'chart');
      case CloudDailyProvider.qq:
        final daily = await _guard(() => _qqDaily(ck));
        if (daily.isNotEmpty) return (tracks: daily, kind: 'daily');
        return (tracks: await _guard(() => _qqChart(ck)), kind: 'chart');
      case CloudDailyProvider.kugou:
        // 先走真正的「每日推荐」（服务端按账号口味下发 30 首，未登录也能拿到
        // 一份当日推荐），拿不到才退回热歌榜。
        final daily = await _guard(() => _kugouDaily(ck));
        if (daily.isNotEmpty) return (tracks: daily, kind: 'daily');
        return (tracks: await _guard(_kugouChart), kind: 'chart');
      case CloudDailyProvider.qishui:
        final daily = await _guard(_qishuiDaily);
        return (tracks: daily, kind: daily.isEmpty ? 'chart' : 'daily');
    }
  }

  Future<List<MusicTrack>> _guard(Future<List<MusicTrack>> Function() run) async {
    try {
      return await run();
    } catch (_) {
      return const [];
    }
  }

  /// 换一批的备用池：各平台两张公开榜单（热歌 + 新歌 / TOP），去重后约 60 首。
  ///
  /// 只用一张榜单时，如果日推里已经包含大部分热歌，就没歌可换；两张榜单
  /// 交叉后素材足够，刷新几次也不会重复。
  Future<List<MusicTrack>> _fallbackPool(
    CloudDailyProvider provider,
    String ck,
  ) async {
    final cached = _pool[provider];
    if (cached != null && cached.isNotEmpty) return cached;
    final pool = <MusicTrack>[];
    switch (provider) {
      case CloudDailyProvider.netease:
        pool.addAll(await _guard(_neteaseChart));
        pool.addAll(await _guard(() => _neteaseChart(id: '19723756')));
      case CloudDailyProvider.qq:
        pool.addAll(await _guard(() => _qqChart(ck)));
        pool.addAll(await _guard(() => _qqChart(ck, topId: '4')));
      case CloudDailyProvider.kugou:
        pool.addAll(await _guard(_kugouChart));
        pool.addAll(await _guard(() => _kugouChart(rankId: '6666')));
      case CloudDailyProvider.qishui:
        // 汽水每次请求拿到的是新流，不需要池子。
        break;
    }
    // 两张榜单会有重复曲目，按 uid 去重后再缓存。
    final seen = <String>{};
    final uniq = pool.where((e) => seen.add(e.uid)).toList();
    if (uniq.isNotEmpty) _pool[provider] = uniq;
    return uniq;
  }

  /// 保留今日最核心的 3 首，其余用备用池按时间偏移轮换填满，凑够 30 首。
  ///
  /// 只保留 3 首是为了首页那块两列预览（取前 6 首）也能看到新歌——保留
  /// 太多的话用户点完刷新，首屏 6 格和刷新前一模一样，还是会觉得没反应。
  List<MusicTrack> _rotate(
    List<MusicTrack> base,
    List<MusicTrack> pool, {
    int limit = 30,
  }) {
    if (pool.isEmpty) return base;
    final head = base.length <= 3 ? base : base.sublist(0, 3);
    final out = <MusicTrack>[...head];
    final seen = out.map((e) => e.uid).toSet();
    final cand = pool.where((e) => !seen.contains(e.uid)).toList();
    if (cand.isEmpty) return base;
    final start = (DateTime.now().millisecondsSinceEpoch ~/ 1000) % cand.length;
    for (var i = 0; i < cand.length && out.length < limit; i++) {
      final t = cand[(start + i) % cand.length];
      if (seen.add(t.uid)) out.add(t);
    }
    for (final t in base) {
      if (out.length >= limit) break;
      if (seen.add(t.uid)) out.add(t);
    }
    return out;
  }

  /// a 里有多少比例也出现在 b 里（判断「接口给的还是不是同一批」）。
  double _overlap(List<MusicTrack> a, List<MusicTrack> b) {
    if (a.isEmpty || b.isEmpty) return 0;
    final s = b.map((e) => e.uid).toSet();
    return a.where((e) => s.contains(e.uid)).length / a.length;
  }

  void _remember(
    CloudDailyProvider p,
    String day,
    List<MusicTrack> tracks,
    String kind, {
    required bool rotated,
  }) {
    _cache[p] = tracks;
    _cacheDay[p] = day;
    _cacheKind[p] = kind;
    _rotated[p] = rotated;
  }

  /// 读当天的磁盘缓存（命中时顺带填回内存，省一次请求）。
  List<MusicTrack>? _readCached(
    SharedPreferences prefs,
    CloudDailyProvider p,
    String day,
  ) {
    final key = 'clouddaily.cache.${p.name}.$day';
    try {
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) return null;
      final obj = jsonDecode(raw);
      if (obj is! Map || obj['tracks'] is! List) return null;
      final tracks = (obj['tracks'] as List)
          .whereType<Map>()
          .map((e) => MusicTrack.fromJson(e.cast<String, dynamic>()))
          .where((e) => e.id.isNotEmpty)
          .toList();
      if (tracks.isEmpty) return null;
      _remember(
        p,
        day,
        tracks,
        '${obj['kind'] ?? 'daily'}',
        rotated: obj['rotated'] == true,
      );
      return tracks;
    } catch (_) {
      return null;
    }
  }

  Future<void> _persist(
    SharedPreferences prefs,
    CloudDailyProvider p,
    String day,
    List<MusicTrack> tracks,
    String kind, {
    required bool rotated,
  }) async {
    final key = 'clouddaily.cache.${p.name}.$day';
    try {
      // 只保留当天：顺手清掉前几天的键，避免 prefs 越攒越大。
      for (final k in prefs.getKeys().toList()) {
        if (k.startsWith('clouddaily.cache.${p.name}.') && k != key) {
          await prefs.remove(k);
        }
      }
      await prefs.setString(
        key,
        jsonEncode({
          'kind': kind,
          'rotated': rotated,
          'tracks': tracks.take(60).map((e) => e.toJson()).toList(),
        }),
      );
    } catch (_) {}
  }

  List<MusicTrack> _take(List<MusicTrack> all, int limit) =>
      all.length <= limit ? all : all.sublist(0, limit);

  // ------------------------------------------------------------------ 网易云

  Future<List<MusicTrack>> _neteaseDaily(String ck) async {
    final json = await _postJson(
      'https://music.163.com/api/v3/discovery/recommend/songs',
      const <String, dynamic>{},
      headers: {
        ..._wyHeaders,
        'Cookie': ck.isEmpty ? 'os=pc; appver=2.0.2' : ck,
      },
    );
    final data = json is Map ? json['data'] : null;
    final list = data is Map ? data['dailySongs'] : null;
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((raw) => _wyTrack(raw.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  Future<List<MusicTrack>> _neteaseChart({String id = '3778678'}) async {
    final json = await _getJson(
      'https://music.163.com/api/v6/playlist/detail',
      query: {'id': id, 'n': '60', 's': '8'},
      headers: _wyHeaders,
    );
    final playlist = json is Map ? json['playlist'] : null;
    final list = playlist is Map ? playlist['tracks'] : null;
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((raw) => _wyTrack(raw.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  MusicTrack _wyTrack(Map<String, dynamic> s) {
    final al = s['al'] is Map
        ? (s['al'] as Map).cast<String, dynamic>()
        : (s['album'] is Map
              ? (s['album'] as Map).cast<String, dynamic>()
              : const <String, dynamic>{});
    final ar = s['ar'] is List
        ? s['ar'] as List
        : (s['artists'] is List ? s['artists'] as List : const []);
    final artist = ar
        .whereType<Map>()
        .map((e) => '${e['name'] ?? ''}'.trim())
        .where((e) => e.isNotEmpty)
        .join(' / ');
    var cover = '${al['picUrl'] ?? s['picUrl'] ?? ''}';
    if (cover.startsWith('http://')) {
      cover = cover.replaceFirst('http://', 'https://');
    }
    final id = '${s['id'] ?? ''}';
    return MusicTrack(
      id: id,
      source: 'wy',
      title: '${s['name'] ?? '未知歌曲'}',
      artist: artist,
      album: '${al['name'] ?? ''}',
      cover: cover.isEmpty ? null : cover,
      duration: Duration(
        milliseconds:
            (s['dt'] as num? ?? s['duration'] as num?)?.toInt() ?? 0,
      ),
      extra: {'id': id, 'source': 'wy'},
    );
  }

  // -------------------------------------------------------------------- QQ

  Future<List<MusicTrack>> _qqDaily(String ck) async {
    final uin = _qqUin(ck);
    final json = await _postJson(_musicu, <String, dynamic>{
      'comm': {'ct': 24, 'cv': 0, 'uin': uin.isEmpty ? '0' : uin},
      'req': {
        'module': 'music.recommend.RecommendFeed',
        'method': 'get_recommend_feed',
        'param': {
          'direction': 0,
          'page': 1,
          'v_cache': <String>[],
          'v_uniq': <String>[],
          's_num': 0,
        },
      },
    }, headers: _qqHeaders(ck));
    final disstid = _qqDailyDissId(json);
    if (disstid == null) return const [];
    return _qqDiss(disstid, ck);
  }

  /// 从推荐流里找出「今天的每日 30 首」卡片（subtype 510），返回歌单 id。
  ///
  /// 未登录时接口只会给歌单 / 视频卡片，拿不到 510，这时返回 null 让上层兜底。
  String? _qqDailyDissId(dynamic json) {
    final data = json is Map ? json['req'] : null;
    final body = data is Map ? data['data'] : null;
    final shelves = body is Map ? body['v_shelf'] : null;
    if (shelves is! List) return null;

    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day)
        .millisecondsSinceEpoch ~/
        1000;
    String? fallback;
    for (final shelf in shelves.whereType<Map>()) {
      final niches = shelf['v_niche'];
      if (niches is! List) continue;
      for (final niche in niches.whereType<Map>()) {
        final cards = niche['v_card'];
        if (cards is! List) continue;
        for (final card in cards.whereType<Map>()) {
          final subtype = (card['subtype'] as num?)?.toInt() ?? 0;
          if (subtype != 510) continue;
          final id = '${card['id'] ?? ''}'.trim();
          if (id.isEmpty) continue;
          final time = (card['time'] as num?)?.toInt() ?? 0;
          // 卡片 time 必须是今天（服务端按上海时区给），否则是昨天的缓存。
          if (time >= todayStart - 3600 * 6) return id;
          fallback ??= id;
        }
      }
    }
    return fallback;
  }

  Future<List<MusicTrack>> _qqDiss(String disstid, String ck) async {
    final json = await _postJson(_musicu, <String, dynamic>{
      'comm': {'ct': 24, 'cv': 0, 'uin': _qqUin(ck)},
      'req': {
        'module': 'music.srfDissInfo.DissInfo',
        'method': 'CgiGetDiss',
        'param': {
          'disstid': int.tryParse(disstid) ?? disstid,
          'dirid': 0,
          'tag': 1,
          'song_begin': 0,
          'song_num': 30,
          'userinfo': 1,
        },
      },
    }, headers: _qqHeaders(ck));
    final req = json is Map ? json['req'] : null;
    final data = req is Map ? req['data'] : null;
    final list = data is Map ? data['songlist'] : null;
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((raw) => _qqTrack(raw.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  /// 兜底：QQ 榜单前 30（默认 topId 26 热歌榜，4 是新歌榜）。
  Future<List<MusicTrack>> _qqChart(String ck, {String topId = '26'}) async {
    final json = await _getJson(
      'https://c.y.qq.com/v8/fcg-bin/fcg_v8_toplist_cp.fcg',
      query: {
        'topid': topId,
        'page': 'detail',
        'type': 'top',
        'song_begin': '0',
        'song_num': '30',
        'format': 'json',
        'inCharset': 'utf8',
        'outCharset': 'utf-8',
        'platform': 'yqq',
        'needNewCode': '0',
      },
      headers: {
        'Referer': 'https://y.qq.com/',
        ...ck.isEmpty ? const <String, String>{} : {'Cookie': ck},
      },
    );
    final list = json is Map ? json['songlist'] : null;
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((raw) {
          final inner = raw['data'];
          return _qqTrack(
            inner is Map
                ? inner.cast<String, dynamic>()
                : raw.cast<String, dynamic>(),
          );
        })
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  MusicTrack _qqTrack(Map<String, dynamic> item) {
    final mid = '${item['mid'] ?? item['songmid'] ?? ''}';
    final album = item['album'] is Map
        ? (item['album'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final albumMid = '${item['albummid'] ?? album['mid'] ?? ''}';
    final singers = item['singer'];
    final artist = singers is List
        ? singers
              .whereType<Map>()
              .map((e) => '${e['name'] ?? ''}'.trim())
              .where((e) => e.isNotEmpty)
              .join(' / ')
        : '';
    final file = item['file'] is Map
        ? (item['file'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final mediaMid = '${file['media_mid'] ?? mid}';
    return MusicTrack(
      id: mid,
      source: 'tx',
      title: '${item['name'] ?? item['title'] ?? item['songname'] ?? '未知歌曲'}',
      artist: artist,
      album: '${album['name'] ?? item['albumname'] ?? ''}',
      cover: albumMid.isEmpty
          ? null
          : 'https://y.gtimg.cn/music/photo_new/T002R300x300M000$albumMid.jpg',
      duration: Duration(
        seconds: (item['interval'] as num?)?.toInt() ?? 0,
      ),
      extra: {
        'songmid': mid,
        'mid': mid,
        'hash': mid,
        'albumMid': albumMid,
        'strMediaMid': mediaMid,
        'source': 'tx',
      },
    );
  }

  Map<String, String> _qqHeaders(String ck) => {
    'Referer': 'https://y.qq.com/',
    'Origin': 'https://y.qq.com',
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
    if (ck.isNotEmpty) 'Cookie': ck,
  };

  String _qqUin(String ck) {
    final raw = _cookie(ck, 'uin').isNotEmpty
        ? _cookie(ck, 'uin')
        : _cookie(ck, 'wxuin');
    return raw.replaceAll(RegExp(r'^[oO]'), '').replaceAll(RegExp(r'\D'), '');
  }

  // ------------------------------------------------------------------ 酷狗

  /// 酷狗「每日推荐」：gateway `/everyday_song_recommend`。
  ///
  /// 这是 App 首页那条「每日推荐」的真实来源（每天 0 点按日期切换），
  /// 带 token 时是按账号口味，未登录时是一份公共的当日推荐；
  /// 比原来的热歌榜兜底准确得多，所以优先走它。
  Future<List<MusicTrack>> _kugouDaily(String ck) async {
    final uid = _cookie(ck, 'userid');
    final token = _cookie(ck, 'token');
    final json = await _kgGatewayPost(
      '/everyday_song_recommend',
      query: {'platform': 'ios', 'plat': '1'},
      body: const <String, dynamic>{},
      router: 'everydayrec.service.kugou.com',
      userid: uid,
      token: token,
    );
    final data = json is Map ? json['data'] : null;
    final list = data is Map ? data['song_list'] : null;
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((raw) => _kgTrack(raw.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  /// 酷狗网关签名请求：signature = MD5(盐 + 排序参数串 + body + 盐)。
  Future<dynamic> _kgGatewayPost(
    String path, {
    Map<String, String> query = const <String, String>{},
    Map<String, dynamic> body = const <String, dynamic>{},
    required String router,
    String userid = '',
    String token = '',
  }) async {
    final ct = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
    final mid = CloudMusicService.kugouMid;
    final params = <String, String>{
      'appid': '1005',
      'clientver': '20489',
      'clienttime': ct,
      'dfid': '-',
      'mid': mid,
      'uuid': '-',
      ...query,
      if (userid.isNotEmpty) 'userid': userid,
      if (token.isNotEmpty) 'token': token,
    };
    final raw = body.isEmpty ? '' : jsonEncode(body);
    final keys = params.keys.toList()..sort();
    final joined = keys.map((String k) => '$k=${params[k]}').join();
    params['signature'] = CloudMusicService.kugouSignAndroid(joined, raw);
    final r = await _dio.post<String>(
      'https://gateway.kugou.com$path',
      queryParameters: params,
      data: raw.isEmpty ? null : raw,
      options: Options(
        headers: <String, String>{
          'User-Agent':
              'Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi',
          'x-router': router,
          if (raw.isNotEmpty) 'Content-Type': 'application/json',
          'mid': mid,
          'dfid': '-',
          'clienttime': ct,
        },
        responseType: ResponseType.plain,
      ),
    );
    return _decode(r.data);
  }

  /// 兜底：酷狗榜单前 30（默认 rankid 8888 热歌榜，6666 是酷狗TOP500）。
  Future<List<MusicTrack>> _kugouChart({String rankId = '8888'}) async {
    final json = await _getJson(
      'https://mobileservice.kugou.com/api/v3/rank/song',
      query: {
        'rankid': rankId,
        'page': '1',
        'pagesize': '30',
        'plat': '0',
        'version': '8000',
      },
      headers: const {
        'User-Agent': 'KuGou2012-9020-ExpandBusiness-minidownload',
      },
      stripKugouTag: true,
    );
    final data = json is Map ? json['data'] : null;
    final list = data is Map ? data['info'] : null;
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((raw) => _kgTrack(raw.cast<String, dynamic>()))
        .where((e) => e.id.isNotEmpty)
        .toList();
  }

  MusicTrack _kgTrack(Map<String, dynamic> item) {
    final hash = '${item['hash'] ?? ''}';
    final albumId = '${item['album_id'] ?? ''}';
    var title = '${item['songname'] ?? item['filename'] ?? '未知歌曲'}';
    final filename = '${item['filename'] ?? ''}';
    if (title.contains(' - ') && filename.isNotEmpty) {
      title = filename.split(' - ').last;
    }
    // 日推 / 热歌两套结构：authors[] / singerinfo[] / singername 三选一。
    var artist = '';
    final authors = item['authors'];
    if (authors is List) {
      artist = authors
          .whereType<Map>()
          .map((e) => '${e['author_name'] ?? ''}'.trim())
          .where((e) => e.isNotEmpty)
          .join('、');
    }
    if (artist.isEmpty) {
      final singers = item['singerinfo'];
      if (singers is List) {
        artist = singers
            .whereType<Map>()
            .map((e) => '${e['name'] ?? ''}'.trim())
            .where((e) => e.isNotEmpty)
            .join('、');
      }
    }
    if (artist.isEmpty) artist = '${item['singername'] ?? ''}';
    if (artist.isEmpty && filename.contains(' - ')) {
      artist = filename.split(' - ').first.trim();
    }
    // 封面：每日推荐给的是 `sizable_cover`，热歌榜给 `album_sizable_cover`，
    // 另有 `trans_param.union_cover / cpy_cover`、`album_info.sizable_cover`
    // 几套写法，逐个兜（都带 {size} 占位）。以前只认 album_sizable_cover，
    // 日推整批就没有封面。
    var cover = '';
    final trans = item['trans_param'] is Map
        ? (item['trans_param'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final albumInfo = item['album_info'] is Map
        ? (item['album_info'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    for (final raw in <dynamic>[
      item['album_sizable_cover'],
      item['sizable_cover'],
      item['cover'],
      trans['union_cover'],
      trans['cpy_cover'],
      albumInfo['sizable_cover'],
      albumInfo['cover'],
    ]) {
      final s = '${raw ?? ''}'.trim();
      if (s.startsWith('http')) {
        cover = s;
        break;
      }
    }
    cover = cover.replaceAll('{size}', '240');
    if (cover.isEmpty && albumId.isNotEmpty) {
      cover = 'https://imge.kugou.com/stdmusic/240/$albumId.jpg';
    }
    if (cover.startsWith('http://')) {
      cover = cover.replaceFirst('http://', 'https://');
    }
    // duration 是秒；日推给的是 timelength（毫秒）或 time_length（秒），
    // 别混着算。
    final sec =
        (item['duration'] as num?)?.toInt() ??
        (item['time_length'] as num?)?.toInt() ??
        0;
    final ms = (item['timelength'] as num?)?.toInt() ?? 0;
    return MusicTrack(
      id: hash,
      source: 'kg',
      title: title,
      artist: artist,
      album: '${item['album_name'] ?? ''}',
      cover: cover.isEmpty ? null : cover,
      duration: sec > 0
          ? Duration(seconds: sec)
          : (ms > 0 ? Duration(milliseconds: ms) : null),
      extra: {
        'hash': hash,
        'album_id': albumId,
        'audio_id': item['audio_id'],
        'songname': '${item['songname'] ?? ''}',
        'singername': artist,
        'source': 'kg',
      },
    );
  }

  // ---------------------------------------------------------------- 汽水音乐

  /// 汽水「每日推荐」：车机网关的账号推荐流（与汽水漫游同一套登录）。
  ///
  /// 同时取「推荐」与「熟悉」两条流交错合并，避免一批里全是没听过的新歌
  /// 或全是老歌；两条都拿不到才算失败。
  Future<List<MusicTrack>> _qishuiDaily() async {
    final results = await Future.wait(<Future<List<QishuiCarSong>>>[
      QishuiCar.instance
          .feedTracks(preference: 'recommend', limit: 30)
          .timeout(const Duration(seconds: 12), onTimeout: () => const []),
      QishuiCar.instance
          .feedTracks(preference: 'familiar', limit: 30)
          .timeout(const Duration(seconds: 12), onTimeout: () => const []),
    ]);
    final primary = results[0];
    final familiar = results[1];
    final out = <MusicTrack>[];
    final seen = <String>{};

    // 1:1 交错：推荐第 1 首 → 熟悉第 1 首 → 推荐第 2 首 …
    for (var i = 0; i < 30; i++) {
      if (i < primary.length) {
        final s = primary[i];
        if (seen.add(s.id)) out.add(_qishuiTrack(s));
      }
      if (i < familiar.length) {
        final s = familiar[i];
        if (seen.add(s.id)) out.add(_qishuiTrack(s));
      }
      if (out.length >= 30) break;
    }
    return out.take(30).toList();
  }

  MusicTrack _qishuiTrack(QishuiCarSong s) => MusicTrack(
    id: s.id,
    source: 'qishui_car',
    title: s.name,
    artist: s.artist,
    album: s.album,
    cover: s.cover.isEmpty ? null : s.cover,
    duration: s.durationMs > 0 ? Duration(milliseconds: s.durationMs) : null,
  );

  // ------------------------------------------------------------------ 工具

  Future<dynamic> _postJson(
    String url,
    Map<String, dynamic> body, {
    Map<String, String>? headers,
  }) async {
    final r = await _dio.post<String>(
      url,
      data: jsonEncode(body),
      options: Options(
        headers: {...?headers, 'Content-Type': 'application/json'},
        responseType: ResponseType.plain,
      ),
    );
    return _decode(r.data);
  }

  Future<dynamic> _getJson(
    String url, {
    Map<String, dynamic>? query,
    Map<String, String>? headers,
    bool stripKugouTag = false,
  }) async {
    final r = await _dio.get<String>(
      url,
      queryParameters: query,
      options: Options(headers: headers, responseType: ResponseType.plain),
    );
    var body = r.data ?? '';
    // 酷狗接口在 JSON 前后包了一层 HTML 注释，直接 jsonDecode 会炸。
    if (stripKugouTag || body.contains('KG_TAG_RES_START')) {
      final i = body.indexOf('{');
      final j = body.lastIndexOf('}');
      if (i >= 0 && j > i) body = body.substring(i, j + 1);
    }
    return _decode(body);
  }

  dynamic _decode(String? body) {
    final text = (body ?? '').trim();
    if (text.isEmpty) return null;
    try {
      return jsonDecode(text);
    } catch (_) {
      return null;
    }
  }

  /// 从 `a=1; b=2` 里取一个值（大小写不敏感）。
  String _cookie(String raw, String key) {
    if (raw.isEmpty) return '';
    for (final part in raw.split(';')) {
      final i = part.indexOf('=');
      if (i <= 0) continue;
      if (part.substring(0, i).trim().toLowerCase() == key.toLowerCase()) {
        final v = part.substring(i + 1).trim();
        if (v.isNotEmpty) return v;
      }
    }
    return '';
  }
}
