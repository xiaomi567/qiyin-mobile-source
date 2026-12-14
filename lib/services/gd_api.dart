import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../core/secret.dart';

/// GD 音乐台（gdstudio）接口封装——**按它前端真实的调用方式接**。
///
/// 站点：https://music.gdstudio.org
/// 接口：`/api.php?types=...&s=<crc32(参数)>`
///
/// 从 `js/ajax.js` 里还原出的签名规则：
///   - 搜索：`types=search&count=N&source=X&pages=P&name=<urlEncode(词)>&s=crc32(该编码串)`
///   - 取流：`types=url&id=<urlEncode(id)>&source=X&br=B&s=crc32(该编码串)`
///   - 自动匹配：`types=autosource&source=X&br=B&name=<urlEncode(JSON)>&s=crc32(该编码串)`
///     JSON 形如 `{"name":..,"artist":..,"album":..,"isrc":..,"duration":..}`
///
/// 节点策略（2026-11 实测）：
///   1. `music-api.gdstudio.xyz/api.php` —— 唯一免签可用的节点，排第一；
///   2. `music.gdstudio.org/api.php` —— **之前接入的国内版**，现在被站点加了
///      Cloudflare 校验 + 私有签名（`s` 已不是标准 CRC32，而是它自己混淆过的
///      哈希，且依赖浏览器环境），匿名请求一律 401 `{"detail":"Invalid request."}`。
///      它的静态缓存 `/cache/apple_*.m4a` 仍免签可下，所以只留给 Apple 取流用；
///   3. `-hk / -us` 两个域名 DNS 早已不解析，仅作"万一恢复"的兜底。
///
/// 该接口当前开放的源：`netease`、`joox`（apple、tencent、kugou 均已关闭）。
///
/// 提速要点：
///   · 多节点**并发竞速**，谁先回用谁（不再串行白等超时）；
///   · 死节点冷却 10 分钟；
///   · 搜索结果缓存 3 分钟、直链缓存 20 分钟；
///   · 搜索完顺手预取第一首直链，点歌即出。
class GdApi {
  GdApi._();

  static final GdApi instance = GdApi._();

  /// 节点顺序：先放实测可用的 xyz 主节点。
  /// `music.gdstudio.org` 的 api.php 被 Cloudflare 拦（匿名一律 401
  /// "Invalid request."，浏览器之外拿不到），只有它的静态缓存
  /// `/cache/apple_*.m4a` 能用，所以接口域名排到最后兜底。
  /// `-hk / -us` 两个域名当前 DNS 已不解析，留着只是"万一活了"。
  /// 2026-11 四个公开节点全部失效（503 / Cloudflare 401 / DNS 不解析），
  /// 改由「栖音服务端」按同一套 GD 协议代取（服务端持有网易云登录 Cookie）。
  /// 原来的节点留作兜底，万一本站也挂了还能试一次。
  static String get _ownHost => 'https://${Secret.gatewayHost}/gd/api.php';
  static String get _share => Secret.shareCode;

  static List<String> get _hosts => [
    _ownHost,
    'https://music-api.gdstudio.xyz/api.php',
  ];

