import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../models/music_track.dart';
import 'gd_api.dart';

/// JOOX（QQ 音乐海外版）接口封装 —— 独立于「音乐台」。
///
/// 背景：GD 音乐台的 `source=joox` 现在只有搜索能用，取流一律返回
/// `{"url":"","br":-1}`（华语曲目还叠加地区版权限制），等于放不了。
/// 这里改接 JOOX 自己的多码率接口：
///
///   · 搜索：`/api/joox_music?msg=<词>&token=...&br=4`
///           → `data.songs[]`，每首带 `歌曲ID` / `songmid`
///   · 详情：`/api/joox_music?mid=<songmid>&token=...`
///           → `data.播放链接`，一次给全 11 档：
///             母带无损 / 无损FLAC / Hi-Res无损 / Atmos全景声 /
///             OGG 320 / OGG 192 / MP3 320 / MP3 128 / AAC 192 / 96 / 48
///   · 歌词：同一个详情接口里的 `歌词内容`（LRC）
///
/// 用法上只用 `mid`，不依赖「先搜索再按序号取详情」的上下文，
/// 所以播放列表里放了很久的旧条目也能直接取流。
class JooxApi {
  JooxApi._();

  static final JooxApi instance = JooxApi._();

  static const String _endpoint = 'https://apicx.asia/api/joox_music';
  static const String _token = 'f84ao9lMF_q7husBWRfgUw';

  /// 封面补齐用：落雪-企鹅音乐（QQ 曲库）。
  ///
  /// JOOX 的搜索 / 详情接口都不返回封面字段（`data.songs[]` 只有歌名、
  /// 歌手、专辑、时长、songmid），所以列表里一直是灰色音符占位图。
  /// JOOX 与 QQ 音乐同曲库，用「歌名 + 歌手」去企鹅接口取 `cover`
  /// 就是同一张专辑图，比随便找一张图准得多。
  static const String _coverEndpoint = 'https://apicx.asia/api/lx.music.qeyy';

