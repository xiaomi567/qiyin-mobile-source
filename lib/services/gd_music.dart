import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../models/music_track.dart';
import 'gd_api.dart';
import 'joox_api.dart';

/// GD 音乐台的「可搜索音源」封装：网易云 / Joox / Embeat 综合。
///
/// 为什么单独一层：
///   · [GdApi] 只负责「发请求 + 取流」，返回的是原始 Map；
///   · 搜索页需要的是 [MusicTrack]，而且 Embeat 要把多个平台的搜索结果
///     合并、去重、按匹配度排序 —— 这层专门干这件事。
///
/// Embeat 是 GD 音乐台那套「跨平台综合检索」的思路：同一首歌在各家平台
/// 都搜一遍，按歌名 / 歌手 / 时长归一化去重，再按匹配度打分排序，播放时
/// 依次尝试候选平台取流 —— 谁先给得出完整音频就用谁。
class GdMusic {
  GdMusic._();

  static final GdMusic instance = GdMusic._();

  /// 三个可搜索源的 id（与 PluginSource / PluginManager 对齐）。
  static const String sourceWy = 'gdwy';
  static const String sourceJoox = 'gdjoox';
  static const String sourceEmbeat = 'embeat';

  static const List<String> searchable = [sourceEmbeat, sourceWy, sourceJoox];

  static String labelOf(String sourceId) {
    switch (sourceId) {
      case sourceWy:
        return '音乐台·网易云';
      case sourceJoox:
        return '音乐台·Joox';
      case sourceEmbeat:
        return 'Embeat';
    }
    return sourceId;
  }

  /// 质量档位 → GD 的 br 参数（999 = 无损）。
  int brOf(String quality) {
    switch (quality) {
      case 'flac':
      case 'lossless':
        return 999;
      case '128k':
        return 128;
      case '192k':
        return 192;
      case '320k':
      default:
        return 320;
    }
  }

  // ---------------- 搜索 ----------------

