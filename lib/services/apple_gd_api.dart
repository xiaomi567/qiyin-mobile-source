import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'gd_api.dart';

/// Apple Music × GD 音乐台（gdstudio）取流通道。
///
/// 背景：
///   Apple Music 官方流是 FairPlay DRM，第三方拿不到可播音频，官方 iTunes
///   接口只给 30 秒 previewUrl。GD 音乐台（music.gdstudio.org）自己维护了一份
///   Apple 曲库缓存，取流接口返回的是相对路径：
///
///     cache/apple_{trackId}.256.m4a      // 完整曲目，AAC 256k，实测 4:29 全长
///
///   这份缓存是**静态文件、免登录、免签名**，HEAD 就能判存在，可以直接当
///   播放地址用（App 里不需要带任何 cookie）。
///
/// 所以这里做三件事：
///   1. 用 Apple 官方 iTunes Search 搜曲库（hk / jp 区拿到的是 GD 同一套
///      trackId，即新的 1721xxxxxx 段，能对上缓存文件名）；
///   2. 播放时先探 GD 缓存直链，命中就是 Apple 原声 256k 完整版；
///   3. 没命中（冷门曲目没被缓存过）再交给 GD 音乐台的自动匹配取流兜底。
class AppleGdApi {
  AppleGdApi._();

  static final AppleGdApi instance = AppleGdApi._();

  /// GD 静态资源站（缓存文件与网页同域，静态路径不受接口鉴权影响）。
  static const String _cdn = 'https://music.gdstudio.org';

  /// 实测只存在 256k 这一档，换音质不会多出文件。
  static const String _cacheBr = '256';

  static const String _prefEnabled = 'applegd.enabled';

  /// iTunes 区号顺序：hk / jp 返回的是 GD 同款新 catalog id，
  /// tw 是旧的 5xxxxx 段（对不上缓存），放后面只用来兜搜索命中率。
  static const List<String> regions = ['hk', 'jp', 'tw', 'us', 'cn'];

  bool _enabled = true;

  bool get enabled => _enabled;

