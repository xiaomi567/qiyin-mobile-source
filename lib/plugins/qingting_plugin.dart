import 'dart:convert';

import '../models/music_track.dart';
import '../services/migu_api.dart';
import 'music_plugin.dart';

/// 青听音源适配：识别 `QingMusic/*.json` 这类「线路配置」。
///
/// 该地址只下发平台清单与音质档（`lines[]`），不含可执行脚本，
/// 因此这里把线路落到宿主已有的取流引擎上：
///   汽水 → 汽水插件；哔哩 → 哔哩插件；咪咕 → 宿主直连；QQ/网易云/酷狗/酷我 → Master 脚本。
/// 曲目 source 保留底层平台 id（tx / kg / wy / kw…），取流直接走各自主链路。
class QingtingPlugin implements MusicPlugin {
  QingtingPlugin({
    required this.url,
    required this.lines,
    required this.chain,
    required this.subSourceOf,
    this.rawName = '青听',
    this.degraded = false,
  });

  final String url;

  /// 配置里 enabled 的平台 id，顺序即展示顺序。
  final List<String> lines;

  /// 每个平台一组候选取流引擎（按优先级）：汽水三源、酷狗 → 小酷→Master…
  /// 单个引擎失败就换下一个，避免「某个源被停用就整条青听听不了」。
  final List<MusicPlugin> Function(String key) chain;
  final String Function(String key) subSourceOf;

  final String rawName;

  /// 在线配置没拉到 / 解析失败，用了内置平台清单。
  final bool degraded;

  static const Map<String, String> labels = {
    'qs': '汽水音乐',
    'kg': '酷狗音乐',
    'tx': 'QQ音乐',
    'wy': '网易云音乐',
    'kw': '酷我音乐',
    'bili': '哔哩哔哩',
    'mg': '咪咕音乐',
  };

  /// 青听配置默认的 7 个平台（配置拉不到时的兜底，与在线配置一致）。
  static const List<String> defaultLines = [
    'kw',
    'kg',
    'wy',
    'tx',
    'qs',
    'bili',
    'mg',
  ];

  /// 配置下载失败 / 内容异常时，用内置清单先让音源可用。
  static QingtingPlugin fallback({
    required String url,
    required List<MusicPlugin> Function(String key) chain,
    required String Function(String key) subSourceOf,
  }) =>
      QingtingPlugin(
        url: url,
        lines: defaultLines,
        chain: chain,
        subSourceOf: subSourceOf,
        degraded: true,
      );

  /// 是否是青听 / QingMusic 的配置地址。
  static bool looksLikeUrl(String url) {
    final u = url.toLowerCase();
    return u.contains('qingmusic') ||
        u.contains('qingting') ||
        u.endsWith('.json');
  }

  /// 清洗配置文本：去 BOM、去整行 `//` 注释、去 `/* */` 注释，
  /// 再截取第一个 `{` 到最后一个 `}`（兼容注释里夹带说明文字）。
  static String _clean(String text) {
    var body = text.replaceAll('\uFEFF', '');
    body = body.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
    body = body.replaceAll(RegExp(r'^\s*//.*$', multiLine: true), '');
    final start = body.indexOf('{');
    final end = body.lastIndexOf('}');
    if (start >= 0 && end > start) body = body.substring(start, end + 1);
    return body.trim();
  }

  static List<String> _idsOfLines(dynamic lines) {
    final ids = <String>[];
    if (lines is! List) return ids;
    for (final e in lines) {
      String? id;
      var enabled = true;
      if (e is Map) {
        id = '${e['id'] ?? ''}'.trim();
        enabled = e['enabled'] != false;
      } else if (e is String) {
        id = e.trim();
      }
      if (id == null || id.isEmpty || !enabled) continue;
      if (!labels.containsKey(id) || ids.contains(id)) continue;
      ids.add(id);
    }
    return ids;
  }

  /// JSON 解码失败时的兜底：按 `{ ... }` 块抓 id / enabled。
  static List<String> _idsByRegex(String body) {
    final ids = <String>[];
    for (final m in RegExp(r'\{[^{}]*\}').allMatches(body)) {
      final block = m.group(0) ?? '';
      final idm = RegExp(
        r'''["']?id["']?\s*:\s*["']([A-Za-z]{1,6})["']''',
      ).firstMatch(block);
      if (idm == null) continue;
      final id = idm.group(1)!;
      if (!labels.containsKey(id) || ids.contains(id)) continue;
      if (RegExp(r'''["']?enabled["']?\s*:\s*false''').hasMatch(block)) {
        continue;
      }
      ids.add(id);
    }
    return ids;
  }

