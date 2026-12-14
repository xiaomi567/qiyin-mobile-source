import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'gd_api.dart';

/// 华为音乐内置接口（免登录、免签名，直接打华为音乐 App 同款网关）。
///
/// 为什么单独做一套：
///   · 华为音乐没有网页版，第三方 LX / MusicFree 的华为插件大多只做搜索，
///     榜单接口直接抛「文档未覆盖」，所以榜单只能自己接；
///   · 榜单与搜索都是公开接口，匿名可用；取流同样可用，但未登录账号
///     只返回试听片段（29 / 60 秒），完整播放仍要跨源补。
///
/// 已实测可用的接口（2026-11）：
///   榜单目录  GET  /music-operation-service/v1/service/chart/detail/bytimetype
///   榜单歌曲  GET  /music-operation-service/v1/service/chart/detail/bychartid
///   搜索      POST /music-search-service/v10/service/fuzzysearch
///   取流      POST /music-play-service/v3/service/file/bycontentcode
class HuaweiApi {
  HuaweiApi._();

  static final HuaweiApi instance = HuaweiApi._();

  static const String _base = 'https://api-drcn.music.dbankcloud.cn';

  /// 华为网关认得这个机型的 UA，换了会被判成网页端拿不到完整字段。
  static const String _ua =
      'model=MRO-W00,brand=huawei,os=12,apilevel=32,manufacturer=huawei';

  /// 华为音乐三榜（实测有数据的热歌 / 新歌 / 抖音热歌）。
  static const List<({String id, String name, String hint})> charts = [
    (id: 'NP0VNrXJMtDkeqHbH', name: '华为热歌榜', hint: '500 首 · 实时'),
    (id: 'NP12tWKRryYCt2Rhz', name: '华为新歌榜', hint: 'DIGIX 新歌 · 每日'),
    (id: 'N5FX1rGVSARSefNLr', name: '华为抖音热歌榜', hint: '50 首 · 每日'),
  ];

  static const String _prefEnabled = 'hw.enabled';

  bool _enabled = true;
  bool get enabled => _enabled;