  Future<void> loadEnabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _enabled = prefs.getBool(_prefEnabled) ?? true;
    } catch (_) {}
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefEnabled, value);
    } catch (_) {}
  }

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 8),
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/124 Mobile',
      },
    ),
  );

  /// 缓存命中结果（10 分钟内复用，避免每首歌都打一次 HEAD）。
  final Map<String, bool> _cacheHit = {};
  final Map<String, DateTime> _cacheAt = {};

  // ---------------- 搜索 ----------------

  /// Apple 曲库搜索（官方 iTunes 接口，免 Key）。
  Future<List<AppleGdSong>> search(
    String keyword, {
    int limit = 25,
    int page = 1,
  }) async {
    final term = keyword.trim();
    if (term.isEmpty) return const [];
    final offset = (page - 1) * limit;
    for (final region in regions) {
      final list = await _query(term, region, offset, limit);
      if (list.isNotEmpty) return list;
    }
    return const [];
  }

  Future<List<AppleGdSong>> _query(
    String term,
    String region,
    int offset,
    int limit,
  ) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://itunes.apple.com/search',
        queryParameters: {
          'term': term,
          'entity': 'song',
          'limit': limit,
          'offset': offset,
          'country': region,
        },
        options: Options(
          responseType: ResponseType.plain,
          headers: {'User-Agent': 'iTunes/12.11 (Macintosh; OS X 11.0)'},
        ),
      );
      final raw = resp.data;
      final text = raw is String ? raw : jsonEncode(raw);
      final decoded = jsonDecode(text);
      if (decoded is! Map) return const [];
      final results = decoded['results'];
      if (results is! List) return const [];
      final out = <AppleGdSong>[];
      for (final item in results.whereType<Map>()) {
        final m = item.cast<String, dynamic>();
        final id = '${m['trackId'] ?? ''}';
        final name = '${m['trackName'] ?? ''}'.trim();
        if (id.isEmpty || name.isEmpty) continue;
        out.add(
          AppleGdSong(
            id: id,
            name: name,
            artist: '${m['artistName'] ?? ''}'.trim(),
            album: '${m['collectionName'] ?? ''}'.trim(),
            durationMs: m['trackTimeMillis'] is num
                ? (m['trackTimeMillis'] as num).toInt()
                : 0,
            preview: '${m['previewUrl'] ?? ''}',
            region: region,
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  // ---------------- 取流 ----------------

  /// 播放地址。优先 Apple 原声缓存（完整 256k），再退 GD 自动匹配。
  Future<AppleGdPlayInfo> playInfo({
    required String id,
    String title = '',
    String artist = '',
    String album = '',
    int durationMs = 0,
    bool refresh = false,
  }) async {
    final cacheUrl = cacheUrlOf(id);
    // 两路并发：缓存探测（HEAD，通常 200~400ms）与跨源匹配同时开跑，
    // 不再「先等 HEAD 超时 6 秒，再开始搜索」，点歌到出声基本只等一次往返。
    final cacheFuture = cacheUrl == null
        ? Future<bool>.value(false)
        : cacheExists(id, refresh: refresh);
    final matchFuture = title.trim().isEmpty
        ? Future<String?>.value(null)
        : _gdMatch(title: title, artist: artist, durationMs: durationMs)
            .catchError((Object _) => null);

    var hit = false;
    try {
      hit = await cacheFuture.timeout(const Duration(milliseconds: 1500),
          onTimeout: () => false);
    } catch (_) {
      hit = false;
    }
    if (hit) {
      // 让并发的匹配自己跑完，避免未处理异常（结果直接丢弃）。
      unawaited(matchFuture.then((_) {}));
      return AppleGdPlayInfo(url: cacheUrl, via: 'apple', br: 256);
    }

    try {
      final gd = await matchFuture;
      if (gd != null && gd.isNotEmpty) {
        return AppleGdPlayInfo(url: gd, via: 'gd', br: 320);
      }
    } catch (_) {}

    // 极端情况：HEAD 比 1.5 秒还慢，但确实有缓存 —— 再等一次结果。
    try {
      final late = await cacheFuture;
      if (late && cacheUrl != null) {
        return AppleGdPlayInfo(url: cacheUrl, via: 'apple', br: 256);
      }
    } catch (_) {}
    return const AppleGdPlayInfo(error: '暂无该曲缓存，跨源匹配也未命中');
  }

  /// GD 跨源匹配：搜网网易云/Joox → 按歌名 + 歌手 + 时长挑最像的一首 → 取 320k 直链。
  ///
  /// 不用 `autosource` 是因为该接口近期对匿名请求一律返回空对象（实测
  /// 2026-11），只能自己搜索再挑。
  Future<String?> _gdMatch({
    required String title,
    String artist = '',
    int durationMs = 0,
  }) async {
    final t = title.trim();
    if (t.isEmpty) return null;
    final a = artist.trim();
    for (final source in const ['netease', 'joox']) {
      try {
        final list = await GdApi.instance
            .search(source, a.isEmpty ? t : '$t $a', count: 10)
            .timeout(const Duration(seconds: 8));
        if (list.isEmpty) continue;
        Map<String, dynamic>? best;
        var bestScore = -1;
        for (final item in list) {
          final name = '${item['name'] ?? ''}'.toLowerCase();
          final artists =
              (item['artist'] as List?)?.map((e) => '$e'.toLowerCase()).join(' ') ??
                  '';
          var score = 0;
          if (name == t.toLowerCase()) {
            score += 4;
          } else if (name.contains(t.toLowerCase()) ||
              t.toLowerCase().contains(name)) {
            score += 2;
          }
          if (a.isNotEmpty &&
              (artists.contains(a.toLowerCase()) ||
                  a.toLowerCase().contains(artists))) {
            score += 3;
          }
          if (durationMs > 0) {
            final dur = int.tryParse('${item['duration'] ?? ''}');
            if (dur != null && dur > 0) {
              final diff = (dur - durationMs / 1000).abs();
              if (diff <= 5) score += 2;
            }
          }
          if (score > bestScore) {
            bestScore = score;
            best = item;
          }
        }
        if (best == null || bestScore <= 0) continue;
        final id = '${best['url_id'] ?? best['id'] ?? ''}';
        if (id.isEmpty) continue;
        final url = await GdApi.instance
            .url(source, id, br: 320)
            .timeout(const Duration(seconds: 8));
        if (url != null && url.isNotEmpty) return url;
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  /// GD 缓存直链（文件名规则：`cache/apple_<id>.256.m4a`）。
  static String? cacheUrlOf(String id) {
    final n = _numericId(id);
    if (n == null) return null;
    return '$_cdn/cache/apple_$n.$_cacheBr.m4a';
  }

  /// 探缓存文件是否存在（HEAD，200 有、404 无）。
  Future<bool> cacheExists(String id, {bool refresh = false}) async {
    final n = _numericId(id);
    if (n == null) return false;
    if (!refresh) {
      final at = _cacheAt[n];
      final hit = _cacheHit[n];
      if (hit != null &&
          at != null &&
          DateTime.now().difference(at) < const Duration(minutes: 10)) {
        return hit;
      }
    }
    var ok = false;
    try {
      final resp = await _dio.head<dynamic>(
        '$_cdn/cache/apple_$n.$_cacheBr.m4a',
        options: Options(
          validateStatus: (s) => s != null && s < 500,
          receiveTimeout: const Duration(seconds: 6),
        ),
      );
      ok = resp.statusCode == 200;
      final len = int.tryParse(resp.headers.value('content-length') ?? '');
      if (ok && len != null && len < 200 * 1024) {
        // 几百 KB 以下的不是整首歌，当作没有。
        ok = false;
      }
    } catch (_) {
      ok = false;
    }
    _cacheHit[n] = ok;
    _cacheAt[n] = DateTime.now();
    return ok;
  }

  static String? _numericId(String id) {
    var v = id.trim();
    if (v.startsWith('apple:')) v = v.substring(6);
    if (v.contains('|')) v = v.split('|').first;
    return RegExp(r'^\d{6,}$').hasMatch(v) ? v : null;
  }

  // ---------------- 检测 ----------------

  /// 四探针 + 逐曲实测：曲库 / 节点 / 缓存 / 通道，再对一批歌实际取流，
  /// 输出「歌名 - 歌手 - 实际音质」，用户能直接看到每首歌到底能不能放。
  Future<AppleGdCheckReport> check() async {
    final items = <AppleGdCheckItem>[];
    final watch = Stopwatch()..start();
    AppleGdSong? sample;

    // ① Apple 曲库搜索：多关键词各取两首，凑一批有代表性的样例曲目
    //（华语男/女、欧美、老歌都有，避免只测一首歌看不出问题）。
    const terms = <String>[
      '晴天 周杰伦',
      '她说 林俊杰',
      '孙燕姿',
      '邓紫棋',
      '陈奕迅',
      'Taylor Swift',
    ];
    final songs = <AppleGdSong>[];
    final sWatch = Stopwatch()..start();
    var searchOk = false;
    var count = 0;
    for (final term in terms) {
      try {
        final list = await search(term, limit: 2);
        if (list.isNotEmpty) searchOk = true;
        for (final one in list) {
          if (songs.length >= 8) break;
          if (songs.any((e) => e.id == one.id)) continue;
          songs.add(one);
        }
      } catch (_) {}
      if (songs.length >= 8) break;
    }
    count = songs.length;
    if (songs.isNotEmpty) sample = songs.first;
    sWatch.stop();
    items.add(
      AppleGdCheckItem(
        name: 'Apple 曲库',
        ok: searchOk,
        ms: sWatch.elapsedMilliseconds,
        detail: searchOk ? '$count 条 · ${sample!.region} 区' : '无返回',
      ),
    );

    // ② GD 音乐台节点（搜索探活）
    final gWatch = Stopwatch()..start();
    var gdMs = -1;
    try {
      gdMs = await GdApi.instance.ping();
    } catch (_) {}
    gWatch.stop();
    final gdOk = gdMs >= 0;
    items.add(
      AppleGdCheckItem(
        name: '取流节点',
        ok: gdOk,
        ms: gWatch.elapsedMilliseconds,
        detail: gdOk ? '搜索正常 ${gdMs}ms' : '节点无响应',
      ),
    );

    // ③ Apple 原声缓存（GD 静态文件，命中即完整 256k）
    final cWatch = Stopwatch()..start();
    var cacheOk = false;
    String songName = sample == null
        ? ''
        : (sample.artist.isEmpty
            ? sample.name
            : '${sample.name} - ${sample.artist}');
    if (sample != null) {
      cacheOk = await cacheExists(sample.id, refresh: true);
    }
    cWatch.stop();
    items.add(
      AppleGdCheckItem(
        name: 'Apple 原声缓存',
        ok: cacheOk,
        ms: cWatch.elapsedMilliseconds,
        detail: cacheOk
            ? '命中 · AAC 256k 完整版'
            : (sample == null ? '无样例曲目' : '未缓存，走自动匹配'),
      ),
    );

    // ④ 完整版通道（缓存 → GD 自动匹配）
    final pWatch = Stopwatch()..start();
    AppleGdPlayInfo info = const AppleGdPlayInfo(error: '无样例曲目');
    if (sample != null) {
      info = await playInfo(
        id: sample.id,
        title: sample.name,
        artist: sample.artist,
        album: sample.album,
        durationMs: sample.durationMs,
        refresh: true,
      );
    }
    pWatch.stop();
    final fullOk = info.url != null && info.url!.isNotEmpty;
    items.add(
      AppleGdCheckItem(
        name: '完整版通道',
        ok: fullOk,
        ms: pWatch.elapsedMilliseconds,
        detail: fullOk
            ? (info.via == 'apple'
                ? 'Apple 原声 · 256k 完整'
                : '跨源匹配 · 320k 完整')
            : (info.error ?? '未取到音频'),
      ),
    );

    // ⑤ 逐曲实测：并发 3 路把这一批歌真正走一遍取流，
    // 结果带歌名与音质，用户不用再靠「能不能播」猜。
    final slot = List<AppleGdSongResult?>.filled(songs.length, null);
    var cursor = 0;
    Future<void> worker() async {
      while (true) {
        final i = cursor++;
        if (i >= songs.length) return;
        final one = songs[i];
        final w = Stopwatch()..start();
        try {
          final got = await playInfo(
            id: one.id,
            title: one.name,
            artist: one.artist,
            album: one.album,
            durationMs: one.durationMs,
            refresh: true,
          ).timeout(const Duration(seconds: 12));
          w.stop();
          final ok = got.url != null && got.url!.isNotEmpty;
          slot[i] = AppleGdSongResult(
            name: one.name,
            artist: one.artist,
            ok: ok,
            br: got.br,
            via: got.via,
            ms: w.elapsedMilliseconds,
            error: ok ? null : (got.error ?? '未取到音频'),
          );
        } catch (e) {
          w.stop();
          slot[i] = AppleGdSongResult(
            name: one.name,
            artist: one.artist,
            ok: false,
            br: 0,
            via: '',
            ms: w.elapsedMilliseconds,
            error: '超时 / 失败',
          );
        }
      }
    }

    if (songs.isNotEmpty) {
      await Future.wait(<Future<void>>[worker(), worker(), worker()]);
    }
    final songResults = slot.whereType<AppleGdSongResult>().toList();

    watch.stop();
    return AppleGdCheckReport(
      items: items,
      totalMs: watch.elapsedMilliseconds,
      song: fullOk ? songName : '',
      via: info.via,
      cacheHit: cacheOk,
      searchOk: searchOk,
      gdOk: gdOk,
      fullOk: fullOk,
      songs: songResults,
    );
  }
}

class AppleGdSong {
  const AppleGdSong({
    required this.id,
    required this.name,
    required this.artist,
    required this.album,
    required this.durationMs,
    required this.preview,
    required this.region,
  });

  final String id;
  final String name;
  final String artist;
  final String album;
  final int durationMs;
  final String preview;
  final String region;
}

class AppleGdPlayInfo {
  const AppleGdPlayInfo({
    this.url,
    this.via = '',
    this.br = 0,
    this.error,
  });

  final String? url;

  /// `apple` = GD 缓存的 Apple 原声；`gd` = GD 音乐台自动匹配的跨源音源。
  final String via;

  /// 码率（kbps）。
  final int br;

  final String? error;
}

class AppleGdCheckItem {
  const AppleGdCheckItem({
    required this.name,
    required this.ok,
    required this.ms,
    required this.detail,
  });

  final String name;
  final bool ok;
  final int ms;
  final String detail;
}

/// 单曲实测结果：歌名 + 实际音质（或失败原因）。
class AppleGdSongResult {
  const AppleGdSongResult({
    required this.name,
    required this.artist,
    required this.ok,
    required this.br,
    required this.via,
    required this.ms,
    this.error,
  });

  final String name;
  final String artist;
  final bool ok;

  /// 码率（kbps）：Apple 原声 256，跨源匹配 320。
  final int br;

  /// `apple` = GD 缓存的 Apple 原声；`gd` = 跨源匹配。
  final String via;

  final int ms;
  final String? error;

  /// 「Apple 原声 256k」「跨源 320k」「无源」。
  String get qualityLabel {
    if (!ok) return '无源';
    final base = via == 'apple' ? 'Apple 原声' : '跨源';
    return br > 0 ? '$base ${br}k' : base;
  }
}

class AppleGdCheckReport {
  const AppleGdCheckReport({
    required this.items,
    required this.totalMs,
    required this.song,
    required this.via,
    required this.cacheHit,
    required this.searchOk,
    required this.gdOk,
    required this.fullOk,
    this.songs = const <AppleGdSongResult>[],
  });

  final List<AppleGdCheckItem> items;
  final int totalMs;
  final String song;
  final String via;
  final bool cacheHit;
  final bool searchOk;
  final bool gdOk;
  final bool fullOk;

  /// 逐曲实测结果（歌名 + 音质）。
  final List<AppleGdSongResult> songs;

  bool get ok => fullOk;

  int get playableCount => songs.where((e) => e.ok).length;

  String get viaLabel {
    switch (via) {
      case 'apple':
        return 'Apple 原声 256k';
      case 'gd':
        return '跨源 320k';
    }
    return '';
  }
}
