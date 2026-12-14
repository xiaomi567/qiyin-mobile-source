import 'dart:convert';
import 'dart:io';

import '../core/app_config.dart';
import '../models/music_track.dart';
import '../models/platform_quality.dart';
import 'http_service.dart';
import 'local_tag_reader.dart';
import 'qishui_car.dart';
import 'qishui_direct.dart';

class LyricLine {
  const LyricLine(
    this.time,
    this.text, {
    this.isTranslation = false,
    this.isRoman = false,
    this.translation,
    this.roman,
  });

  final Duration time;
  final String text;

  /// 这一行本身是「译文行」（TTML 的 translation 分轨 / 双语 LRC 的第二行）。
  /// 默认开关关闭时照常当普通行显示；开启「逐行歌词支持翻译」后会被
  /// 折叠成上一行的小字译文。
  final bool isTranslation;

  /// 这一行本身是「音译行」（罗马音 / 谐音轨）。
  final bool isRoman;

  /// 折叠后挂在原文行上的译文。
  final String? translation;

  /// 折叠后挂在原文行上的音译（罗马音 / 谐音），用于三行对照跟唱。
  final String? roman;
}

class Lyrics {
  const Lyrics(this.lines);

  final List<LyricLine> lines;

  bool get isEmpty => lines.isEmpty;

  /// 是否含译文（双语 LRC / TTML translation 轨）。
  bool get hasTranslation => lines.any(
    (e) => e.isTranslation || (e.translation?.isNotEmpty ?? false),
  );

  /// 是否含音译轨。
  bool get hasRoman => lines.any(
    (e) => e.isRoman || (e.roman?.isNotEmpty ?? false),
  );

  /// 给界面用的行列表。
  ///
  /// [withTranslation] 为 false 时原样返回（译文行当普通行，行为和旧版一致）；
  /// 为 true 时把译文 / 音译行折叠到同时间的原文行上，避免同一句出现两遍、
  /// 逐行高亮来回跳（「TTML 歌词错乱」的主要成因）。
  List<LyricLine> displayLines({bool withTranslation = false}) {
    if (!withTranslation) return lines;
    final out = <LyricLine>[];
    for (final line in lines) {
      if (line.isTranslation || line.isRoman) {
        // 找最近一条（时间差 400ms 内）原文行挂上；没有就单独留着
        if (out.isNotEmpty &&
            (line.time - out.last.time).abs() <=
                const Duration(milliseconds: 400)) {
          final prev = out.removeLast();
          if (line.isRoman) {
            if (prev.roman?.isNotEmpty ?? false) {
              out.add(prev);
              continue;
            }
            out.add(LyricLine(
              prev.time,
              prev.text,
              isTranslation: prev.isTranslation,
              translation: prev.translation,
              roman: line.text,
            ));
          } else {
            if (prev.translation?.isNotEmpty ?? false) {
              out.add(prev);
              continue;
            }
            out.add(LyricLine(
              prev.time,
              prev.text,
              isTranslation: prev.isTranslation,
              translation: line.text,
              roman: prev.roman,
            ));
          }
          continue;
        }
        out.add(line);
        continue;
      }
      out.add(line);
    }
    return out;
  }

  int indexAt(Duration position) {
    if (lines.isEmpty) return -1;
    var low = 0;
    var high = lines.length - 1;
    var result = -1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (lines[mid].time <= position) {
        result = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return result;
  }
}

/// 歌词获取：
/// - 汽水（sd）走 MusicFree 插件；
/// - 酷狗 / QQ / 网易云 走公开歌词接口（LX 脚本本身不提供歌词动作）。
class LyricService {
  LyricService(this.http) {
    current = this;
  }

  /// 当前实例：下载器在写入文件时要顺带把歌词存成同名 .lrc，
  /// 但它拿不到 Provider，这里留一个弱引用。
  static LyricService? current;

  final HttpService http;
  final Map<String, Lyrics?> _cache = {};


  /// 本地曲目的真实文件路径：优先 extra.path，
  /// 老数据 / 从歌单恢复的曲目可能只有 `directUrl`（file:// 或绝对路径）。
  String _localPathOf(MusicTrack track) {
    var path = '${track.extra['path'] ?? ''}'.trim();
    if (path.isNotEmpty) return path;
    final raw = '${track.extra['directUrl'] ?? ''}'.trim();
    if (raw.startsWith('file://')) {
      try {
        return Uri.parse(raw).toFilePath();
      } catch (_) {
        return raw.substring(7);
      }
    }
    if (raw.startsWith('/')) return raw;
    return '';
  }

  /// 直接读手机本地的歌词文件（不联网）。
  ///
  /// 依次找：同名 .lrc/.txt → 同目录里名字相同的 .lrc（大小写不敏感）
  /// → 「歌名.lrc」/「歌手 - 歌名.lrc」。读到就按内容自动识别格式。
  /// 读音频文件里内嵌的歌词（纯 Dart 解析，不依赖原生通道）。
  Future<String?> _localEmbeddedLyric(MusicTrack track) async {
    final path = _localPathOf(track);
    if (path.isEmpty) return null;
    try {
      final tags = await LocalTagReader.read(path);
      final lrc = tags?.lyrics?.trim();
      if (lrc == null || lrc.isEmpty) return null;
      return lrc;
    } catch (_) {
      return null;
    }
  }

  String? _localLrc(MusicTrack track) {
    final path = _localPathOf(track);
    if (path.isEmpty) return null;
    final dot = path.lastIndexOf('.');
    final base = dot > 0 ? path.substring(0, dot) : path;
    final fileName = base.split('/').last;
    final dir = dot > 0 ? path.substring(0, path.lastIndexOf('/')) : '';

    // 1. 同名文件（最常见的存放方式）
    for (final ext in const <String>['.lrc', '.LRC', '.Lrc', '.txt', '.TXT']) {
      final text = _readText('$base$ext');
      if (text != null) return text;
    }

    // 2. 扫同目录，接受大小写 / 空格差异
    if (dir.isNotEmpty) {
      final want = <String>{
        fileName.toLowerCase().trim(),
        track.title.trim().toLowerCase(),
        '${track.artist} - ${track.title}'.trim().toLowerCase(),
        '${track.artist}-${track.title}'.trim().toLowerCase(),
      }..removeWhere((e) => e.isEmpty);
      try {
        final entries = Directory(dir).listSync(followLinks: false);
        for (final e in entries) {
          if (e is! File) continue;
          final name = e.path.split('/').last;
          final i = name.lastIndexOf('.');
          if (i <= 0) continue;
          final ext = name.substring(i + 1).toLowerCase();
          if (ext != 'lrc' && ext != 'txt') continue;
          final stem = name.substring(0, i).trim().toLowerCase();
          if (!want.contains(stem)) continue;
          final text = _readText(e.path);
          if (text != null) return text;
        }
      } catch (_) {}
    }
    return null;
  }