  Future<List<MusicTrack>> search(
    String sourceId,
    String keyword, {
    int page = 1,
  }) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    switch (sourceId) {
      case sourceWy:
        return _single('netease', sourceWy, kw, page: page);
      case sourceJoox:
        // JOOX 走自己的多码率接口：GD 的 joox 通道只剩搜索能用，
        // 取流一律返回空（华语曲目还有地区版权限制）。
        return JooxApi.instance.search(kw, page: page);
      case sourceEmbeat:
        return embeeat(kw, page: page);
    }
    return const [];
  }

  Future<List<MusicTrack>> _single(
    String gdSource,
    String sourceId,
    String kw, {
    int page = 1,
  }) async {
    final list = await GdApi.instance.search(
      gdSource,
      kw,
      count: 30,
      page: page,
    );
    final tracks = list
        .map((e) => _toTrack(e, gdSource, sourceId))
        .whereType<MusicTrack>()
        .toList();
    // 网易云的搜索结果只有 pic_id，没有可直接用的图片地址：
    // 批量补一次（一次请求搞定整页，不拖慢列表）。
    if (gdSource == 'netease' && tracks.isNotEmpty) {
      await _fillNeteaseCovers(tracks);
    }
    return tracks;
  }

  /// Embeat：多平台并发搜索 → 归一化去重 → 匹配度排序。
  Future<List<MusicTrack>> embeeat(String kw, {int page = 1}) async {
    final t = kw.trim();
    if (t.isEmpty) return const [];

    // 两个源并发，总耗时等于慢的那个，而不是相加。
    final results = await Future.wait<List<MusicTrack>>([
      _single('netease', sourceWy, t, page: page)
          .catchError((Object _) => <MusicTrack>[]),
      _single('joox', sourceJoox, t, page: page)
          .catchError((Object _) => <MusicTrack>[]),
    ]);

    final merged = <String, _Agg>{};
    for (final list in results) {
      for (final track in list) {
        final key = _keyOf(track);
        final hit = merged[key];
        if (hit == null) {
          merged[key] = _Agg(track, [track]);
        } else {
          hit.add(track);
        }
      }
    }
    if (merged.isEmpty) return const [];

    final scored = merged.values.map((a) => (agg: a, score: a.score(t))).toList()
      ..sort((a, b) {
        final d = b.score.compareTo(a.score);
        if (d != 0) return d;
        return a.agg.primary.title.compareTo(b.agg.primary.title);
      });

    return scored.map((e) {
      final agg = e.agg;
      // 主条目用匹配度最高的那个平台，候选列表留给取流时依次尝试。
      // 主条目没拿到封面时，用候选平台里第一个有图的补上（Joox 的封面
      // 是直接拼出来的，命中率最高）。
      final fallbackCover = agg.candidates
          .map((c) => c.cover)
          .firstWhere((c) => c != null && c.isNotEmpty, orElse: () => null);
      return agg.primary.copyWith(
        source: sourceEmbeat,
        id: agg.primary.uid,
        cover: agg.primary.cover ?? fallbackCover,
        extra: <String, dynamic>{
          ...agg.primary.extra,
          'candidates': agg.candidates
              .map((c) => {
                    'source': c.extra['gdSource'],
                    'urlId': c.extra['urlId'],
                  })
              .toList(),
          'platforms': agg.candidates
              .map((c) => _labelOfSource('${c.extra['gdSource']}'))
              .toList(),
        },
      );
    }).toList();
  }

  String _labelOfSource(String s) => s == 'joox' ? 'Joox' : '网易云';

  // ---------------- 封面 ----------------

  /// Joox 封面：`image.joox.com/JOOXcover/0/<pic_id>/300`，可直接拼。
  String? _jooxCover(Object? picId) {
    final id = '${picId ?? ''}'.trim();
    if (id.isEmpty) return null;
    return 'https://image.joox.com/JOOXcover/0/$id/300';
  }

  /// 封面接口冷却：失败过一次后 10 分钟内不再尝试，避免每次搜索都白等。
  DateTime? _coverCoolUntil;

  bool get _coverCooling =>
      _coverCoolUntil != null && DateTime.now().isBefore(_coverCoolUntil!);

  static final Dio _coverDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 4),
      receiveTimeout: const Duration(seconds: 5),
      headers: {
        'User-Agent':
            'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/124 Mobile',
        'Referer': 'https://music.163.com/',
      },
    ),
  );

  /// 网易云批量补封面 / 专辑 / 时长。
  ///
  /// 网易云批量补封面 / 专辑 / 时长。
  ///
  /// 官方 `song/detail` 支持一次带多个 id，**整页 30 首只发一个请求**，
  /// 比逐首调 GD 的 `types=pic`（30 个请求、每首一个往返）快一个数量级，
  /// 列表滑下去也不会一首一首慢慢出图。
  Future<void> _fillNeteaseCovers(List<MusicTrack> tracks) async {
    if (_coverCooling) return;
    final idxOf = <String, int>{};
    for (var i = 0; i < tracks.length; i++) {
      final id = tracks[i].id;
      if (RegExp(r'^\d{4,}$').hasMatch(id)) idxOf[id] = i;
    }
    if (idxOf.isEmpty) return;

    var filled = 0;
    try {
      final payload = '[${idxOf.keys.map((e) => '{"id":$e}').join(',')}]';
      final resp = await _coverDio
          .get<String>(
            'https://music.163.com/api/v3/song/detail',
            queryParameters: {'c': payload},
            options: Options(
              responseType: ResponseType.plain,
              receiveTimeout: const Duration(seconds: 3),
            ),
          )
          .timeout(const Duration(milliseconds: 1800));
      final data = jsonDecode(resp.data ?? '');
      if (data is Map && data['songs'] is List) {
        for (final song in (data['songs'] as List)) {
          if (song is! Map) continue;
          final idx = idxOf['${song['id'] ?? ''}'];
          if (idx == null) continue;
          final al = song['al'];
          var pic = al is Map ? '${al['picUrl'] ?? ''}'.trim() : '';
          if (pic.startsWith('http://')) {
            pic = pic.replaceFirst('http://', 'https://');
          }
          final albumName = al is Map ? '${al['name'] ?? ''}'.trim() : '';
          final dt = song['dt'];
          final t = tracks[idx];
          tracks[idx] = t.copyWith(
            cover: pic.isEmpty ? null : pic,
            album: albumName.isEmpty ? null : albumName,
            duration: dt is num && dt > 0
                ? Duration(milliseconds: dt.toInt())
                : null,
          );
          if (pic.isNotEmpty) filled++;
        }
      }
    } catch (_) {
      // 官方接口被限流 / 不可达：10 分钟内不再尝试批量，改走下方单首兜底。
      _coverCoolUntil = DateTime.now().add(const Duration(minutes: 10));
    }

    if (filled > 0) return;
    // 兜底：逐首问 GD 要封面，只补前 8 首（一屏能看到的量），
    // 每首单独排队、带自己的超时，不会拖住列表返回。
    final head = tracks.take(8).toList();
    await Future.wait(
      head.map((t) async {
        final picId = '${t.extra['picId'] ?? ''}'.trim();
        if (picId.isEmpty) return;
        final url = await GdApi.instance
            .pic('netease', picId)
            .timeout(const Duration(milliseconds: 1500), onTimeout: () => null);
        if (url == null || url.isEmpty) return;
        final i = tracks.indexOf(t);
        if (i >= 0) tracks[i] = tracks[i].copyWith(cover: url);
      }),
    );
  }

  /// 去重键：歌名（去空格/符号/大小写）+ 第一位歌手。
  String _keyOf(MusicTrack t) {
    String norm(String v) => v
        .toLowerCase()
        .replaceAll(RegExp(r'''[\s\-_/\\()（）\[\]【】,，.。!！?？~·'"]'''), '');
    final artist =
        t.artist.split(RegExp(r'[/、,&]')).first.trim();
    return '${norm(t.title)}|${norm(artist)}';
  }

  MusicTrack? _toTrack(Map<String, dynamic> item, String gdSource, String sourceId) {
    final rawId = '${item['url_id'] ?? item['id'] ?? ''}'.trim();
    final title = '${item['name'] ?? ''}'.trim();
    if (rawId.isEmpty || title.isEmpty) return null;
    final artists = (item['artist'] as List?)
            ?.map((e) => '$e'.trim())
            .where((e) => e.isNotEmpty)
            .join('、') ??
        '${item['artist'] ?? ''}'.trim();
    final extra = item['extra_data'];
    var durationMs = 0;
    if (extra is Map) {
      final d = extra['duration'];
      if (d is num) durationMs = (d * 1000).round();
    }
    return MusicTrack(
      id: rawId,
      source: sourceId,
      title: title,
      artist: artists,
      album: '${item['album'] ?? ''}'.trim(),
      // Joox 的封面地址可以由 pic_id 直接拼出来，零请求；
      // 网易云的要走 pic 接口，统一交给 _fillNeteaseCovers 批量补。
      cover: gdSource == 'joox' ? _jooxCover(item['pic_id']) : null,
      duration:
          durationMs > 0 ? Duration(milliseconds: durationMs) : null,
      extra: <String, dynamic>{
        'gdSource': gdSource,
        'urlId': rawId,
        'picId': item['pic_id'],
        'raw': item,
      },
    );
  }

  // ---------------- 取流 ----------------

  /// 解析播放地址：单源直接取；Embeat 按候选顺序依次尝试（并行竞速前两个）。
  Future<String?> resolve(MusicTrack track, String quality) async {
    final br = brOf(quality);
    final candidates = _candidatesOf(track);
    if (candidates.isEmpty) return null;

    if (candidates.length == 1) {
      return GdApi.instance.url(
        candidates.first.$1,
        candidates.first.$2,
        br: br,
      );
    }

    // 两个候选以上：并发竞速，谁先给直链用谁（Embeat 的核心提速点）。
    final completer = Completer<String?>();
    var pending = candidates.length;
    for (final (src, id) in candidates) {
      unawaited(
        GdApi.instance.url(src, id, br: br).then((value) {
          if (value != null &&
              value.isNotEmpty &&
              !completer.isCompleted) {
            completer.complete(value);
          }
        }).catchError((Object _) {}).whenComplete(() {
          pending--;
          if (pending == 0 && !completer.isCompleted) {
            completer.complete(null);
          }
        }),
      );
    }
    return completer.future;
  }

  List<(String, String)> _candidatesOf(MusicTrack track) {
    final out = <(String, String)>[];
    final list = track.extra['candidates'];
    if (list is List && list.isNotEmpty) {
      for (final e in list) {
        if (e is! Map) continue;
        final src = '${e['source'] ?? ''}';
        final id = '${e['urlId'] ?? ''}';
        if (src.isNotEmpty && id.isNotEmpty) out.add((src, id));
      }
    }
    if (out.isEmpty) {
      final src = '${track.extra['gdSource'] ?? ''}';
      final id = '${track.extra['urlId'] ?? track.id}';
      if (src.isNotEmpty && id.isNotEmpty) out.add((src, id));
    }
    return out;
  }

  // ---------------- 检测 ----------------

  /// Embeat 检测：网易云子源 / Joox 子源 / 合并去重 / 首条取流。
  Future<EmbeatCheckReport> check() async {
    final items = <EmbeatCheckItem>[];
    final watch = Stopwatch()..start();
    const kw = '晴天 周杰伦';

    final wyWatch = Stopwatch()..start();
    List<MusicTrack> wy = const [];
    try {
      wy = await _single('netease', sourceWy, kw);
    } catch (_) {}
    wyWatch.stop();
    items.add(
      EmbeatCheckItem(
        name: '网易云子源',
        ok: wy.isNotEmpty,
        ms: wyWatch.elapsedMilliseconds,
        detail: wy.isNotEmpty ? '${wy.length} 条' : '无返回',
      ),
    );

    final jooxWatch = Stopwatch()..start();
    List<MusicTrack> joox = const [];
    try {
      joox = await _single('joox', sourceJoox, kw);
    } catch (_) {}
    jooxWatch.stop();
    items.add(
      EmbeatCheckItem(
        name: 'Joox 子源',
        ok: joox.isNotEmpty,
        ms: jooxWatch.elapsedMilliseconds,
        detail: joox.isNotEmpty ? '${joox.length} 条' : '无返回',
      ),
    );

    final mergeWatch = Stopwatch()..start();
    List<MusicTrack> merged = const [];
    try {
      merged = await embeeat(kw);
    } catch (_) {}
    mergeWatch.stop();
    final dup = wy.length + joox.length - merged.length;
    items.add(
      EmbeatCheckItem(
        name: '合并去重',
        ok: merged.isNotEmpty,
        ms: mergeWatch.elapsedMilliseconds,
        detail: merged.isNotEmpty
            ? '${merged.length} 条${dup > 0 ? ' · 去掉 $dup 条重复' : ''}'
            : '无结果',
      ),
    );

    final playWatch = Stopwatch()..start();
    String via = '';
    String song = '';
    var playOk = false;
    if (merged.isNotEmpty) {
      final first = merged.first;
      song = first.artist.isEmpty
          ? first.title
          : '${first.title} - ${first.artist}';
      try {
        final url = await resolve(first, '320k');
        playOk = url != null && url.isNotEmpty;
        if (playOk) {
          via = _candidatesOf(first)
              .map((e) => _labelOfSource(e.$1))
              .join(' / ');
        }
      } catch (_) {}
    }
    playWatch.stop();
    items.add(
      EmbeatCheckItem(
        name: '首条取流',
        ok: playOk,
        ms: playWatch.elapsedMilliseconds,
        detail: playOk ? '${via.isEmpty ? '可用' : via} · 320k' : '取流失败',
      ),
    );

    watch.stop();
    return EmbeatCheckReport(
      items: items,
      totalMs: watch.elapsedMilliseconds,
      song: song,
      mergedCount: merged.length,
      dupCount: dup,
      playOk: playOk,
      wyOk: wy.isNotEmpty,
      jooxOk: joox.isNotEmpty,
    );
  }
}