  /// 实际开放的源
  static const List<String> sources = ['netease', 'joox'];

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 8),
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/124 Mobile',
        'Referer': 'https://music.gdstudio.org/',
        'Accept': 'application/json, text/javascript, */*; q=0.01',
        'X-Requested-With': 'XMLHttpRequest',
      },
    ),
  );

  String? _alive;

  /// 失败冷却：某节点刚失败过，30 秒内排到最后，避免每次都白等超时。
  final Map<String, DateTime> _cool = {};

  final Map<String, String> _picCache = {};
  final Map<String, DateTime> _picAt = {};

  final Map<String, String> _urlCache = {};
  final Map<String, DateTime> _urlAt = {};

  /// 搜索结果缓存（同关键词反复搜、翻页回来都直接命中）。
  final Map<String, List<Map<String, dynamic>>> _searchCache = {};
  final Map<String, DateTime> _searchAt = {};
  static const Duration _searchTtl = Duration(minutes: 3);

  /// 直链有效期：网易云给的直链约 20 分钟，缓存到 18 分钟比较安全。
  static const Duration _urlTtl = Duration(minutes: 18);

  // ---------------- CRC32（与前端 js/crc32.min.js 一致） ----------------

  static final List<int> _table = _buildTable();

  static List<int> _buildTable() {
    final table = List<int>.filled(256, 0);
    for (var i = 0; i < 256; i++) {
      var c = i;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) == 1 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1);
      }
      table[i] = c;
    }
    return table;
  }

  /// 返回无符号十进制字符串，和前端 `crc32(String(x))` 一致。
  static String crc32(String input) {
    var crc = 0xFFFFFFFF;
    for (final b in utf8.encode(input)) {
      crc = _table[(crc ^ b) & 0xFF] ^ (crc >> 8);
    }
    crc = (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
    return crc.toString();
  }

  // ---------------- 请求 ----------------

  /// 失败冷却时长。之前只有 30 秒，死节点每半分钟又被拉出来打一次，
  /// 每次白等一个超时；改成 10 分钟，基本只在冷启动时试一次。
  static const Duration _coolSpan = Duration(minutes: 10);

  /// 取数据：**两个节点并发竞速**，谁先吐合法 JSON 用谁。
  ///
  /// 旧实现是串行 for 循环 —— 第一个节点 `music.gdstudio.org` 永远 401、
  /// 后两个 DNS 不解析，每次搜索/取流都要先白等一到两个超时，体感就是
  /// 「点了半天才出声」。现在并发后，正常情况下整条链路只多一次 401 的
  /// 往返（几十毫秒），取流耗时基本等于 xyz 这一个请求的时间。
  Future<dynamic> _get(Map<String, String> params) async {
    // 自家网关走公网隧道，必须带 sharecode；Dio 会丢弃 path 里已有的 query，
    // 所以统一并进参数表。
    params = <String, String>{...params, 'sharecode': _share};
    final now = DateTime.now();
    bool cooling(String h) {
      final at = _cool[h];
      return at != null && now.difference(at) < _coolSpan;
    }

    final order = <String>[
      if (_alive != null) _alive!,
      ..._hosts.where((h) => h != _alive),
    ];
    final hot = order.where((h) => !cooling(h)).toList();
    // 全部在冷却里（比如刚启动就连续失败）时，仍然拿两个出来试，避免彻底卡死。
    final pool = hot.isNotEmpty ? hot : order;

    final primary = pool.take(2).toList();
    final rest = pool.skip(2).toList();

    var result = await _race(primary, params);
    if (result != null) return result;
    if (rest.isNotEmpty) {
      result = await _race(rest, params);
      if (result != null) return result;
    }
    return null;
  }

  /// 一组节点同时发请求，返回第一个成功的结果（失败/超时不影响其它节点）。
  Future<dynamic> _race(List<String> hosts, Map<String, String> params) {
    if (hosts.isEmpty) return Future<dynamic>.value(null);
    final completer = Completer<dynamic>();
    var pending = hosts.length;
    for (final host in hosts) {
      unawaited(
        _fetch(host, params).then((value) {
          if (value != null && !completer.isCompleted) {
            completer.complete(value);
          }
        }).whenComplete(() {
          pending--;
          if (pending == 0 && !completer.isCompleted) {
            completer.complete(null);
          }
        }),
      );
    }
    return completer.future;
  }

  Future<dynamic> _fetch(String host, Map<String, String> params) async {
    try {
      final resp = await _dio.get<dynamic>(
        host,
        queryParameters: params,
        options: Options(responseType: ResponseType.plain),
      );
      final raw = resp.data;
      final text = raw is String ? raw : jsonEncode(raw);
      if (text.isEmpty || text.contains('Invalid request')) {
        _cool[host] = DateTime.now();
        return null;
      }
      final decoded = jsonDecode(text);
      _alive = host;
      _cool.remove(host);
      return decoded;
    } catch (_) {
      _cool[host] = DateTime.now();
      return null;
    }
  }

  /// 当前实际可用的节点域名（检测用）。
  String get aliveHost {
    final h = _alive ?? _hosts.first;
    return Uri.parse(h).host;
  }

  /// 搜索：返回原始条目（id / name / artist / album / pic_id / source）。
  Future<List<Map<String, dynamic>>> search(
    String source,
    String keyword, {
    int count = 20,
    int page = 1,
  }) async {
    final name = keyword.trim();
    if (name.isEmpty) return const [];

    final key = '$source|$name|$count|$page';
    final at = _searchAt[key];
    final cached = _searchCache[key];
    if (cached != null &&
        at != null &&
        DateTime.now().difference(at) < _searchTtl) {
      return cached;
    }

    final data = await _get({
      'types': 'search',
      'count': '$count',
      'source': source,
      'pages': '$page',
      'name': name,
      's': crc32(name),
    });
    if (data is! List) return const [];
    final list =
        data.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();

    if (list.isNotEmpty) {
      _searchCache[key] = list;
      _searchAt[key] = DateTime.now();
      if (_searchCache.length > 40) {
        final oldest = _searchAt.entries
            .reduce((a, b) => a.value.isBefore(b.value) ? a : b);
        _searchCache.remove(oldest.key);
        _searchAt.remove(oldest.key);
      }
      // 顺手把第一首的直链取好：用户 90% 点的是第一条，点下去就不用再等一次网络。
      if (source == 'netease' || source == 'joox') {
        final id = '${list.first['url_id'] ?? list.first['id'] ?? ''}';
        if (id.isNotEmpty) unawaited(url(source, id));
      }
    }
    return list;
  }

  /// 取播放直链。
  Future<String?> url(String source, String id, {int br = 320}) async {
    final key = '$source|$id|$br';
    final at = _urlAt[key];
    final cached = _urlCache[key];
    if (cached != null &&
        at != null &&
        DateTime.now().difference(at) < _urlTtl) {
      return cached;
    }
    final data = await _get({
      'types': 'url',
      'id': id,
      'source': source,
      'br': '$br',
      's': crc32(id),
    });
    final url = data is Map ? '${data['url'] ?? ''}'.trim() : '';
    if (url.isEmpty || url == 'err') return null;
    final https = url.startsWith('http://')
        ? url.replaceFirst('http://', 'https://')
        : url;
    _urlCache[key] = https;
    _urlAt[key] = DateTime.now();
    if (_urlCache.length > 80) {
      final oldest =
          _urlAt.entries.reduce((a, b) => a.value.isBefore(b.value) ? a : b);
      _urlCache.remove(oldest.key);
      _urlAt.remove(oldest.key);
    }
    return https;
  }

  /// 自动匹配取流（前端「自动音源」用的就是这条）。
  ///
  /// 把歌名 / 歌手 / 专辑 / 时长打包成 JSON 丢过去，服务端挑最像的一首
  /// 并返回直链 —— 这是 Apple Music 曲目能出声最省事的一条路。
  Future<String?> autoSource({
    required String title,
    String artist = '',
    String album = '',
    int durationMs = 0,
    int br = 320,
  }) async {
    if (title.trim().isEmpty) return null;
    final payload = jsonEncode({
      'name': title,
      'artist': artist,
      'album': album,
      'duration': durationMs > 0 ? (durationMs / 1000).round() : 0,
    });
    final data = await _get({
      'types': 'autosource',
      'source': 'netease',
      'br': '$br',
      'name': payload,
      's': crc32(payload),
    });
    if (data is! Map) return null;
    final url = '${data['url'] ?? ''}'.trim();
    if (url.isEmpty || url == 'err') return null;
    return url.startsWith('http://')
        ? url.replaceFirst('http://', 'https://')
        : url;
  }

  /// 按「歌名 + 歌手」匹配并取直链（autoSource 失败时的逐源兜底）。
  Future<String?> resolveByName(String title, String artist) async {
    final auto = await autoSource(title: title, artist: artist);
    if (auto != null && auto.isNotEmpty) return auto;
    final t = title.trim();
    if (t.isEmpty) return null;
    final a = artist.trim();
    for (final source in sources) {
      try {
        final list = await search(source, a.isEmpty ? t : '$t $a', count: 10);
        if (list.isEmpty) continue;
        Map<String, dynamic>? best;
        for (final item in list) {
          final name = '${item['name'] ?? ''}'.toLowerCase();
          final artists =
              (item['artist'] as List?)?.map((e) => '$e'.toLowerCase()).join(' ') ??
                  '';
          final titleHit =
              name.contains(t.toLowerCase()) || t.toLowerCase().contains(name);
          final artistHit = a.isEmpty ||
              artists.contains(a.toLowerCase()) ||
              a.contains(artists);
          if (titleHit && artistHit) {
            best = item;
            break;
          }
          best ??= item;
        }
        if (best == null) continue;
        final id = '${best['url_id'] ?? best['id'] ?? ''}';
        if (id.isEmpty) continue;
        final playUrl = await url(source, id);
        if (playUrl != null && playUrl.isNotEmpty) return playUrl;
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  /// 封面：GD 的 `types=pic` 返回一张可直接用的图片地址。
  ///
  /// 搜索结果里只有 `pic_id`，没有完整 URL（网易云的图片地址带一段
  /// 加密 hash，光靠 pic_id 推不出来），所以拿封面必须再请求一次。
  Future<String?> pic(String source, String id, {int size = 300}) async {
    final pid = id.trim();
    if (pid.isEmpty) return null;
    final key = 'pic|$source|$pid';
    final at = _picAt[key];
    final cached = _picCache[key];
    if (cached != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(hours: 6)) {
      return cached;
    }
    final data = await _get({
      'types': 'pic',
      'id': pid,
      'source': source,
      's': crc32(pid),
    });
    if (data is! Map) return null;
    var u = '${data['url'] ?? ''}'.trim();
    if (u.isEmpty || u == 'err') return null;
    if (u.startsWith('http://')) u = u.replaceFirst('http://', 'https://');
    _picCache[key] = u;
    _picAt[key] = DateTime.now();
    if (_picCache.length > 300) {
      _picCache.clear();
      _picAt.clear();
    }
    return u;
  }

  /// 取流并带出真实码率（检测用，正常播放走 [url] 即可）。
  Future<({String? url, int br})> urlInfo(
    String source,
    String id, {
    int br = 320,
  }) async {
    final data = await _get({
      'types': 'url',
      'id': id,
      'source': source,
      'br': '$br',
      's': crc32(id),
    });
    if (data is! Map) return (url: null, br: 0);
    final u = '${data['url'] ?? ''}'.trim();
    final got = int.tryParse('${data['br'] ?? ''}') ?? 0;
    if (u.isEmpty || u == 'err') return (url: null, br: 0);
    final https =
        u.startsWith('http://') ? u.replaceFirst('http://', 'https://') : u;
    return (url: https, br: got);
  }

  /// 单曲实测用的关键词（华语男/女、港台、欧美各一，覆盖面够看出问题）。
  static const List<String> _songKeywords = [
    '晴天 周杰伦',
    '她说 林俊杰',
    '邓紫棋',
    '陈奕迅',
    'Taylor Swift',
  ];

  /// 检测：节点 / 各平台搜索 / 各平台取流 / 并发取流 + 逐曲实测。
  ///
  /// [sources] 只测指定源（JOOX 行只测 joox，音乐台测全部）；
  /// [maxSongs] 逐曲实测最多跑几首（并发 3 路，不会拖太久）。
  Future<GdCheckReport> check({
    List<String> sources = const ['netease', 'joox'],
    int maxSongs = 8,
  }) async {
    final watch = Stopwatch()..start();
    final items = <GdCheckItem>[];

    // ① 各平台并行探测（网易云 / Joox 是当前真正开着的两个源）
    final probes = await Future.wait<GdPlatformCheck>([
      for (final src in sources)
        _probePlatform(
          src,
          src == 'joox' ? 'Joox' : '网易云',
          src == 'joox' ? 'love' : '晴天 周杰伦',
        ),
    ]);

    final searchOk = probes.any((p) => p.searchOk);
    final playOk = probes.any((p) => p.playOk);
    final anyOk = probes.firstWhere(
      (p) => p.playOk,
      orElse: () => probes.first,
    );

    items.add(
      GdCheckItem(
        name: '节点连通',
        ok: searchOk,
        ms: probes.map((p) => p.searchMs).reduce((a, b) => a < b ? a : b),
        detail: searchOk ? aliveHost : '所有节点均无响应',
      ),
    );

    for (final p in probes) {
      items.add(
        GdCheckItem(
          name: '${p.name}搜索',
          ok: p.searchOk,
          ms: p.searchMs,
          detail: p.searchOk ? '${p.count} 条' : '无返回',
        ),
      );
      items.add(
        GdCheckItem(
          name: '${p.name}取流',
          ok: p.playOk,
          ms: p.playMs,
          detail: p.playOk
              ? '${p.br > 0 ? '${p.br}k' : '直链'} · ${p.urlHost}'
              : (p.searchOk ? '取流失败' : '未搜索到曲目'),
        ),
      );
    }

    // ② 并发取流：同时取网易云 3 首，看批量取流的真实耗时
    final burstWatch = Stopwatch()..start();
    var burstOk = 0;
    var burstMs = 0;
    final burstSource = sources.isEmpty ? 'netease' : sources.first;
    try {
      final list = await search(burstSource, '周杰伦', count: 3);
      if (list.isNotEmpty) {
        final results = await Future.wait(
          list.map((e) {
            final id = '${e['url_id'] ?? e['id'] ?? ''}';
            if (id.isEmpty) return Future.value(false);
            return urlInfo(burstSource, id).then((v) => v.url != null);
          }),
        );
        burstOk = results.where((e) => e).length;
      }
    } catch (_) {}
    burstWatch.stop();
    burstMs = burstWatch.elapsedMilliseconds;

    items.add(
      GdCheckItem(
        name: '并发取流',
        ok: burstOk > 0,
        ms: burstMs,
        detail: burstOk > 0 ? '$burstOk 首同时取流成功' : '批量取流失败',
      ),
    );

    // ④ 逐曲实测：按关键词把候选曲目挑出来（每源最多 [maxSongs] 首），
    //    并发 3 路真正取一遍流，结果带「歌名 - 歌手 - 实际音质」。
    //    这一步才回答用户真正关心的问题：这些歌到底能不能放、放到什么码率。
    final picked = <({String source, Map<String, dynamic> item})>[];
    for (final src in sources) {
      for (final kw in _songKeywords) {
        if (picked.length >= maxSongs) break;
        try {
          final list = await search(src, kw, count: 4);
          for (final it in list) {
            if (picked.length >= maxSongs) break;
            final id = '${it['url_id'] ?? it['id'] ?? ''}';
            if (id.isEmpty) continue;
            final dup = picked.any(
              (e) => e.source == src && '${e.item['url_id'] ?? e.item['id']}' == id,
            );
            if (dup) continue;
            picked.add((source: src, item: it));
          }
        } catch (_) {}
      }
    }

    final slots = List<GdSongResult?>.filled(picked.length, null);
    var cursor = 0;
    Future<void> worker() async {
      while (true) {
        final i = cursor++;
        if (i >= picked.length) return;
        final one = picked[i];
        final it = one.item;
        final name = '${it['name'] ?? ''}'.trim();
        final artists = (it['artist'] as List?)
                ?.map((e) => '$e'.trim())
                .where((e) => e.isNotEmpty)
                .join('、') ??
            '${it['artist'] ?? ''}'.trim();
        final id = '${it['url_id'] ?? it['id'] ?? ''}';
        final w = Stopwatch()..start();
        try {
          final info = await urlInfo(one.source, id)
              .timeout(const Duration(seconds: 12));
          w.stop();
          slots[i] = GdSongResult(
            name: name,
            artist: artists,
            ok: info.url != null,
            br: info.br,
            source: one.source,
            ms: w.elapsedMilliseconds,
            error: info.url == null ? '取流失败' : null,
          );
        } catch (_) {
          w.stop();
          slots[i] = GdSongResult(
            name: name,
            artist: artists,
            ok: false,
            br: 0,
            source: one.source,
            ms: w.elapsedMilliseconds,
            error: '超时 / 失败',
          );
        }
      }
    }

    if (picked.isNotEmpty) {
      await Future.wait(<Future<void>>[worker(), worker(), worker()]);
    }

    watch.stop();
    return GdCheckReport(
      items: items,
      platforms: probes,
      totalMs: watch.elapsedMilliseconds,
      host: aliveHost,
      searchOk: searchOk,
      playOk: playOk,
      burstOk: burstOk,
      fastestMs: anyOk.playMs,
      songs: slots.whereType<GdSongResult>().toList(),
    );
  }

  Future<GdPlatformCheck> _probePlatform(
    String source,
    String name,
    String keyword,
  ) async {
    final sw = Stopwatch()..start();
    var searchOk = false;
    var count = 0;
    var list = const <Map<String, dynamic>>[];
    try {
      list = await search(source, keyword, count: 5);
      count = list.length;
      searchOk = list.isNotEmpty;
    } catch (_) {}
    final searchMs = sw.elapsedMilliseconds;

    var playOk = false;
    var playMs = 0;
    var br = 0;
    var urlHost = '';
    if (searchOk) {
      final id =
          list.isEmpty ? '' : '${list.first['url_id'] ?? list.first['id'] ?? ''}';
      if (id.isNotEmpty) {
        final sw2 = Stopwatch()..start();
        try {
          final info = await urlInfo(source, id);
          playOk = info.url != null;
          br = info.br;
          if (info.url != null) urlHost = Uri.parse(info.url!).host;
        } catch (_) {}
        sw2.stop();
        playMs = sw2.elapsedMilliseconds;
      }
    }
    return GdPlatformCheck(
      source: source,
      name: name,
      searchOk: searchOk,
      playOk: playOk,
      count: count,
      searchMs: searchMs,
      playMs: playMs,
      br: br,
      urlHost: urlHost,
    );
  }

  /// 预热：启动后打一次极小的请求，把 DNS / TLS / HTTP2 连接先建好。
  /// 用户第一次点歌时就不用再付握手的时间。
  Future<void> warmUp() async {
    try {
      await search('netease', 'love', count: 1)
          .timeout(const Duration(seconds: 8));
    } catch (_) {}
  }

  /// 探活：返回耗时毫秒，失败 -1。
  Future<int> ping() async {
    final watch = Stopwatch()..start();
    final list = await search('netease', 'love', count: 1);
    watch.stop();
    return list.isEmpty ? -1 : watch.elapsedMilliseconds;
  }
}

class GdCheckItem {
  const GdCheckItem({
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

class GdPlatformCheck {
  const GdPlatformCheck({
    required this.source,
    required this.name,
    required this.searchOk,
    required this.playOk,
    required this.count,
    required this.searchMs,
    required this.playMs,
    required this.br,
    required this.urlHost,
  });

  final String source;
  final String name;
  final bool searchOk;
  final bool playOk;
  final int count;
  final int searchMs;
  final int playMs;
  final int br;
  final String urlHost;

  bool get ok => searchOk && playOk;
}

/// 单曲实测结果：歌名 + 实际音质（或失败原因）。
class GdSongResult {
  const GdSongResult({
    required this.name,
    required this.artist,
    required this.ok,
    required this.br,
    required this.source,
    required this.ms,
    this.error,
  });

  final String name;
  final String artist;
  final bool ok;

  /// 实际码率（kbps）。0 表示接口只给了直链、没报码率。
  final int br;

  /// `netease` / `joox`。
  final String source;
  final int ms;
  final String? error;

  String get sourceLabel => source == 'joox' ? 'JOOX' : '网易云';

  /// 「JOOX 320k」「无源」。
  String get qualityLabel {
    if (!ok) return '无源';
    return br > 0 ? '$sourceLabel ${br}k' : '$sourceLabel 可播';
  }
}

class GdCheckReport {
  const GdCheckReport({
    required this.items,
    required this.platforms,
    required this.totalMs,
    required this.host,
    required this.searchOk,
    required this.playOk,
    required this.burstOk,
    required this.fastestMs,
    this.songs = const <GdSongResult>[],
  });

  final List<GdCheckItem> items;
  final List<GdPlatformCheck> platforms;
  final int totalMs;
  final String host;
  final bool searchOk;
  final bool playOk;
  final int burstOk;
  final int fastestMs;

  /// 逐曲实测结果（歌名 + 音质）。
  final List<GdSongResult> songs;

  int get availableCount => platforms.where((p) => p.ok).length;

  int get playableCount => songs.where((e) => e.ok).length;

  String get summary {
    final names = platforms.where((p) => p.ok).map((p) => p.name).toList();
    return names.isEmpty ? '无可用平台' : '${names.join(' / ')} 可搜索可播放';
  }
}