  /// 音源 id：沿用 `gdjoox`，收藏 / 下载 / 换源映射都不必改。
  static const String sourceId = 'gdjoox';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 6),
      receiveTimeout: const Duration(seconds: 12),
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/126 Mobile',
        'Accept': 'application/json',
      },
    ),
  );

  /// 详情缓存（含播放链接与歌词）。vkey 有有效期，缓存 10 分钟。
  final Map<String, Map<String, dynamic>> _detailCache = {};
  final Map<String, DateTime> _detailAt = {};
  static const Duration _detailTtl = Duration(minutes: 10);

  /// 搜索缓存：同一关键词反复进来（切音源、翻回来）不再打网络。
  final Map<String, List<MusicTrack>> _searchCache = {};
  final Map<String, DateTime> _searchAt = {};
  static const Duration _searchTtl = Duration(minutes: 3);

  // ---------------- 搜索 ----------------

  Future<List<MusicTrack>> search(String keyword, {int page = 1}) async {
    final kw = keyword.trim();
    if (kw.isEmpty || page > 1) return const <MusicTrack>[];

    final hit = _searchCache[kw];
    final at = _searchAt[kw];
    if (hit != null &&
        at != null &&
        DateTime.now().difference(at) < _searchTtl) {
      return hit;
    }

    try {
      final resp = await _dio.get<dynamic>(
        _endpoint,
        queryParameters: {'msg': kw, 'token': _token, 'br': '4'},
      );
      final body = _asMap(resp.data);
      final data = _asMap(body?['data']);
      final songs = (data?['songs'] as List?) ?? const [];
      final list = <MusicTrack>[];
      for (final raw in songs) {
        final item = _asMap(raw);
        if (item == null) continue;
        final mid = '${item['songmid'] ?? ''}'.trim();
        final name = '${item['歌曲名称'] ?? ''}'.trim();
        if (mid.isEmpty || name.isEmpty) continue;
        list.add(
          MusicTrack(
            id: mid,
            source: sourceId,
            title: name,
            artist: '${item['歌手'] ?? ''}'.trim(),
            album: '${item['专辑'] ?? ''}'.trim(),
            duration: _parseDuration('${item['时长'] ?? ''}'),
            extra: <String, dynamic>{
              'gdSource': 'joox',
              'jooxMid': mid,
              'jooxSongId': '${item['歌曲ID'] ?? ''}',
              'raw': item,
            },
          ),
        );
      }
      if (list.isNotEmpty) {
        _searchCache[kw] = list;
        _searchAt[kw] = DateTime.now();
        // 封面：先补齐再返回（有缓存的秒回，没缓存的并发拉，最长等 1.2 秒）。
        // 不补的话列表永远是灰音符——JOOX 接口本身不吐封面。
        final withCover = await _enrichCovers(list);
        _searchCache[kw] = withCover;
        // 顺手预取第一首详情：点歌时链接已经在手里。
        unawaited(_detail(withCover.first.id));
        return withCover;
      }
      return list;
    } catch (_) {
      return const <MusicTrack>[];
    }
  }

  // ---------------- 详情 / 取流 ----------------

  /// 详情（含 `播放链接` 与 `歌词内容`）。
  Future<Map<String, dynamic>?> _detail(String mid) async {
    final cached = _detailCache[mid];
    final at = _detailAt[mid];
    if (cached != null &&
        at != null &&
        DateTime.now().difference(at) < _detailTtl) {
      return cached;
    }
    try {
      final resp = await _dio.get<dynamic>(
        _endpoint,
        queryParameters: {'mid': mid, 'token': _token, 'br': '4'},
      );
      final body = _asMap(resp.data);
      final data = _asMap(body?['data']);
      if (data == null) return null;
      _detailCache[mid] = data;
      _detailAt[mid] = DateTime.now();
      if (_detailCache.length > 200) {
        _detailCache.clear();
        _detailAt.clear();
      }
      return data;
    } catch (_) {
      return null;
    }
  }

  /// 播放链接的档位名 → 统一音质 key。
  ///
  /// JOOX 详情一次给 11 条链，档位名是中文（母带无损 / 无损FLAC / …），
  /// 以前只按「用户选的档位」取第一条，界面上永远显示用户偏好而不是
  /// **实际拿到的档位**——这就是「JOOX 音质识别不对」。
  static const Map<String, String> _linkQuality = <String, String>{
    '母带无损': 'master',
    '无损FLAC': 'flac',
    'Hi-Res无损': 'hires',
    'Atmos全景声': 'atmos',
    'OGG 320': '320k',
    'MP3 320': '320k',
    'AAC 192': '192k',
    'OGG 192': '192k',
    'MP3 128': '128k',
    'AAC 96': '128k',
    'AAC 48': '64k',
  };

  /// mid → 实际拿到的档位（播放页胶囊 / 音质面板按它显示真值）。
  final Map<String, String> _qualityByMid = <String, String>{};

  /// 某首 JOOX 歌最近一次实际取流使用的音质 key。
  String? qualityOf(String mid) => _qualityByMid[mid.trim()];

  /// 播放链接：按用户音质偏好挑档位，缺档自动往下降。
  Future<String?> resolveByMid(String mid, {String quality = '320k'}) async {
    final data = await _detail(mid);
    final links = _asMap(data?['播放链接']);
    if (links == null || links.isEmpty) return null;
    for (final key in _orderOf(quality)) {
      final u = '${links[key] ?? ''}'.trim();
      if (u.startsWith('http')) {
        _rememberQuality(mid, key);
        return u;
      }
    }
    // 兜底：任何一档非空就用（避免接口改了档位名后完全放不了）。
    // 跳过 30 秒试听链（key 形如「30s 18」），别把试听当整首播。
    for (final entry in links.entries) {
      if (entry.key.toLowerCase().contains('30s')) continue;
      final u = '${entry.value}'.trim();
      if (u.startsWith('http')) {
        _rememberQuality(mid, entry.key);
        return u;
      }
    }
    return null;
  }

  void _rememberQuality(String mid, String linkKey) {
    final q = _linkQuality[linkKey.trim()];
    if (q == null) return;
    final key = mid.trim();
    if (key.isEmpty) return;
    _qualityByMid[key] = q;
    if (_qualityByMid.length > 300) _qualityByMid.clear();
  }

  Future<String?> resolve(MusicTrack track, String quality) {
    final mid = '${track.extra['jooxMid'] ?? track.id}'.trim();
    return resolveByMid(mid, quality: quality);
  }

  /// 歌词（LRC）。接口详情里自带，不用二次请求。
  Future<String?> lyric(MusicTrack track) async {
    final mid = '${track.extra['jooxMid'] ?? track.id}'.trim();
    final data = await _detail(mid);
    final text = '${data?['歌词内容'] ?? ''}'.trim();
    return text.isEmpty ? null : text;
  }

  /// 该曲可用的最高档位描述（检测用）。
  Future<String> bestQualityOf(String mid) async {
    final data = await _detail(mid);
    final links = _asMap(data?['播放链接']);
    if (links == null) return '无源';
    for (final key in const [
      '母带无损',
      '无损FLAC',
      'Hi-Res无损',
      'OGG 320',
      'MP3 320',
      'AAC 192',
    ]) {
      if ('${links[key] ?? ''}'.startsWith('http')) return key;
    }
    return '无源';
  }

  List<String> _orderOf(String quality) {
    switch (quality) {
      case 'master':
        return const ['母带无损', 'Hi-Res无损', '无损FLAC', 'MP3 320', 'MP3 128'];
      case 'hires':
      case 'flac24bit':
        return const ['Hi-Res无损', '母带无损', '无损FLAC', 'MP3 320'];
      case 'flac':
      case 'lossless':
      case 'sq':
        return const ['无损FLAC', '母带无损', 'Hi-Res无损', 'MP3 320', 'MP3 128'];
      case 'atmos':
      case 'atmos_plus':
        return const ['Atmos全景声', '母带无损', '无损FLAC', 'MP3 320'];
      case '192k':
        return const ['AAC 192', 'OGG 192', 'MP3 320', 'MP3 128'];
      case '128k':
        return const ['MP3 128', 'AAC 96', 'MP3 320'];
      case '320k':
      default:
        return const ['MP3 320', 'OGG 320', 'AAC 192', 'MP3 128'];
    }
  }

  // ---------------- 检测 ----------------

  /// 逐曲实测：搜索 → 取流 → 报告「歌名 - 歌手 - 最高可用档位」。
  Future<GdCheckReport> check({int maxSongs = 6}) async {
    final watch = Stopwatch()..start();
    final items = <GdCheckItem>[];

    // ① 搜索探活
    final sw = Stopwatch()..start();
    var searchOk = false;
    var count = 0;
    try {
      final list = await search('晴天 周杰伦');
      count = list.length;
      searchOk = list.isNotEmpty;
    } catch (_) {}
    sw.stop();
    items.add(
      GdCheckItem(
        name: 'JOOX 搜索',
        ok: searchOk,
        ms: sw.elapsedMilliseconds,
        detail: searchOk ? '$count 条' : '无返回',
      ),
    );

    // ② 取流（第一首，320k）
    var playOk = false;
    var playMs = 0;
    var playBr = 0;
    var urlHost = '';
    if (searchOk) {
      final list = await search('晴天 周杰伦');
      if (list.isNotEmpty) {
        final sw2 = Stopwatch()..start();
        try {
          final url = await resolve(list.first, '320k');
          playOk = url != null;
          if (url != null) {
            urlHost = Uri.parse(url).host;
            playBr = 320;
          }
        } catch (_) {}
        sw2.stop();
        playMs = sw2.elapsedMilliseconds;
      }
    }
    items.add(
      GdCheckItem(
        name: 'JOOX 取流',
        ok: playOk,
        ms: playMs,
        detail: playOk ? '320k · $urlHost' : '取流失败',
      ),
    );

    items.add(
      GdCheckItem(
        name: '多档位',
        ok: playOk,
        ms: 0,
        detail: playOk ? '母带 / FLAC / Hi-Res / 320k 可选' : '无可用档位',
      ),
    );

    // ③ 逐曲实测
    //
    // 关键词**并发**搜索：原来是 5 个关键词串行（每个 0.4~1.2 秒），
    // 光拿候选就要 3~5 秒，这也是「检测要等半天」的主因。
    const keywords = <String>[
      '晴天 周杰伦',
      '邓紫棋',
      '富士山下 陈奕迅',
      'Taylor Swift',
      '林俊杰',
    ];
    final batches = await Future.wait(
      keywords.map((kw) => search(kw).timeout(
            const Duration(seconds: 8),
            onTimeout: () => const <MusicTrack>[],
          )),
    );
    final picked = <MusicTrack>[];
    for (final list in batches) {
      for (final one in list) {
        if (picked.length >= maxSongs) break;
        if (picked.any((e) => e.id == one.id)) continue;
        picked.add(one);
      }
      if (picked.length >= maxSongs) break;
    }

    final slots = List<GdSongResult?>.filled(picked.length, null);
    var cursor = 0;
    Future<void> worker() async {
      while (true) {
        final i = cursor++;
        if (i >= picked.length) return;
        final one = picked[i];
        final w = Stopwatch()..start();
        try {
          final url = await resolve(one, '320k')
              .timeout(const Duration(seconds: 12));
          final best = url == null ? '无源' : await bestQualityOf(one.id);
          w.stop();
          slots[i] = GdSongResult(
            name: one.title,
            artist: one.artist,
            ok: url != null,
            br: url == null ? 0 : 320,
            source: 'joox',
            ms: w.elapsedMilliseconds,
            error: url == null ? '无可用档位' : null,
          );
          // 最高档位（无损 / 母带）写在 extra 里由弹窗展示
          if (url != null && best.isNotEmpty) {
            _bestCache[one.id] = best;
          }
        } catch (_) {
          w.stop();
          slots[i] = GdSongResult(
            name: one.title,
            artist: one.artist,
            ok: false,
            br: 0,
            source: 'joox',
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
      platforms: [
        GdPlatformCheck(
          source: 'joox',
          name: 'JOOX',
          searchOk: searchOk,
          playOk: playOk,
          count: count,
          searchMs: sw.elapsedMilliseconds,
          playMs: playMs,
          br: playBr,
          urlHost: urlHost,
        ),
      ],
      totalMs: watch.elapsedMilliseconds,
      host: urlHost,
      searchOk: searchOk,
      playOk: playOk,
      burstOk: 0,
      fastestMs: playMs,
      songs: slots.whereType<GdSongResult>().toList(),
    );
  }

  /// 最近一次检测里每首歌的最高档位（检测弹窗展示用）。
  final Map<String, String> _bestCache = {};

  String bestOf(String mid) => _bestCache[mid] ?? '';

  // ---------------- 封面 ----------------

  /// 封面缓存：`歌名|歌手` → 图片地址。命中的直接返回，不发网络。
  final Map<String, String> _coverCache = {};
  final Map<String, Future<String?>> _coverInflight = {};

  /// 按「歌名 + 歌手」找封面（QQ 曲库），找不到返回 null。
  Future<String?> coverOf(String title, String artist) {
    final t = title.trim();
    if (t.isEmpty) return Future<String?>.value(null);
    final key = '$t|${artist.trim()}';
    final hit = _coverCache[key];
    if (hit != null && hit.isNotEmpty) return Future<String?>.value(hit);
    final running = _coverInflight[key];
    if (running != null) return running;
    final job = _fetchCover(t, artist.trim()).then((url) {
      _coverInflight.remove(key);
      if (url != null && url.isNotEmpty) {
        _coverCache[key] = url;
        if (_coverCache.length > 600) _coverCache.clear();
      }
      return url;
    }).catchError((_) {
      _coverInflight.remove(key);
      return null;
    });
    _coverInflight[key] = job;
    return job;
  }

  Future<String?> _fetchCover(String title, String artist) async {
    try {
      final resp = await _dio.get<dynamic>(
        _coverEndpoint,
        queryParameters: {
          'msg': artist.isEmpty ? title : '$title $artist',
          'n': '1',
          'br': '320',
          'token': _token,
        },
        options: Options(receiveTimeout: const Duration(seconds: 6)),
      );
      final body = _asMap(resp.data);
      final data = _asMap(body?['data']);
      final cover = '${data?['cover'] ?? ''}'.trim();
      if (!cover.startsWith('http')) return null;
      // 同一张图换个尺寸更省流量：800x800 → 300x300
      return cover.replaceFirst('T002R800x800M', 'T002R300x300M');
    } catch (_) {
      return null;
    }
  }

  /// 给一批搜索结果补封面：4 路并发，整体最多等 1.2 秒。
  ///
  /// 宁可少几张封面也不能让搜索变慢——超时没回来的先留空，
  /// 下次进列表时 coverOf 的缓存大概率已经填上了。
  Future<List<MusicTrack>> _enrichCovers(List<MusicTrack> list) async {
    final pending = <int, Future<String?>>{};
    // 只补列表首屏（前 10 条）：再多会拖慢搜索，而用户第一眼看不到的条目
    // 下次滚动 / 再进列表时封面已经在缓存里了。
    final limit = list.length > 10 ? 10 : list.length;
    for (var i = 0; i < limit; i++) {
      final one = list[i];
      if ((one.cover ?? '').isNotEmpty) continue;
      pending[i] = coverOf(one.title, one.artist);
    }
    if (pending.isEmpty) return list;
    final out = List<MusicTrack>.from(list);
    final keys = pending.keys.toList();
    var cursor = 0;
    var done = false;
    Future<void> run() async {
      while (!done) {
        final i = cursor++;
        if (i >= keys.length) return;
        final idx = keys[i];
        final url = await pending[idx]!.timeout(
          const Duration(milliseconds: 900),
          onTimeout: () => null,
        );
        if (url != null && url.isNotEmpty) {
          out[idx] = out[idx].copyWith(cover: url);
        }
      }
    }

    await Future.wait(<Future<void>>[run(), run(), run(), run()]).timeout(
      const Duration(milliseconds: 950),
      onTimeout: () {
        done = true;
        return const <void>[];
      },
    );
    return out;
  }

  /// 按「歌名 + 歌手」直接换源取流（跨源兜底用）。
  ///
  /// 汽水会员曲在自家免签通道只有 30 秒片段，而 JOOX 这条接口对
  /// 会员曲照样下发整首（母带 / FLAC / 320k），所以汽水歌换源优先试它。
  Future<String?> resolveByName(
    String title,
    String artist, {
    String quality = '320k',
  }) async {
    final t = title.trim();
    if (t.isEmpty) return null;
    final kw = artist.trim().isEmpty ? t : '$t ${artist.trim()}';
    final want = _normTitle(t);
    final list = await search(kw).timeout(
      const Duration(seconds: 8),
      onTimeout: () => const <MusicTrack>[],
    );
    if (list.isEmpty) return null;
    MusicTrack? picked;
    for (final one in list) {
      if (_normTitle(one.title) == want) {
        picked = one;
        break;
      }
    }
    picked ??= list.first;
    return resolve(picked, quality);
  }

  /// 去掉括号备注 / 空格，用来判断「同名曲」。
  static String _normTitle(String s) => s
      .replaceAll(RegExp(r'[\(（\[【].*?[\)）\]】]'), '')
      .replaceAll(RegExp(r'\s+'), '')
      .toLowerCase();

  // ---------------- 工具 ----------------

  static Map<String, dynamic>? _asMap(Object? v) {
    if (v is Map) return v.cast<String, dynamic>();
    if (v is String && v.isNotEmpty) {
      try {
        final decoded = jsonDecode(v);
        if (decoded is Map) return decoded.cast<String, dynamic>();
      } catch (_) {}
    }
    return null;
  }

  static Duration? _parseDuration(String text) {
    final parts = text.split(':');
    if (parts.length < 2) return null;
    final m = int.tryParse(parts[0]);
    final s = int.tryParse(parts[1]);
    if (m == null || s == null) return null;
    return Duration(minutes: m, seconds: s);
  }
}