  Future<void> loadEnabled() async {
    try {
      final p = await SharedPreferences.getInstance();
      _enabled = p.getBool(_prefEnabled) ?? true;
    } catch (_) {}
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_prefEnabled, value);
    } catch (_) {}
  }

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
      validateStatus: (_) => true,
      headers: {'User-Agent': _ua, 'Accept': 'application/json'},
    ),
  );

  final Map<String, (List<HuaweiSong>, DateTime)> _chartCache = {};
  final Map<String, (String, DateTime)> _urlCache = {};

  /// 取流时实测到的音质（曲目 id → `128k` / `320k` / `flac`）。
  ///
  /// 华为未登录只下发 AQ（标准）流，但返回字段里未必都一样，
  /// 这里按接口真实返回值记下来，播放页 / 检测页都按它显示，
  /// 不再把「标准」硬说成 320k。
  final Map<String, String> _detected = {};

  String? detectedQuality(String id) => _detected[_numericId(id) ?? id];

  /// 跨源拿到完整版时调用：音质未知，但至少别把「完整的 320k」
  /// 显示成「标准 128k 试听」。
  void markExternal(String uid) {
    final id = _numericId(uid) ?? uid;
    _detected[id] = 'full';
  }

  /// 华为音质档位 → 展示文案。
  static String qualityLabel(String key) {
    switch (key) {
      case 'flac':
        return '无损 FLAC';
      case '320k':
        return '高品质 320k';
      case '128k':
        return '标准 128k';
      case 'full':
        return '完整版';
      default:
        return key.toUpperCase();
    }
  }

  /// 从 `123`、`hw:123`、`qishui:123|xx` 里取出纯数字曲目 id。
  ///
  /// 这是上一版「榜单点歌必失败」的根因：`MusicTrack.uid` 是 `hw:69057974`，
  /// 直接当 contentCode 传给华为接口，接口一律报错。
  static String? _numericId(String uid) {
    var v = uid.trim();
    if (v.isEmpty) return null;
    final colon = v.lastIndexOf(':');
    if (colon >= 0) v = v.substring(colon + 1);
    v = v.split('|').first.trim();
    if (RegExp(r'^\d{4,}$').hasMatch(v)) return v;
    return null;
  }

  Map<String, dynamic> _map(dynamic v) {
    if (v is Map) return v.cast<String, dynamic>();
    if (v is String && v.isNotEmpty) {
      try {
        final d = jsonDecode(v);
        if (d is Map) return d.cast<String, dynamic>();
      } catch (_) {}
    }
    return const {};
  }

  Future<Map<String, dynamic>> _get(
    String path,
    Map<String, String> query,
  ) async {
    final uri = Uri.parse('$_base$path').replace(queryParameters: query);
    final resp = await _dio.get<dynamic>(uri.toString());
    return _map(resp.data);
  }

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, String> form,
  ) async {
    final resp = await _dio.post<dynamic>(
      '$_base$path',
      data: form,
      options: Options(contentType: Headers.formUrlEncodedContentType),
    );
    return _map(resp.data);
  }

  // ------------------------------------------------------------------
  // 榜单
  // ------------------------------------------------------------------

  /// 榜单曲目（带 10 分钟缓存，来回切榜不重复打接口）。
  Future<List<HuaweiSong>> chartSongs(
    String chartId, {
    int offset = 0,
    int limit = 50,
  }) async {
    if (!_enabled) return const [];
    if (offset == 0) {
      final hit = _chartCache[chartId];
      if (hit != null &&
          !hit.$1.isEmpty &&
          DateTime.now().difference(hit.$2) < const Duration(minutes: 10)) {
        return hit.$1;
      }
    }
    try {
      final json = await _get(
        '/music-operation-service/v1/service/chart/detail/bychartid',
        {
          'chartID': chartId,
          'start': '$offset',
          'limit': '$limit',
        },
      );
      final ex = _map(json['chartInfoEx']);
      final list = ex['songSimpleInfos'];
      if (list is! List) return const [];
      final songs = list
          .whereType<Map>()
          .map((e) => HuaweiSong.fromMap(e.cast<String, dynamic>()))
          .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
          .toList();
      if (offset == 0 && songs.isNotEmpty) {
        _chartCache[chartId] = (songs, DateTime.now());
      }
      return songs;
    } catch (_) {
      return const [];
    }
  }

  // ------------------------------------------------------------------
  // 搜索
  // ------------------------------------------------------------------

  Future<List<HuaweiSong>> search(String keyword, {int limit = 30}) async {
    final kw = keyword.trim();
    if (!_enabled || kw.isEmpty) return const [];
    try {
      final json = await _post(
        '/music-search-service/v10/service/fuzzysearch',
        {
          'contentType': '1',
          'correct': '1',
          'limit': '$limit',
          'queryWord': kw,
          'start': '0',
        },
      );
      final list = json['songSimpleInfos'];
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((e) => HuaweiSong.fromMap(e.cast<String, dynamic>()))
          .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  // ------------------------------------------------------------------
  // 取流
  // ------------------------------------------------------------------

  /// 取音频直链（[uid] 可以是 `hw:123`，内部自动取数字 id）。
  ///
  /// [quality] 是实测识别出来的档位（`128k` / `320k` / `flac`）；
  /// [maxQuality] 是这首歌在华为曲库里最高支持的档位；
  /// [auditionMs] 非 0 表示未登录只拿到试听片段。
  Future<HuaweiPlayInfo> playInfo(String uid, {bool refresh = false}) async {
    final id = _numericId(uid);
    if (!_enabled || id == null) return const HuaweiPlayInfo();
    if (!refresh) {
      final hit = _urlCache[id];
      if (hit != null &&
          DateTime.now().difference(hit.$2) < const Duration(minutes: 5)) {
        return HuaweiPlayInfo(
          url: hit.$1,
          quality: _detected[id] ?? '128k',
          auditionMs: 0,
        );
      }
    }
    try {
      final json = await _post(
        '/music-play-service/v3/service/file/bycontentcode',
        {'contentCode': id, 'contentType': '1'},
      );
      final url = '${json['fileURL'] ?? ''}';
      if (!url.startsWith('http')) {
        return const HuaweiPlayInfo(error: '该曲无可用音源（可能已下架）');
      }
      final quality = _qualityOf(json, url);
      final auditionMs = int.tryParse('${json['auditionTime'] ?? '0'}') ?? 0;
      final maxQuality = _qualityKey('${_map(json['songInfo'])['quality'] ?? ''}');
      _detected[id] = quality;
      _urlCache[id] = (url, DateTime.now());
      if (_urlCache.length > 80) _urlCache.remove(_urlCache.keys.first);
      return HuaweiPlayInfo(
        url: url,
        quality: quality,
        maxQuality: maxQuality,
        auditionMs: auditionMs,
      );
    } catch (e) {
      return const HuaweiPlayInfo(error: '取流接口异常');
    }
  }

  /// 按接口返回的 playQuality / 文件后缀识别真实音质。
  String _qualityOf(Map<String, dynamic> json, String url) {
    final plain = url.split('?').first.toLowerCase();
    if (plain.endsWith('.flac') || plain.contains('_sq') || plain.contains('_flac')) {
      return 'flac';
    }
    if (plain.contains('_hq') || plain.contains('_320')) return '320k';
    // playQuality：1 标准 / 2 高品质 / 3 无损
    final q = '${json['playQuality'] ?? ''}';
    if (q == '3') return 'flac';
    if (q == '2') return '320k';
    // streamType 2 一般是高清流，1 为标准流
    if ('${json['streamType'] ?? ''}' == '2' && plain.endsWith('.flac')) {
      return 'flac';
    }
    return '128k';
  }

  String _qualityKey(String code) {
    switch (code) {
      case '3':
        return 'flac';
      case '2':
        return '320k';
      case '1':
        return '128k';
      default:
        return '';
    }
  }

  // ------------------------------------------------------------------
  // 检测
  // ------------------------------------------------------------------

  /// 一键检测：榜单 / 搜索 / 取流 / 完整版通道各打一次，返回真实耗时与音质。
  Future<HuaweiCheckReport> check() async {
    final items = <HuaweiCheckItem>[];
    final watch = Stopwatch()..start();
    HuaweiSong? sample;
    HuaweiPlayInfo? play;

    // ① 榜单接口
    final chartWatch = Stopwatch()..start();
    var chartOk = false;
    var chartCount = 0;
    try {
      final list = await chartSongs(charts.first.id, limit: 5);
      chartCount = list.length;
      chartOk = list.isNotEmpty;
      if (list.isNotEmpty) sample = list.first;
    } catch (_) {}
    chartWatch.stop();
    items.add(
      HuaweiCheckItem(
        name: '榜单接口',
        ok: chartOk,
        ms: chartWatch.elapsedMilliseconds,
        detail: chartOk ? '$chartCount 首 · ${charts.first.name}' : '无返回',
      ),
    );

    // ② 搜索接口
    final searchWatch = Stopwatch()..start();
    var searchOk = false;
    var searchCount = 0;
    try {
      final list = await search('晴天', limit: 8);
      searchCount = list.length;
      searchOk = list.isNotEmpty;
      sample ??= list.isNotEmpty ? list.first : null;
    } catch (_) {}
    searchWatch.stop();
    items.add(
      HuaweiCheckItem(
        name: '搜索接口',
        ok: searchOk,
        ms: searchWatch.elapsedMilliseconds,
        detail: searchOk ? '$searchCount 条' : '无返回',
      ),
    );

    // ③ 取流 + 音质识别（拿榜单/搜索的第一首真取一次）
    final playWatch = Stopwatch()..start();
    if (sample != null) {
      play = await playInfo(sample.id, refresh: true);
    }
    playWatch.stop();
    final urlOk = play?.url != null;
    items.add(
      HuaweiCheckItem(
        name: '取流接口',
        ok: urlOk,
        ms: playWatch.elapsedMilliseconds,
        detail: urlOk
            ? '${qualityLabel(play!.quality)}'
                '${play.auditionMs > 0 ? ' · 试听 ${(play.auditionMs / 1000).round()}s' : ' · 完整'}'
            : (play?.error ?? '无可用曲目'),
      ),
    );

    // ④ 完整版通道：华为匿名只给试听，靠跨源（GD 音乐台）补整首
    final fullWatch = Stopwatch()..start();
    var fullOk = false;
    String? fullUrl;
    if (sample != null) {
      try {
        fullUrl = await GdApi.instance
            .resolveByName(sample.name, sample.artist)
            .timeout(const Duration(seconds: 10), onTimeout: () => null);
        fullOk = fullUrl != null && fullUrl.isNotEmpty;
      } catch (_) {}
    }
    fullWatch.stop();
    items.add(
      HuaweiCheckItem(
        name: '完整版通道',
        ok: fullOk,
        ms: fullWatch.elapsedMilliseconds,
        detail: fullOk ? '已匹配到整首歌源' : '未匹配到（只能播华为试听）',
      ),
    );

    watch.stop();
    return HuaweiCheckReport(
      items: items,
      totalMs: watch.elapsedMilliseconds,
      song: sample == null
          ? ''
          : (sample.artist.isEmpty
              ? sample.name
              : '${sample.name} - ${sample.artist}'),
      quality: play?.quality ?? '',
      maxQuality: play?.maxQuality ?? '',
      auditionMs: play?.auditionMs ?? 0,
      fullOk: fullOk,
    );
  }
}

/// 取流结果。
class HuaweiPlayInfo {
  const HuaweiPlayInfo({
    this.url,
    this.quality = '',
    this.maxQuality = '',
    this.auditionMs = 0,
    this.error,
  });

  final String? url;

  /// 实测拿到的音质（128k / 320k / flac）。
  final String quality;

  /// 该曲在华为曲库最高支持的音质。
  final String maxQuality;

  /// 试听时长（毫秒，0 表示完整）。
  final int auditionMs;

  final String? error;

  bool get audition => auditionMs > 0;
}

class HuaweiCheckItem {
  const HuaweiCheckItem({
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

class HuaweiCheckReport {
  const HuaweiCheckReport({
    required this.items,
    required this.totalMs,
    required this.song,
    required this.quality,
    required this.maxQuality,
    required this.auditionMs,
    this.fullOk = false,
  });

  final List<HuaweiCheckItem> items;
  final int totalMs;
  final String song;
  final String quality;
  final String maxQuality;
  final int auditionMs;

  /// 跨源能拿到完整版（华为匿名流只有 29/60 秒试听）。
  final bool fullOk;

  bool get ok => items.isNotEmpty && items.every((e) => e.ok);
  bool get searchOk => items.length > 1 && items[1].ok;
  bool get playOk => items.length > 2 && items[2].ok;
}

class HuaweiSong {
  const HuaweiSong({
    required this.id,
    required this.name,
    required this.artist,
    required this.album,
    required this.cover,
    required this.durationMs,
  });

  factory HuaweiSong.fromMap(Map<String, dynamic> m) {
    var cover = '';
    final pic = m['picture'];
    if (pic is Map) {
      cover = '${pic['middleImgURL'] ?? pic['bigImgURL'] ?? pic['smallImgURL'] ?? ''}';
    }
    var durationMs = 0;
    final exRaw = m['contentExInfo'];
    if (exRaw is String && exRaw.isNotEmpty) {
      try {
        final ex = jsonDecode(exRaw);
        if (ex is Map) {
          final files = ex['fileInfos'];
          if (files is List && files.isNotEmpty && files.first is Map) {
            final d = (files.first as Map)['duration'];
            final sec = int.tryParse('$d') ?? 0;
            if (sec > 0) durationMs = sec * 1000;
          }
        }
      } catch (_) {}
    }
    return HuaweiSong(
      id: '${m['contentID'] ?? ''}',
      name: '${m['contentName'] ?? m['keyName'] ?? ''}'.trim(),
      artist: '${m['artistName'] ?? ''}'.trim(),
      album: '${m['albumName'] ?? ''}'.trim(),
      cover: cover,
      durationMs: durationMs,
    );
  }

  final String id;
  final String name;
  final String artist;
  final String album;
  final String cover;
  final int durationMs;
}