  /// 读文本：先按 UTF-8，失败/乱码再按 Latin-1 兜底（GBK 歌词也会显示成
  /// 可读的进度轴，至少不会整首没词）。
  String? _readText(String path) {
    try {
      final f = File(path);
      if (!f.existsSync()) return null;
      final bytes = f.readAsBytesSync();
      if (bytes.isEmpty) return null;
      var text = utf8.decode(bytes, allowMalformed: true);
      if (text.contains('\uFFFD')) {
        text = latin1.decode(bytes, allowInvalid: true);
      }
      // 去掉 BOM
      if (text.startsWith('\uFEFF')) text = text.substring(1);
      return text.trim().isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  /// 去掉括号内容 / 标点 / 空格，便于「(标准)」「(1)」「(Live)」这类后缀比对。
  static String _normTitle(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[\(（\[【].*?[\)）\]】]'), '')
      .replaceAll(RegExp(r'[^\w\u4e00-\u9fa5]+'), '')
      .trim();

  /// 本地歌曲联网取词：网易云搜索优先，QQ 音乐兜底。
  ///
  /// 本地歌名常带「(标准)」「(1)」等后缀，这里先规范化再模糊比对，
  /// 命中同一首歌的歌手信息加分，避免匹配到同名的翻唱 / DJ 版。
  Future<Lyrics?> _localOnlineLyric(String title, String artist) async {
    final t = _normTitle(title);
    if (t.isEmpty) return null;
    final a = artist.trim();
    final kw = a.isEmpty ? title.trim() : '${title.trim()} $a';

    // ---- 网易云：search 拿候选 → 打分挑最像 → song/lyric 取词 ----
    try {
      final data = await http.getJson(
        'https://music.163.com/api/search/get',
        query: {'s': kw, 'type': 1, 'limit': 10, 'offset': 0},
        headers: {
          'Referer': 'https://music.163.com/',
          'Cookie': 'appver=2.0.2; os=pc;',
          'User-Agent': 'Mozilla/5.0',
        },
      );
      final songs = data is Map
          ? ((data['result'] as Map?)?['songs'])
          : null;
      if (songs is List) {
        String? bestId;
        var bestScore = 0.0;
        for (final e in songs.whereType<Map>()) {
          final ns = _normTitle('${e['name'] ?? ''}');
          if (ns.isEmpty) continue;
          var score = 0.0;
          if (ns == t) {
            score += 60;
          } else if (ns.contains(t) || t.contains(ns)) {
            score += 30;
          } else {
            continue;
          }
          final ars = e['artists'];
          final arName = ars is List
              ? ars.map((x) => '${(x as Map)['name'] ?? ''}').join(' ')
              : '';
          final na = _normTitle(arName);
          final aa = _normTitle(a);
          if (aa.isNotEmpty && na.isNotEmpty) {
            if (na.contains(aa) || aa.contains(na)) score += 25;
          }
          final id = '${e['id'] ?? ''}';
          if (id.isNotEmpty && score > bestScore) {
            bestScore = score;
            bestId = id;
          }
        }
        if (bestId != null) {
          final lrc = await _neteaseById(bestId);
          if (lrc != null && !lrc.isEmpty) return lrc;
        }
      }
    } catch (_) {}

    // ---- QQ 音乐兜底 ----
    try {
      final data = await http.getJson(
        'https://c.y.qq.com/soso/fcgi-bin/client_search_cp',
        query: {'w': kw, 'format': 'json', 'n': 10, 'cr': 1},
        headers: {
          'Referer': 'https://y.qq.com/',
          'User-Agent': 'Mozilla/5.0',
        },
      );
      dynamic json = data;
      if (json is String) {
        final s = json.indexOf('{');
        final e2 = json.lastIndexOf('}');
        if (s >= 0 && e2 > s) {
          try {
            json = jsonDecode(json.substring(s, e2 + 1));
          } catch (_) {}
        }
      }
      final list = json is Map
          ? (((json['data'] as Map?)?['song'] as Map?)?['list'])
          : null;
      if (list is List) {
        for (final e in list.whereType<Map>()) {
          final ns = _normTitle('${e['songname'] ?? ''}');
          if (ns.isEmpty) continue;
          if (!(ns == t || ns.contains(t) || t.contains(ns))) continue;
          final mid = '${e['songmid'] ?? ''}';
          if (mid.isEmpty) continue;
          final lrc = await _qq(
            MusicTrack(
              id: mid,
              source: 'tx',
              title: title,
              artist: artist,
            ),
          );
          if (lrc != null && !lrc.isEmpty) return lrc;
          break;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<Lyrics?> fetch(MusicTrack track) async {
    // 只命中非空缓存：以前 null 也缓存，导致「先播（还没识别出平台 id）
    // → 识别完成后重取」依旧拿到 null，歌词永远不出来。
    final cached = _cache[track.uid];
    if (cached != null) return cached;

    // 网盘歌单：用智能识别到的线上歌曲 id 取词（网易云 / QQ / 酷狗 / 汽水）。
    if (track.source == 'cloud') {
      final ms = '${track.extra['matchSource'] ?? ''}';
      final mid = '${track.extra['matchId'] ?? ''}';
      if (ms.isEmpty || mid.isEmpty) return null;
      final virtual = MusicTrack(
        id: mid,
        source: ms,
        title: '${track.extra['matchedTitle'] ?? track.title}',
        artist: track.artist,
        album: track.album,
      );
      final lrc = await fetch(virtual);
      _cache[track.uid] = lrc;
      return lrc;
    }

    // 本地音乐：① 先读同目录同名 .lrc（用户自己放的最准）；
    // ② 手机里没有歌词文件时，联网按「歌名 + 歌手」匹配（网易云优先 / QQ 兜底），
    //    否则实体歌很多都没有 .lrc，会导致「歌词一直加载失败」。
    if (track.source == 'local') {
      final rawLrc = _localLrc(track);
      if (rawLrc != null) {
        final parsed = parseAuto(rawLrc);
        if (!parsed.isEmpty) {
          _cache[track.uid] = parsed;
          return parsed;
        }
      }
      // ② 音频文件内嵌歌词（ID3 USLT / FLAC LYRICS / M4A ©lyr）
      final embedded = await _localEmbeddedLyric(track);
      if (embedded != null) {
        final parsed = parseAuto(embedded);
        if (!parsed.isEmpty) {
          _cache[track.uid] = parsed;
          return parsed;
        }
      }
      final online = await _localOnlineLyric(track.title, track.artist);
      if (online != null && !online.isEmpty) {
        _cache[track.uid] = online;
        return online;
      }
      return null;
    }

    Lyrics? result;
    // 插件 / CIT 接管后 track.source 常是带前缀的内部 id（如 xxx:qs、
    // sd_cit、qishui-music），精确 switch 与 startsWith('sd') 都会落空，
    // 于是「明明接了歌词却不显示」。这里统一归一到平台 key 再判断。
    final norm = normalizeQualityPlatform(track.source);
    try {
      switch (norm) {
        case 'kg':
          // 酷狗：优先服务端 PC 端歌词（krc 逐字，最准），失败回退 mobi 接口。
          result = await _pcLyric('kg', track.id, name: track.title, artist: track.artist);
          // 插件接管后 track.id 不是真实 hash：按歌名+歌手重搜拿 hash 再取词。
          if (result == null || result.isEmpty) {
            result = await _pcLyricByKeyword('kg', track.title, track.artist);
          }
          if (result == null || result.isEmpty) result = await _kugou(track);
          break;
        case 'tx':
          // QQ：优先服务端 PC 端歌词（fcg PC 端 yrc 逐字），失败再走 mobi 接口。
          result = await _pcLyric('tx', track.id, name: track.title, artist: track.artist);
          // 插件接管后 track.id 不是真实 songmid：按歌名+歌手重搜再取词。
          if (result == null || result.isEmpty) {
            result = await _pcLyricByKeyword('tx', track.title, track.artist);
          }
          if (result == null || result.isEmpty) result = await _qq(track);
          // 搜索出来的 QQ 曲目 id 常常是 songid（纯数字），而歌词接口
          // 只认 songmid —— 直接查必然空。这时按「歌名 + 歌手」重搜一遍
          // 拿 songmid 再取词，解决「QQ 音乐搜索的歌没有歌词」。
          if (result == null || result.isEmpty) {
            result = await _qqByKeyword(track.title, track.artist);
          }
          break;
        case 'wy':
          // 网易云 id 不是纯数字（插件有时给 songmid / 带前缀），
          // 直接查会拿到别的歌的歌词（听起来像「歌词错乱」）。
          final wid = track.id.trim();
          if (RegExp(r'^\d+$').hasMatch(wid)) {
            result = await _netease(track);
          }
          if (result == null || result.isEmpty) {
            result = await neteaseFallback(track);
          }
          break;
        default:
          result = null;
      }
    } catch (_) {
      result = null;
    }

    // 汽水（以及汽水备源 / 插件内部别名）：优先气泡水 Pro 同款的
    // /api/rec/lyric2 逐字歌词 + 中文翻译，再退 /api/qs/lyric 逐行 LRC，
    // 最后退客户端 seo_track 直连。用归一后的 norm 判断，覆盖 sd/qs/qishui
    // 及插件带前缀的内部 id —— 这是「接了汽水 PC 歌词却不显示」的根因。
    if (result == null && norm == 'sd') {
      final qid = track.id.trim().isEmpty ? track.uid : track.id.trim();
      // ① 直接用曲目 id 试（真数字 id 最快）。
      if (RegExp(r'\d{6,}$').hasMatch(qid)) {
        result = await _recLyric2(qid);
        if (result == null || result.isEmpty) result = await _qishuiPcLyric(qid);
      }
      // ② 插件接管的 id 不是真数字：按「歌名 + 歌手」搜汽水真实 id 再取词。
      if (result == null || result.isEmpty) {
        try {
          final kw = track.artist.trim().isEmpty
              ? track.title
              : '${track.title} ${track.artist}';
          final songs = await QishuiCar.instance.search(kw, limit: 8);
          for (final s in songs) {
            if (_normTitle(s.name) != _normTitle(track.title)) continue;
            final got = await _recLyric2(s.id);
            final got2 = (got == null || got.isEmpty)
                ? await _qishuiPcLyric(s.id)
                : got;
            if (got2 != null && !got2.isEmpty) {
              result = got2;
              break;
            }
          }
        } catch (_) {}
      }
      // ③ 最后退客户端 seo_track 直连逐行歌词。
      if (result == null || result.isEmpty) {
        try {
          final lrc = await QishuiDirect.instance
              .lyricLrc(track.uid, title: track.title);
          if (lrc != null && lrc.trim().isNotEmpty) {
            result = LyricService.parseAuto(lrc);
          }
        } catch (_) {}
      }
    }
    if (result != null && result.isEmpty) result = null;
    if (result != null) _cache[track.uid] = result;
    return result;
  }

  /// 在线音乐歌词统一入口。
  ///
  /// [preferTtml] 为 true 时优先使用插件返回的逐字歌词（TTML / QRC，
  /// 汽水 / 酷狗 / 网易云插件均返回字级歌词），拿不到再回退公开 LRC；
  /// 为 false 时顺序相反。
  /// [pluginLyric] 由 UI 层提供（PluginManager.lyric），返回原始歌词文本。
  Future<Lyrics?> fetchOnline(
    MusicTrack track, {
    required bool preferTtml,
    required Future<String?> Function() pluginLyric,
  }) async {
    // 本地歌曲没有插件歌词：直接走「本地 .lrc → 联网匹配」，
    // 避免先去初始化插件（那会多等一次 bootstrap，表现为歌词迟迟不出来）。
    if (track.source == 'local') return fetch(track);
    if (preferTtml) {
      final raw = await _safePluginLyric(pluginLyric);
      if (raw != null) {
        final parsed = parseAuto(raw);
        if (!parsed.isEmpty) {
          // 逐字歌词（TTML / QRC）常常不带译文和音译：这时退回公开接口的
          // 独立翻译 / 音译轨，让 QQ / 网易云 / 酷狗都能三行对照。
          if (!parsed.hasTranslation && !parsed.hasRoman) {
            final enriched = await fetch(track);
            if (enriched != null &&
                !enriched.isEmpty &&
                (enriched.hasTranslation || enriched.hasRoman)) {
              return fillRoman(enriched);
            }
          }
          return fillRoman(parsed);
        }
      }
      final lrc = await fetch(track);
      if (lrc != null && !lrc.isEmpty) return fillRoman(lrc);
      return null;
    }
    final lrc = await fetch(track);
    if (lrc != null && !lrc.isEmpty) return fillRoman(lrc);
    final raw = await _safePluginLyric(pluginLyric);
    if (raw != null) {
      final parsed = parseAuto(raw);
      if (!parsed.isEmpty) return fillRoman(parsed);
    }
    return null;
  }

  /// 服务端 PC 端歌词（QQ / 酷狗 / 网易 / 咪咕统一入口）。
  ///
  /// 走自家网关 /lx/lyric，服务端以 PC 客户端参数请求（cv=1003006 / os=pc），
  /// 返回 QRC / yrc / krc 逐字文本 + 译文。比客户端直连 mobi 接口更准、更全。
  /// 需要平台内的真实 id：QQ=songmid、酷狗=FileHash、网易=数字 id。
  Future<Lyrics?> _pcLyric(
    String source,
    String id, {
    String name = '',
    String artist = '',
  }) async {
    final sid = id.trim();
    if (sid.isEmpty) return null;
    try {
      final data = await http.getJson(
        '${AppConfig.serverBase}/lx/lyric',
        query: {
          'source': source,
          'id': sid,
          'name': name,
          'artist': artist,
          'sharecode': AppConfig.shareCode,
        },
      );
      if (data is! Map) return null;
      final d = data['data'];
      if (d is! Map) return null;
      final content = '${d['content'] ?? ''}';
      if (content.trim().isEmpty) return null;
      final translation = '${d['translation'] ?? ''}';
      // parseAuto 支持 LRC / QRC / yrc / krc 逐字；译文轨合并到每行。
      final parsed = parseAuto(content);
      if (parsed.isEmpty) return null;
      if (translation.trim().isNotEmpty) {
        return withTracks(parsed, translationLrc: translation);
      }
      return parsed;
    } catch (_) {
      return null;
    }
  }

  /// 按「歌名 + 歌手」经我方网关搜到平台真实 id，再走 PC 端逐字歌词。
  ///
  /// 导入插件（lx-cit 等）接管播放后，track.id 常常是插件内部 id / 视频 id，
  /// 直接用它取词必然空（截图「暂无歌词」的根因）。这里按名字重搜一遍拿真实
  /// hash / songmid，再取词；QQ / 酷狗的 PC 逐字都由服务端 /lx/lyric 统一出。
  Future<Lyrics?> _pcLyricByKeyword(
    String source,
    String title,
    String artist,
  ) async {
    if (title.trim().isEmpty) return null;
    final keyword = artist.trim().isEmpty ? title : '$title $artist';
    try {
      final search = await http.getJson(
        '${AppConfig.serverBase}/lx/search',
        query: {
          'source': source,
          'keyword': keyword,
          'sharecode': AppConfig.shareCode,
        },
      );
      final items = search is Map ? (search['data'] ?? search['items']) : null;
      if (items is! List || items.isEmpty) return null;
      // 优先取与歌名完全一致的候选，避免同名翻唱。
      Map? best;
      for (final it in items) {
        if (it is! Map) continue;
        final n = '${it['name'] ?? it['songName'] ?? ''}';
        if (_normTitle(n) == _normTitle(title)) {
          best = it;
          break;
        }
      }
      best ??= items.firstWhere((e) => e is Map, orElse: () => items.first);
      if (best is! Map) return null;
      // 酷狗 id 在 songId（32 位 hash），QQ 也在 songId（songmid）。
      final realId = '${best['songId'] ?? best['hash'] ?? best['id'] ?? ''}';
      if (realId.isEmpty || realId == 'null') return null;
      return await _pcLyric(
        source,
        realId,
        name: title,
        artist: artist,
      );
    } catch (_) {
      return null;
    }
  }

  /// 汽水音乐 PC 端逐字歌词 + 中文翻译（气泡水 Pro 同款）。
  /// 走服务端 /api/rec/lyric2（3003 宿主的 seo_track 逐字接口），
  /// 返回 KRC 逐字内容 + translation 译文轨，比 /api/qs/lyric 的逐行 LRC
  /// 更完整（实测李荣浩《李白》能拿到 6000+ 字节逐字稿）。
  Future<Lyrics?> _recLyric2(String id) async {
    final qid = id.trim();
    if (qid.isEmpty) return null;
    try {
      final data = await http.getJson(
        '${AppConfig.serverBase}/api/rec/lyric2',
        query: {'id': qid, 'sharecode': AppConfig.shareCode},
      );
      if (data is! Map) return null;
      final d = data['data'] ?? data;
      if (d is! Map) return null;
      final content = '${d['content'] ?? ''}';
      if (content.trim().isEmpty) return null;
      final parsed = parseAuto(content);
      if (parsed.isEmpty) return null;
      final translation = '${d['translation'] ?? ''}';
      if (translation.trim().isNotEmpty) {
        return withTracks(parsed, translationLrc: translation);
      }
      return parsed;
    } catch (_) {
      return null;
    }
  }

  /// 汽水音乐 PC 端歌词：服务端 /api/qs/lyric（web 端 seo_track）。
  /// 只需要纯数字 track id，返回逐行 LRC。
  Future<Lyrics?> _qishuiPcLyric(String id) async {
    final qid = id.trim();
    // 汽水 id 必须是纯数字（视频 id / 带前缀 id 接口不认）。
    if (qid.isEmpty || !RegExp(r'^\d+$').hasMatch(qid)) return null;
    try {
      final data = await http.getJson(
        '${AppConfig.serverBase}/api/qs/lyric',
        query: {'id': qid, 'sharecode': AppConfig.shareCode},
      );
      if (data is! Map) return null;
      final lrc = '${data['lrc'] ?? ''}';
      if (lrc.trim().isEmpty) return null;
      final parsed = parseAuto(lrc);
      return parsed.isEmpty ? null : parsed;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _safePluginLyric(Future<String?> Function() pluginLyric) async {
    try {
      final raw = await pluginLyric();
      if (raw == null) return null;
      final text = raw.trim();
      return text.isEmpty ? null : raw;
    } catch (_) {
      return null;
    }
  }

  Future<Lyrics?> _kugou(MusicTrack track) async {
    final search = await http.getJson(
      'https://krcs.kugou.com/search',
      query: {
        'ver': '1',
        'man': 'yes',
        'client': 'mobi',
        'keyword': '',
        'duration': '',
        'hash': track.id,
      },
      headers: {'User-Agent': 'Mozilla/5.0'},
    );
    final candidates = search is Map ? search['candidates'] : null;
    if (candidates is! List || candidates.isEmpty) return null;
    final first = candidates.first;
    if (first is! Map) return null;

    final detail = await http.getJson(
      'https://lyrics.kugou.com/download',
      query: {
        'ver': '1',
        'client': 'pc',
        'id': '${first['id']}',
        'accesskey': '${first['accesskey']}',
        'fmt': 'lrc',
        'charset': 'utf8',
      },
      headers: {'User-Agent': 'Mozilla/5.0'},
    );
    final content = detail is Map ? detail['content'] : null;
    if (content is! String || content.isEmpty) return null;
    final raw = utf8.decode(base64Decode(content), allowMalformed: true);
    final parsed = parseLrc(raw);
    // 酷狗 LRC 自带双语时译文行已被 parseLrc 标记，这里再补音译兜底。
    return fillRoman(parsed);
  }

  /// 歌词轨可能是纯 LRC，也可能是 base64（QQ 某些接口）。
  static String? _lyricTrack(dynamic v) {
    if (v is! String || v.isEmpty) return null;
    if (v.contains('[')) return v;
    try {
      return utf8.decode(base64Decode(v), allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  Future<Lyrics?> _qq(MusicTrack track) async {
    final raw = await http.getJson(
      'https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg',
      query: {'songmid': track.id, 'format': 'json', 'nobase64': '1'},
      headers: {
        'Referer': 'https://y.qq.com/portal/player.html',
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
      },
    );

    dynamic data = raw;
    if (raw is String) {
      final start = raw.indexOf('{');
      final end = raw.lastIndexOf('}');
      if (start >= 0 && end > start) {
        data = jsonDecode(raw.substring(start, end + 1));
      }
    }
    final lyric = data is Map ? _lyricTrack(data['lyric']) : null;
    if (lyric == null || lyric.isEmpty) return null;
    final parsed = parseLrc(lyric);
    // QQ 的翻译 / 音译是独立轨（trans / roma），按时间轴挂到原文行上。
    return fillRoman(withTracks(
      parsed,
      translationLrc: data is Map ? _lyricTrack(data['trans']) : null,
      romanLrc: data is Map ? _lyricTrack(data['roma']) : null,
    ));
  }

  /// 按「歌名 + 歌手」搜 QQ 音乐，拿 songmid 再取词。
  /// 用于搜索结果只带 songid / 没有 mid 的情况。
  Future<Lyrics?> _qqByKeyword(String title, String artist) async {
    final t = _normTitle(title);
    if (t.isEmpty) return null;
    final kw = artist.isEmpty ? title : '$title $artist';
    try {
      final data = await http.getJson(
        'https://c.y.qq.com/soso/fcgi-bin/client_search_cp',
        query: {'w': kw, 'format': 'json', 'n': 10, 'cr': 1},
        headers: {
          'Referer': 'https://y.qq.com/',
          'User-Agent': 'Mozilla/5.0',
        },
      );
      dynamic json = data;
      if (json is String) {
        final s = json.indexOf('{');
        final e = json.lastIndexOf('}');
        if (s >= 0 && e > s) {
          try {
            json = jsonDecode(json.substring(s, e + 1));
          } catch (_) {}
        }
      }
      final list = json is Map
          ? (((json['data'] as Map?)?['song'] as Map?)?['list'])
          : null;
      if (list is! List) return null;
      for (final e in list.whereType<Map>()) {
        final ns = _normTitle('${e['songname'] ?? ''}');
        if (ns.isEmpty) continue;
        if (!(ns == t || ns.contains(t) || t.contains(ns))) continue;
        final mid = '${e['songmid'] ?? ''}';
        if (mid.isEmpty) continue;
        final lrc = await _qq(
          MusicTrack(id: mid, source: 'tx', title: title, artist: artist),
        );
        if (lrc != null && !lrc.isEmpty) return lrc;
      }
    } catch (_) {}
    return null;
  }

  Future<Lyrics?> _netease(MusicTrack track) => _neteaseById(track.id);

  Future<Lyrics?> _neteaseById(String id) async {
    if (id.isEmpty) return null;
    final data = await http.getJson(
      'https://music.163.com/api/song/lyric',
      query: {'id': id, 'lv': '-1', 'kv': '-1', 'tv': '-1'},
      headers: {
        'Referer': 'https://music.163.com/',
        'Cookie': 'appver=2.0.2; os=pc;',
        'User-Agent': 'Mozilla/5.0',
      },
    );
    final lrc = data is Map ? data['lrc'] : null;
    final lyric = lrc is Map ? _lyricTrack(lrc['lyric']) : null;
    if (lyric == null || lyric.isEmpty) return null;
    final parsed = parseLrc(lyric);
    // 网易云 tlyric（中文翻译）、romalrc（罗马音音译）都是独立 LRC。
    final tlyric = data is Map ? data['tlyric'] : null;
    final romalrc = data is Map ? data['romalrc'] : null;
    return fillRoman(withTracks(
      parsed,
      translationLrc: tlyric is Map ? _lyricTrack(tlyric['lyric']) : null,
      romanLrc: romalrc is Map ? _lyricTrack(romalrc['lyric']) : null,
    ));
  }

  /// 网易云歌词兜底（歌词状态栏用）：按「歌名 + 歌手」搜索网易云曲库，
  /// 拿到歌曲 id 再取歌词。用于其他音源没有歌词时补全状态栏歌词。
  Future<Lyrics?> neteaseFallback(MusicTrack track) async {
    if (track.title.isEmpty) return null;
    if (track.source == 'wy') return null; // 网易云音源自身已取过
    final key = 'ne-fallback:${track.uid}';
    if (_cache.containsKey(key)) return _cache[key];
    Lyrics? result;
    try {
      final keyword =
          track.artist.isEmpty ? track.title : '${track.title} ${track.artist}';
      final search = await http.getJson(
        'https://music.163.com/api/search/get',
        query: {'s': keyword, 'type': 1, 'limit': 8},
        headers: {
          'Referer': 'https://music.163.com/',
          'Cookie': 'appver=2.0.2; os=pc;',
          'User-Agent': 'Mozilla/5.0',
        },
      );
      final resultMap = search is Map ? search['result'] : null;
      final songs = resultMap is Map ? resultMap['songs'] : null;
      if (songs is List) {
        for (final item in songs.whereType<Map>()) {
          final name = '${item['name'] ?? ''}';
          if (name != track.title) continue;
          final id = '${item['id'] ?? ''}';
          if (id.isEmpty) continue;
          final lyrics = await _neteaseById(id);
          if (lyrics != null && !lyrics.isEmpty) {
            result = lyrics;
            break;
          }
        }
      }
    } catch (_) {
      result = null;
    }
    if (result != null && result.isEmpty) result = null;
    _cache[key] = result;
    return result;
  }

  /// 行时间戳 `[mm:ss.xx]`
  static final RegExp _lineTag =
      RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');

  /// 逐字时间戳 `<mm:ss.xxx>`（增强型 LRC，网易云 / QQ 音乐的字级歌词）。
  /// 之前完全不认这种写法，整行原样显示成 `<00:52.112>找<00:53.1…`。
  static final RegExp _wordTag =
      RegExp(r'<\s*(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\s*>');

  static Duration _timeOf(RegExpMatch m) {
    final minutes = int.tryParse(m.group(1) ?? '') ?? 0;
    final seconds = int.tryParse(m.group(2) ?? '') ?? 0;
    final fraction = m.group(3);
    var millis = 0;
    if (fraction != null && fraction.isNotEmpty) {
      millis = int.tryParse(fraction.padRight(3, '0').substring(0, 3)) ?? 0;
    }
    return Duration(minutes: minutes, seconds: seconds, milliseconds: millis);
  }

  static Lyrics parseLrc(String raw) {
    final lines = <LyricLine>[];
    // 逐字歌词被拆成「一字一行」时，用来把碎字拼回整句
    var merged = false;

    for (final rawLine in const LineSplitter().convert(raw)) {
      final stamps = _lineTag.allMatches(rawLine).toList();
      final words = _wordTag.allMatches(rawLine).toList();
      if (stamps.isEmpty && words.isEmpty) continue;

      // 两类时间戳都从文本里剔掉，只留歌词本身
      final text = rawLine
          .replaceAll(_lineTag, '')
          .replaceAll(_wordTag, '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (text.isEmpty) continue;

      // 有时间轴就用行时间；只有逐字时间戳（且没有行时间）时取第一个字的时间
      final times = stamps.map(_timeOf).toList();
      if (times.isEmpty) times.add(_timeOf(words.first));

      for (final t in times) {
        // 一字一行的字级歌词：时间挨得很近且字数极少，接到上一句后面
        if (words.isNotEmpty &&
            stamps.isEmpty &&
            merged &&
            lines.isNotEmpty &&
            text.length <= 3 &&
            lines.last.text.length <= 60 &&
            t - lines.last.time <
                const Duration(milliseconds: 1200)) {
          final prev = lines.removeLast();
          lines.add(LyricLine(prev.time, '${prev.text}$text'));
          merged = true;
          continue;
        }
        lines.add(LyricLine(t, text));
        merged = true;
      }
    }

    return _finish(lines);
  }

  /// 收尾：去元信息 → 去重 → 稳定排序。
  ///
  /// 为什么必须做这三步（「网易云歌词错乱」的根因就在这）：
  ///   · 网易云 / QQ 的 LRC 开头会塞 `[00:00.00] 作词 : 赵雷` 这类版权行，
  ///     时间都挤在 0~5 秒，会让整首词的高亮整体前移一格，看着就是「错乱」；
  ///   · 同一句在 LRC 里可能重复出现两次（原文 + 翻译），逐行高亮会来回跳；
  ///   · `List.sort` 不是稳定排序，时间相同的行顺序会被打乱。
  static final RegExp _metaLine = RegExp(
    r'^(作词|作曲|编曲|制作人|监制|出品|发行|录音|混音|母带|吉他|贝斯|鼓|键盘|和声|弦乐|统筹|企划|OP|SP|词|曲)\s*[:：]',
    caseSensitive: false,
  );

  static Lyrics _finish(List<LyricLine> raw) {
    final out = <LyricLine>[];
    for (final line in raw) {
      final text = line.text.trim();
      if (text.isEmpty) continue;
      // 版权 / 制作信息行：只在开头 10 秒内过滤，避免误伤正文
      if (line.time < const Duration(seconds: 10) && _metaLine.hasMatch(text)) {
        continue;
      }
      if (out.isNotEmpty &&
          out.last.time == line.time &&
          out.last.text == text) {
        continue;
      }
      // 双语 LRC：同一时间戳的第二行是译文（网易云 / QQ 常见写法）。
      // 标成译文行而不是丢掉：开关关闭时照旧显示，开启后折叠成小字。
      if (!line.isTranslation &&
          out.isNotEmpty &&
          out.last.time == line.time &&
          out.last.text != text) {
        out.add(
          LyricLine(line.time, text, isTranslation: true),
        );
        continue;
      }
      out.add(line);
    }
    final indexed = <(int, LyricLine)>[
      for (var i = 0; i < out.length; i++) (i, out[i]),
    ];
    indexed.sort((a, b) {
      final c = a.$2.time.compareTo(b.$2.time);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
    return Lyrics([for (final e in indexed) e.$2]);
  }

  // ---------------------------------------------------------------- 音译 / 翻译轨
  /// 把独立的「译文 LRC」「音译 LRC」按时间轴挂到原歌词行上。
  /// 网易云 tlyric、QQ trans 都是单独一份 LRC，时间常有几十毫秒偏差。
  static Lyrics withTracks(
    Lyrics base, {
    String? translationLrc,
    String? romanLrc,
  }) {
    final tm = _lrcMap(translationLrc);
    final rm = _lrcMap(romanLrc);
    if (tm.isEmpty && rm.isEmpty) return base;
    final out = <LyricLine>[];
    for (final l in base.lines) {
      if (l.isTranslation || l.isRoman) {
        out.add(l);
        continue;
      }
      final ms = l.time.inMilliseconds;
      final t = (l.translation?.isNotEmpty ?? false)
          ? l.translation
          : _nearestText(tm, ms);
      final r = (l.roman?.isNotEmpty ?? false)
          ? l.roman
          : _nearestText(rm, ms);
      if (t == null && r == null) {
        out.add(l);
        continue;
      }
      out.add(LyricLine(
        l.time,
        l.text,
        isTranslation: l.isTranslation,
        translation: t ?? l.translation,
        roman: r ?? l.roman,
      ));
    }
    return Lyrics(out);
  }

  static String? _nearestText(Map<int, String> map, int ms) {
    if (map.isEmpty) return null;
    final exact = map[ms];
    if (exact != null) return exact;
    int? bestKey;
    var bestDiff = 450;
    for (final k in map.keys) {
      final d = (k - ms).abs();
      if (d < bestDiff) {
        bestDiff = d;
        bestKey = k;
      }
    }
    return bestKey == null ? null : map[bestKey];
  }

  static Map<int, String> _lrcMap(String? raw) {
    final map = <int, String>{};
    if (raw == null || raw.trim().isEmpty) return map;
    for (final l in const LineSplitter().convert(raw)) {
      final stamps = _lineTag.allMatches(l).toList();
      if (stamps.isEmpty) continue;
      final text = l
          .replaceAll(_lineTag, '')
          .replaceAll(_wordTag, '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (text.isEmpty || _metaLine.hasMatch(text)) continue;
      for (final m in stamps) {
        map.putIfAbsent(_timeOf(m).inMilliseconds, () => text);
      }
    }
    return map;
  }

  /// 平台没下发音译轨时的兜底：日文假名 / 韩文音节转罗马字。
  /// 拉丁字母歌词本身就是发音文本，不做重复转写（返回 null）。
  static String? romanize(String text) {
    if (text.isEmpty) return null;
    final buf = StringBuffer();
    var converted = false;
    final runes = text.runes.toList();
    for (var i = 0; i < runes.length; i++) {
      final c = runes[i];
      // 片假名 → 平假名（Unicode 相差 0x60），共用一张表
      var cp = c;
      if (cp >= 0x30A1 && cp <= 0x30F6) cp -= 0x60;
      if (cp >= 0x3041 && cp <= 0x3096) {
        final ch = String.fromCharCode(cp);
        // 拗音：き/し/ち/に/ひ/み/り/ぎ/じ/び/ぴ + ゃゅょ
        if (i + 1 < runes.length) {
          final n = runes[i + 1];
          var np = n;
          if (np >= 0x30A1 && np <= 0x30F6) np -= 0x60;
          final small = String.fromCharCode(np);
          if ('ゃゅょ'.contains(small)) {
            final stem = _kanaStem[ch];
            if (stem != null) {
              buf.write(stem);
              buf.write({'ゃ': 'a', 'ゅ': 'u', 'ょ': 'o'}[small]);
              converted = true;
              i++;
              continue;
            }
          }
        }
        if (ch == 'っ') {
          // 促音：双写后一个辅音
          if (i + 1 < runes.length) {
            final n = runes[i + 1];
            var np = n;
            if (np >= 0x30A1 && np <= 0x30F6) np -= 0x60;
            final nx = _kana[String.fromCharCode(np)];
            if (nx != null && nx.isNotEmpty) buf.write(nx[0]);
          }
          converted = true;
          continue;
        }
        // 单独出现的假名只查全表，不能走拗音词干（否则 き 会变成 ky）
        final v = _kana[ch];
        if (v != null) {
          buf.write(v);
          converted = true;
          continue;
        }
      }
      // 韩文音节：AC00~D7A3 分解初声 / 中声 / 终声
      if (c >= 0xAC00 && c <= 0xD7A3) {
        final s = c - 0xAC00;
        buf.write(_korInitial[s ~/ 588]);
        buf.write(_korMedial[(s % 588) ~/ 28]);
        buf.write(_korFinal[s % 28]);
        converted = true;
        continue;
      }
      if (c == 0x30FC || c == 0x2015) {
        // 长音符不额外输出，保留前面的元音
        converted = true;
        continue;
      }
      buf.writeCharCode(c);
    }
    if (!converted) return null;
    final out = buf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    return out.isEmpty || out == text ? null : out;
  }

  /// 假名 → 罗马字（拗音词干单独一张，便于拼 きゃ → kya）。
  static const _kanaStem = <String, String>{
    'き': 'ky', 'し': 'sh', 'ち': 'ch', 'に': 'ny', 'ひ': 'hy',
    'み': 'my', 'り': 'ry', 'ぎ': 'gy', 'じ': 'j', 'び': 'by',
    'ぴ': 'py',
  };

  static const _kana = <String, String>{
    'あ': 'a', 'い': 'i', 'う': 'u', 'え': 'e', 'お': 'o',
    'か': 'ka', 'き': 'ki', 'く': 'ku', 'け': 'ke', 'こ': 'ko',
    'さ': 'sa', 'し': 'shi', 'す': 'su', 'せ': 'se', 'そ': 'so',
    'た': 'ta', 'ち': 'chi', 'つ': 'tsu', 'て': 'te', 'と': 'to',
    'な': 'na', 'に': 'ni', 'ぬ': 'nu', 'ね': 'ne', 'の': 'no',
    'は': 'ha', 'ひ': 'hi', 'ふ': 'fu', 'へ': 'he', 'ほ': 'ho',
    'ま': 'ma', 'み': 'mi', 'む': 'mu', 'め': 'me', 'も': 'mo',
    'や': 'ya', 'ゆ': 'yu', 'よ': 'yo',
    'ら': 'ra', 'り': 'ri', 'る': 'ru', 'れ': 're', 'ろ': 'ro',
    'わ': 'wa', 'を': 'wo', 'ん': 'n',
    'が': 'ga', 'ぎ': 'gi', 'ぐ': 'gu', 'げ': 'ge', 'ご': 'go',
    'ざ': 'za', 'じ': 'ji', 'ず': 'zu', 'ぜ': 'ze', 'ぞ': 'zo',
    'だ': 'da', 'ぢ': 'ji', 'づ': 'zu', 'で': 'de', 'ど': 'do',
    'ば': 'ba', 'び': 'bi', 'ぶ': 'bu', 'べ': 'be', 'ぼ': 'bo',
    'ぱ': 'pa', 'ぴ': 'pi', 'ぷ': 'pu', 'ぺ': 'pe', 'ぽ': 'po',
    'ぁ': 'a', 'ぃ': 'i', 'ぅ': 'u', 'ぇ': 'e', 'ぉ': 'o',
    'ゃ': 'ya', 'ゅ': 'yu', 'ょ': 'yo',
  };

  static const _korInitial = <String>[
    'g', 'kk', 'n', 'd', 'tt', 'r', 'm', 'b', 'pp', 's',
    'ss', '', 'j', 'jj', 'ch', 'k', 't', 'p', 'h',
  ];
  static const _korMedial = <String>[
    'a', 'ae', 'ya', 'yae', 'eo', 'e', 'yeo', 'ye', 'o', 'wa',
    'wae', 'oe', 'yo', 'u', 'wo', 'we', 'wi', 'yu', 'eu', 'ui', 'i',
  ];
  static const _korFinal = <String>[
    '', 'k', 'k', 'k', 'n', 'n', 'n', 't', 'l', 'l',
    'l', 'l', 'l', 'l', 'l', 'l', 'm', 'm', 'm', 'p',
    'p', 't', 't', 'ng', 't', 't', 'k', 't', 'p', 't',
  ];

  /// 一行歌词缺音译时，尝试本地转写补上。
  static Lyrics fillRoman(Lyrics base) {
    if (base.hasRoman) return base;
    var any = false;
    final out = <LyricLine>[];
    for (final l in base.lines) {
      if (l.isTranslation || l.isRoman || (l.roman?.isNotEmpty ?? false)) {
        out.add(l);
        continue;
      }
      final r = romanize(l.text);
      if (r != null) any = true;
      out.add(LyricLine(
        l.time,
        l.text,
        isTranslation: l.isTranslation,
        translation: l.translation,
        roman: r ?? l.roman,
      ));
    }
    return any ? Lyrics(out) : base;
  }

  /// 解析「HH:MM:SS.mmm / MM:SS.mmm / SS.mmm」时间戳（TTML 用）。
  static Duration? _parseClock(String? raw) {
    if (raw == null) return null;
    final text = raw.trim();
    if (text.isEmpty) return null;
    // TTML 相对时间：`12.5s` / `950ms` / `1.2m` / `3h`（苹果与部分平台用这种写法）
    final rel = RegExp(
      r'^(\d+(?:\.\d+)?)(h|ms|m|s)$',
      caseSensitive: false,
    ).firstMatch(text);
    if (rel != null) {
      final value = double.tryParse(rel.group(1)!) ?? 0;
      final unit = rel.group(2)!.toLowerCase();
      final ms = switch (unit) {
        'h' => value * 3600000,
        'm' => value * 60000,
        's' => value * 1000,
        _ => value, // ms
      };
      return Duration(milliseconds: ms.round());
    }
    // 纯数字：按秒（TTML 的 frameRate 变体少见，这里不做帧换算）
    if (RegExp(r'^\d+(?:\.\d+)?$').hasMatch(text)) {
      return Duration(milliseconds: (double.parse(text) * 1000).round());
    }
    final parts = text.split(':');
    if (parts.length > 3) return null;
    double seconds = 0;
    for (final part in parts) {
      final value = double.tryParse(part.trim());
      if (value == null || value < 0) return null;
      seconds = seconds * 60 + value;
    }
    return Duration(milliseconds: (seconds * 1000).round());
  }

  /// 判断一段标签属性是不是「译文」角色。
  ///
  /// TTML 里译文分轨的写法五花八门：`ttm:role="x-translation"`、
  /// `role="translation"`、`itunes:role="translation"`，还有直接写
  /// `role="译文"` / `role="翻译"`。以前一律当成正文拼进去，结果同一句
  /// 出现两遍（原文 + 译文），逐行高亮来回跳 —— 就是「TTML 歌词错乱」。
  static bool _isTransRole(String? attrs) {
    if (attrs == null || attrs.isEmpty) return false;
    final match = RegExp(
      r'''role\s*=\s*["']([^"']*)["']''',
      caseSensitive: false,
    ).firstMatch(attrs);
    final value = (match?.group(1) ?? '').toLowerCase();
    if (value.isEmpty) return false;
    return value.contains('trans') ||
        value.contains('译文') ||
        value.contains('翻译') ||
        value.contains('subtitle');
  }

  /// TTML（逐字歌词，W3C / Apple 扩展）解析：
  /// `<p begin="00:00:10.000">` 为行时间，`<span>` 内的字拼成整行文本。
  /// 用正则而非 XML 解析：各平台命名空间差异大，正则更稳。
  ///
  /// 译文轨（`<div ttm:role="translation">` / `<p role="translation">`）
  /// 会被标成译文行，交给 [Lyrics.displayLines] 折叠。
  static Lyrics parseTtml(String raw) {
    // 注释里常有示例标签，先清掉，否则会被当成正文
    final source = raw.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');
    final token = RegExp(
      r'<div\b([^>]*)>|</div>|<p\b([^>]*)>(.*?)</p>',
      dotAll: true,
      caseSensitive: false,
    );
    final beginAttr = RegExp(r'''begin\s*=\s*["']([^"']+)["']''');
    final tagStrip = RegExp(r'<[^>]*>');
    // 标签之间的换行/缩进是排版用的，先压掉，避免字与字之间出现空白
    final betweenTags = RegExp(r'>\s+<');
    final entity = <String, String>{
      '&amp;': '&',
      '&lt;': '<',
      '&gt;': '>',
      '&quot;': '"',
      '&apos;': "'",
      '&#39;': "'",
      '&nbsp;': ' ',
      '&#10;': '\n',
    };
    bool inTransDiv = false;
    final lines = <LyricLine>[];

    for (final match in token.allMatches(source)) {
      final whole = match.group(0) ?? '';
      final lower = whole.toLowerCase();
      if (lower.startsWith('<div')) {
        inTransDiv = _isTransRole(match.group(1));
        continue;
      }
      if (lower.startsWith('</div')) {
        inTransDiv = false;
        continue;
      }
      final attrs = match.group(2) ?? '';
      final body = (match.group(3) ?? '').replaceAll(betweenTags, '><');
      var text = body
          .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
          .replaceAll(tagStrip, '');
      entity.forEach((key, value) {
        text = text.replaceAll(key, value);
      });
      if (text.trim().isEmpty) continue;
      final begin = _parseClock(beginAttr.firstMatch(attrs)?.group(1));
      if (begin == null) continue;
      final trans = inTransDiv || _isTransRole(attrs);
      // 一行里用 <br> 分成两句时，按句拆开（时间相同，后续行顺序保留）
      final pieces = text
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      for (final piece in pieces) {
        lines.add(
          LyricLine(begin, piece, isTranslation: trans),
        );
      }
    }

    // 译文行按时间对齐：TTML 的翻译轨时间和原文不完全一致（常见差 10~200ms）
    // 时，把它们吸到最近的原文行上，避免「译文单独成行」。
    if (lines.any((e) => e.isTranslation)) {
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (!line.isTranslation) continue;
        var best = -1;
        var bestGap = const Duration(milliseconds: 401);
        for (var j = 0; j < lines.length; j++) {
          final other = lines[j];
          if (other.isTranslation) continue;
          final gap = (other.time - line.time).abs();
          if (gap < bestGap) {
            bestGap = gap;
            best = j;
          }
        }
        if (best >= 0) {
          lines[i] = LyricLine(
            lines[best].time,
            line.text,
            isTranslation: true,
          );
        }
      }
    }

    return _finish(lines);
  }

  /// QRC（QQ / 汽水 / 网易云插件的字级歌词）解析：
  /// `[mm:ss.xx]文字(100,200)文字(300,400)`，去掉字级时间戳后按行输出。
  static Lyrics parseQrc(String raw) {
    final lineTag = RegExp(r'^\s*\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');
    final wordTag = RegExp(r'\(\s*\d+\s*,\s*\d+\s*\)');
    final lines = <LyricLine>[];

    for (final rawLine in const LineSplitter().convert(raw)) {
      if (rawLine.trim().isEmpty) continue;
      final match = lineTag.firstMatch(rawLine);
      if (match == null) continue;
      final minutes = int.tryParse(match.group(1) ?? '') ?? 0;
      final seconds = int.tryParse(match.group(2) ?? '') ?? 0;
      final fraction = match.group(3);
      var millis = 0;
      if (fraction != null && fraction.isNotEmpty) {
        millis = int.tryParse(fraction.padRight(3, '0').substring(0, 3)) ?? 0;
      }
      final text = rawLine.substring(match.end).replaceAll(wordTag, '').trim();
      if (text.isEmpty) continue;
      lines.add(
        LyricLine(
          Duration(minutes: minutes, seconds: seconds, milliseconds: millis),
          text,
        ),
      );
    }

    return _finish(lines);
  }

  /// 毫秒轴逐字歌词（QQ yrc / 酷狗 krc）：
  ///   QQ  : `[542,1301]模(542,278)特(820,88) - (908,88)李…`
  ///   酷狗: `[542,1301]<0,278,0>模<278,88,0>特<366,88,0> - …`
  ///
  /// 行标签是 `[毫秒,时长]`（不是 LRC 的 `[分:秒]`），字级标签是 `(毫秒,时长)`
  /// 或 `<毫秒,时长,序号>`。以前 parseAuto 不认这两种，整行掉进 parsePlain，
  /// 字级数字被当成正文显示成 `Lost (14460,420)and`，就是「QQ 歌词错乱」。
  /// 这里把两类数字时间戳全部剥掉，只留干净文字，按行时间输出。
  static Lyrics parseMilliTimed(String raw) {
    // 行标签：[毫秒,时长]  （毫秒可能是 3 位如 [542,1301]，兼容 [1301]）
    final lineTag = RegExp(r'^\s*\[(\d{1,7})(?:\s*,\s*\d+)?\]');
    // 字级标签：(毫秒,时长) 或 <毫秒,时长,序号>
    final wordTag = RegExp(r'\((\d{1,7})\s*,\s*\d+\)|<(\d{1,7})\s*,\s*\d+(?:\s*,\s*\d+)?>');
    final lines = <LyricLine>[];
    for (final rawLine in const LineSplitter().convert(raw)) {
      final m = lineTag.firstMatch(rawLine);
      if (m == null) continue;
      final ms = int.tryParse(m.group(1) ?? '') ?? 0;
      final text = rawLine
          .substring(m.end)
          .replaceAll(wordTag, '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (text.isEmpty) continue;
      lines.add(LyricLine(Duration(milliseconds: ms), text));
    }
    return _finish(lines);
  }

  /// 文本是否像毫秒轴逐字歌词（QQ yrc / 酷狗 krc）。
  static bool _looksMilliTimed(String text) =>
      RegExp(r'\[\d{1,7}\s*,\s*\d+\]').hasMatch(text) &&
      (RegExp(r'\(\d{1,7}\s*,\s*\d+\)').hasMatch(text) ||
          RegExp(r'<\d{1,7}\s*,\s*\d+\s*,\s*\d+>').hasMatch(text));

  /// 自动识别歌词格式：TTML / QRC / LRC / JSON 包装 / 纯文本。
  ///
  /// 网盘歌曲的歌词来自各家平台，格式五花八门（LRC、TTML、QRC、JSON、
  /// 甚至没有时间轴的纯文本），这里统一兜住，保证任何歌都有词可显示。
  static Lyrics parseAuto(String raw) {
    if (raw.trim().isEmpty) return const Lyrics(<LyricLine>[]);
    var text = raw;
    // ① JSON 包装：{"lyric": "...", "ttml": "..."}
    final head = text.trimLeft();
    if (head.startsWith('{') || head.startsWith('[')) {
      try {
        final inner = _lyricFromJson(jsonDecode(text));
        if (inner != null && inner.trim().isNotEmpty) text = inner;
      } catch (_) {}
    }
    // ② base64 包装：少数接口把 LRC 整个 base64 了
    final b64 = text.trim();
    if (!b64.contains('[') &&
        b64.length > 40 &&
        RegExp(r'^[A-Za-z0-9+/=\s]+$').hasMatch(b64)) {
      try {
        final decoded = utf8.decode(base64Decode(b64.replaceAll('\n', '')));
        if (decoded.contains('[') || decoded.contains('<tt')) text = decoded;
      } catch (_) {}
    }

    final trimmed = text.trimLeft();
    // 逐字 LRC（`<00:12.34>字`）也以 `<` 开头，必须先认出来，
    // 否则会被当成 TTML 解析失败后掉进「纯文本」，时间戳原样显示。
    final hasWordTag = _wordTag.hasMatch(text);
    if (!hasWordTag && (trimmed.startsWith('<') || trimmed.contains('<tt'))) {
      final ttml = parseTtml(text);
      if (!ttml.isEmpty) return ttml;
    }
    // QRC 行级特征：时间戳带小数且带 (start,end) 字级时间
    if (RegExp(r'\[\d{1,3}:\d{1,2}\.\d{1,3}\][^\n]*\(\s*\d+\s*,\s*\d+\s*\)')
        .hasMatch(text)) {
      final qrc = parseQrc(text);
      if (!qrc.isEmpty) return qrc;
    }
    // 毫秒轴逐字（QQ yrc `[542,1301]模(542,278)` /
    // 酷狗 krc `[542,1301]<0,278,0>模`）：必须在 LRC 之前识别，
    // 否则 `[542,1301]` 会被 LRC 误当时间轴、字级数字泄漏成正文。
    if (_looksMilliTimed(text)) {
      final mt = parseMilliTimed(text);
      if (!mt.isEmpty) return mt;
    }
    final lrc = parseLrc(text);
    if (!lrc.isEmpty) return lrc;
    // ③ 完全没有时间轴：按行铺开，至少能滚动能看
    return parsePlain(text);
  }

  /// 从 JSON 里递归找歌词正文（各平台字段名不统一）。
  static String? _lyricFromJson(dynamic node, [int depth = 0]) {
    if (depth > 4) return null;
    if (node is String) {
      final t = node.trim();
      if (t.contains('[') && t.contains(']')) return t;
      if (t.contains('<tt')) return t;
      return null;
    }
    if (node is List) {
      for (final e in node) {
        final v = _lyricFromJson(e, depth + 1);
        if (v != null) return v;
      }
      return null;
    }
    if (node is Map) {
      for (final key in const <String>[
        'lyric',
        'lrc',
        'lyrics',
        'ttml',
        'content',
        'words',
        'text',
        'krc',
      ]) {
        if (node.containsKey(key)) {
          final v = _lyricFromJson(node[key], depth + 1);
          if (v != null) return v;
        }
      }
      for (final v in node.values) {
        final found = _lyricFromJson(v, depth + 1);
        if (found != null) return found;
      }
    }
    return null;
  }

  /// 无时间轴的纯文本歌词：按每行 4 秒铺开。
  static Lyrics parsePlain(String raw) {
    final lines = <LyricLine>[];
    var i = 0;
    for (final rawLine in const LineSplitter().convert(raw)) {
      var line = rawLine.trim();
      if (line.isEmpty) continue;
      // 过滤 LRC 元信息 / 纯标记行
      if (RegExp(r'^\[[a-zA-Z]+:.*\]$').hasMatch(line)) continue;
      line = line.replaceAll(RegExp(r'^\[[^\]]*\]'), '').trim();
      // 兜底：任何残留的时间戳标记都不要显示出来
      line = line.replaceAll(_wordTag, '').replaceAll(_lineTag, '').trim();
      if (line.isEmpty) continue;
      lines.add(LyricLine(Duration(seconds: i * 4), line));
      i++;
      if (i > 400) break;
    }
    return Lyrics(lines);
  }
}