  /// 解析配置文本；不是青听线路配置时返回 null。
  static QingtingPlugin? parse({
    required String text,
    required String url,
    required List<MusicPlugin> Function(String key) chain,
    required String Function(String key) subSourceOf,
  }) {
    if (text.trim().isEmpty) return null;
    final body = _clean(text);
    if (!body.startsWith('{')) return null;

    var ids = const <String>[];
    try {
      final data = jsonDecode(body);
      if (data is Map) {
        dynamic lines = data['lines'];
        final nested = data['data'];
        if (lines == null && nested is Map) lines = nested['lines'];
        if (lines != null) ids = _idsOfLines(lines);
      }
    } catch (_) {
      // JSON 里可能混了注释 / 尾逗号：走正则兜底。
    }
    if (ids.isEmpty) {
      // 只要文本里出现 lines 字段，就按青听配置处理。
      if (!RegExp(r'''["']?lines["']?\s*:''').hasMatch(body)) return null;
      ids = _idsByRegex(body);
    }
    if (ids.isEmpty) return null;

    final nameMatch = RegExp(r'@name\s+(\S+)').firstMatch(text);
    return QingtingPlugin(
      url: url,
      lines: ids,
      chain: chain,
      subSourceOf: subSourceOf,
      rawName: nameMatch?.group(1) ?? '青听',
    );
  }

  /// 该平台的候选引擎：由宿主按「已就绪 + 用户启用优先」排好序传进来。
  List<MusicPlugin> _engines(String key) {
    try {
      return chain(key);
    } catch (_) {
      return const <MusicPlugin>[];
    }
  }

  static String _keyOf(String source) =>
      source.contains(':') ? source.substring(source.indexOf(':') + 1) : source;

  @override
  String get id => 'qt';

  @override
  String get displayName => '青听';

  @override
  String get description =>
      degraded ? '青听音源 · 7 平台（配置下载失败）' : '青听音源 · $url';

  @override
  PluginStatus get status =>
      lines.isEmpty ? PluginStatus.idle : PluginStatus.ready;

  @override
  String get statusMessage => lines.isEmpty
      ? '线路配置为空'
      : degraded
          ? '已就绪 · ${lines.length} 个平台'
          : '已就绪 · ${lines.length} 个平台';

  /// 平台清单只由线路配置决定：底层脚本还在加载 / 某个平台暂时取不到，
  /// 也不该让整条青听音源从列表里「消失」。
  @override
  List<PluginSource> get sources {
    final out = <PluginSource>[];
    for (final key in lines) {
      final label = labels[key];
      if (label == null) continue;
      var qualities = const <String>['128k', '320k', 'flac'];
      if (key != 'mg') {
        // 任何一个底层插件抛异常，都不能把整张插件页带崩。
        try {
          for (final target in _engines(key)) {
            var hit = false;
            for (final s in target.sources) {
              if (s.id == subSourceOf(key) && s.qualities.isNotEmpty) {
                qualities = s.qualities;
                hit = true;
                break;
              }
            }
            if (hit) break;
          }
        } catch (_) {}
      }
      out.add(
        PluginSource(
          id: 'qt:$key',
          name: '$label · 青听',
          qualities: qualities,
        ),
      );
    }
    return out;
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<List<MusicTrack>> search(
    String sourceId,
    String keyword, {
    int page = 1,
  }) async {
    final key = _keyOf(sourceId);
    List<MusicTrack> list = const <MusicTrack>[];
    if (key == 'mg') {
      list = await MiguApi.instance.search(keyword, page: page);
    } else {
      for (final target in _engines(key)) {
        try {
          final got = await target.search(
            subSourceOf(key),
            keyword,
            page: page,
          );
          if (got.isNotEmpty) {
            list = got;
            break;
          }
        } catch (_) {}
      }
    }
    // 曲目带上 `qt:` 前缀：播放时回到青听再分派到「当前真正可用」的引擎。
    // 不加前缀的话 kg / tx / mg 会被 pluginForSource 派给别的源，
    // 表现就是「能搜到、点了播不了」。
    return list
        .map((t) => t.copyWith(source: 'qt:$key'))
        .toList(growable: false);
  }

  @override
  Future<String?> resolveUrl(MusicTrack track, String quality) async {
    final key = _keyOf(track.source);
    final base = track.copyWith(source: subSourceOf(key));
    if (key == 'mg') {
      final url = await MiguApi.instance.stream(track.copyWith(source: 'mg'), quality);
      if (url != null && url.isNotEmpty) return url;
    }
    for (final target in _engines(key)) {
      try {
        final url = await target.resolveUrl(base, quality);
        if (url != null && url.isNotEmpty) return url;
      } catch (_) {}
    }
    return null;
  }

  @override
  Future<String?> lyric(MusicTrack track) async {
    final key = _keyOf(track.source);
    if (key == 'mg') return null;
    final base = track.copyWith(source: subSourceOf(key));
    for (final target in _engines(key)) {
      try {
        final text = await target.lyric(base);
        if (text != null && text.trim().isNotEmpty) return text;
      } catch (_) {}
    }
    return null;
  }

  @override
  Future<void> dispose() async {}
}