class _Agg {
  _Agg(this.primary, this.candidates);

  MusicTrack primary;
  final List<MusicTrack> candidates;

  void add(MusicTrack t) {
    candidates.add(t);
  }

  /// 匹配度：歌名全等 > 包含，歌手命中加权，时长接近加权。
  int score(String kw) {
    final q = kw.toLowerCase().trim();
    var best = 0;
    for (final c in candidates) {
      final name = c.title.toLowerCase();
      var s = 0;
      if (name == q) {
        s += 5;
      } else if (q.contains(name) || name.contains(q)) {
        s += 3;
      }
      final parts = q.split(RegExp(r'\s+'));
      if (parts.length > 1 &&
          parts.any((p) => p.isNotEmpty && c.artist.toLowerCase().contains(p))) {
        s += 3;
      }
      if (c.extra['gdSource'] == 'netease') s += 1;
      if (s > best) {
        best = s;
        primary = c;
      }
    }
    return best;
  }
}

class EmbeatCheckItem {
  const EmbeatCheckItem({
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

class EmbeatCheckReport {
  const EmbeatCheckReport({
    required this.items,
    required this.totalMs,
    required this.song,
    required this.mergedCount,
    required this.dupCount,
    required this.playOk,
    required this.wyOk,
    required this.jooxOk,
  });

  final List<EmbeatCheckItem> items;
  final int totalMs;
  final String song;
  final int mergedCount;
  final int dupCount;
  final bool playOk;
  final bool wyOk;
  final bool jooxOk;

  bool get ok => playOk;

  int get sourceCount => (wyOk ? 1 : 0) + (jooxOk ? 1 : 0);
}
