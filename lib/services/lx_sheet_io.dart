import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import '../models/music_sheet.dart';
import '../models/music_track.dart';

/// 洛雪音乐（LX Music）`.lxmc` 歌单文件的读写。
///
/// 兼容的这些顶层 type（洛雪自己的定义）：
/// - `playListPart` / `playListPart_v2`：单个歌单（`data` 是一个带 `list` 的对象）
///   洛雪导出文件名为 `lx_list_part_<歌单名>.lxmc`；
/// - `playList_v2` / `playList`：歌单集（`data` 是数组，前两项固定是试听列表
///   与收藏列表），洛雪导出文件名为 `lx_list.lxmc`，第三方工具常写成
///   `online_sollinv1_xxx.lxmc`；
/// - `allData` / `allData_v2`：整包备份（`data.playList` 才是歌单数组），
///   洛雪导出文件名为 `lx_backup_*.lxmc`；
/// - `defautlList`：极老版本的试听列表（洛雪原代码里就是这个拼写）。
class LxSheetCodec {
  const LxSheetCodec._();

  // ---------------------------------------------------------------------
  // 导出
  // ---------------------------------------------------------------------

  /// 单个歌单 → `playListPart_v2`（洛雪「导出歌单」同款结构）。
  static String encodeSheet(MusicSheet sheet) {
    return const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
      'type': 'playListPart_v2',
      'data': <String, dynamic>{
        'id': 'miu_${sheet.id}',
        'name': sheet.title,
        'list': sheet.tracks.map(_toLxMusicInfo).toList(),
      },
    });
  }

  /// 洛雪的 `.lxmc` 实际是 **gzip 压缩后的 JSON**（桌面版与移动版都是
  /// `JSON.stringify` 之后 gzip 再落盘），纯文本 JSON 只是 `.json` 备份。
  /// 导出必须压缩，否则洛雪读不出。
  static Uint8List encodeSheetBytes(MusicSheet sheet) =>
      Uint8List.fromList(gzip.encode(utf8.encode(encodeSheet(sheet))));

  static Uint8List encodeSheetsBytes(List<MusicSheet> sheets) =>
      Uint8List.fromList(gzip.encode(utf8.encode(encodeSheets(sheets))));

  /// 全部歌单 → `playList_v2`（洛雪「导出歌单」/ 歌单集同款结构）。
  ///
  /// 刻意**不**放 `default` / `love` 两个占位：洛雪导入时按 id 合并，
  /// 没有这两项就不会动对方的试听列表和收藏列表，只把歌单追加进去；
  /// 放了空占位反而会把对方的试听 / 收藏清空。
  static String encodeSheets(List<MusicSheet> sheets) {
    final lists = <Map<String, dynamic>>[
      for (final sheet in sheets)
        <String, dynamic>{
          'id': 'miu_${sheet.id}',
          'name': sheet.title,
          'list': sheet.tracks.map(_toLxMusicInfo).toList(),
        },
    ];
    return const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
      'type': 'playList_v2',
      'data': lists,
    });
  }

  /// 宿主曲目 → 洛雪 musicInfo。
  ///
  /// 优先沿用 [MusicTrack.extra]（插件返回的原始 musicInfo，里面有 kg 的
  /// hash、tx 的 strMediaMid、meta.qualitys）：直接丢掉会让洛雪按 id 取流
  /// 失败，「导过去能看不能放」。缺字段才用宿主字段补齐。
  static Map<String, dynamic> _toLxMusicInfo(MusicTrack track) {
    final out = Map<String, dynamic>.from(track.extra);
    final meta = <String, dynamic>{};
    final rawMeta = out['meta'];
    if (rawMeta is Map) meta.addAll(Map<String, dynamic>.from(rawMeta));

    final pureId = _pureId(track.id);
    final songId = '${meta['songId'] ?? out['songmid'] ?? pureId}'.trim();
    meta['songId'] = songId.isEmpty ? pureId : songId;
    if ('${meta['albumName'] ?? ''}'.trim().isEmpty) {
      meta['albumName'] = track.album;
    }
    if ('${meta['picUrl'] ?? ''}'.trim().isEmpty && (track.cover ?? '').isNotEmpty) {
      meta['picUrl'] = track.cover;
    }
    // 洛雪导入会对每条数据跑 fixNewMusicInfoQuality，里面直接读
    // `meta._qualitys.flac32bit`：_qualitys 不存在时它自己会抛 TypeError，
    // 整份歌单都导不进去。这里补空对象 / 空数组兜底。
    if (meta['_qualitys'] is! Map) meta['_qualitys'] = <String, dynamic>{};
    if (meta['qualitys'] is! List) meta['qualitys'] = <dynamic>[];

    final source = _lxSource(track.source);
    out['id'] = '${source}_${meta['songId']}';
    out['name'] = track.title;
    out['singer'] = track.artist;
    out['source'] = source;
    final interval = _formatInterval(track.duration);
    if (interval != null) {
      out['interval'] = interval;
    } else if (out['interval'] is! String) {
      out['interval'] = null;
    }
    out['meta'] = meta;
    return out;
  }

  // ---------------------------------------------------------------------
  // 导入
  // ---------------------------------------------------------------------

  /// 直接读文件字节：`.lxmc` 是 gzip，`.json` 是明文，两种都认。
  static LxImportResult decodeBytes(List<int> bytes) {
    if (bytes.isEmpty) return LxImportResult.error('文件内容为空');
    dynamic plain = bytes;
    if (bytes.length > 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
      try {
        plain = gzip.decode(bytes);
      } catch (_) {
        return LxImportResult.error('lxmc 解压失败（文件可能已损坏）');
      }
    }
    String text;
    try {
      text = utf8.decode(plain, allowMalformed: true);
    } catch (_) {
      return LxImportResult.error('文件编码无法识别');
    }
    return decode(text);
  }

  /// 解析一个 `.lxmc` / `.json` 文本。不抛异常，失败时把原因放进
  /// [LxImportResult.error]，由调用方决定怎么提示。
  static LxImportResult decode(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return LxImportResult.error('文件内容为空');

    dynamic root;
    try {
      root = jsonDecode(trimmed);
      // 洛雪 PC v1.14.0 曾把数据序列化两次，导出的文件里是个字符串
      if (root is String) root = jsonDecode(root);
    } catch (_) {
      return LxImportResult.error('不是有效的歌单文件（内容不是 JSON）');
    }

    String kind;
    List<dynamic> containers;
    if (root is List) {
      // 少数工具只导出 data 数组，没有外层 type
      kind = 'playList_v2';
      containers = root;
    } else if (root is Map) {
      final type = '${root['type'] ?? ''}'.trim();
      kind = type.isEmpty ? 'unknown' : type;
      final data = root['data'];
      switch (type) {
        case 'playListPart':
        case 'playListPart_v2':
        case 'defautlList':
        case 'playList_v2':
        case 'playList':
          containers = data is List
              ? data
              : (data is Map ? <dynamic>[data] : const <dynamic>[]);
          break;
        case 'allData':
        case 'allData_v2':
          final playList = data is Map ? data['playList'] : null;
          containers = playList is List
              ? playList
              : (playList is Map ? <dynamic>[playList] : const <dynamic>[]);
          if (containers.isEmpty &&
              data is Map &&
              data['defaultList'] is Map) {
            containers = <dynamic>[data['defaultList']];
          }
          break;
        default:
          // 没有 type 或 type 不认识：按结构猜，别直接判死
          if (data is List) {
            containers = data;
          } else if (data is Map && data['list'] is List) {
            containers = <dynamic>[data];
          } else if (root['list'] is List) {
            containers = <dynamic>[root];
          } else {
            return LxImportResult.error(
              '无法识别的歌单文件（type=${type.isEmpty ? '空' : type}）',
            );
          }
      }
    } else {
      return LxImportResult.error('无法识别的歌单文件');
    }

    final sheets = <MusicSheet>[];
    var skipped = 0;
    for (final container in containers) {
      if (container is! Map) {
        skipped++;
        continue;
      }
      final rawList = container['list'];
      if (rawList is! List) continue;

      final tracks = <MusicTrack>[];
      for (final item in rawList) {
        if (item is! Map) {
          skipped++;
          continue;
        }
        final track = _fromLxMusicInfo(item);
        if (track == null) {
          skipped++;
          continue;
        }
        tracks.add(track);
      }

      final title = '${container['name'] ?? ''}'.trim();
      sheets.add(
        MusicSheet(
          id: 'lx_${DateTime.now().microsecondsSinceEpoch}_${sheets.length}',
          title: title.isEmpty ? '洛雪歌单 ${sheets.length + 1}' : title,
          author: '洛雪音乐',
          cover: tracks.isEmpty ? null : tracks.first.cover,
          source: tracks.isEmpty ? 'lx' : tracks.first.source,
          tracks: tracks,
        ),
      );
    }

    if (sheets.isEmpty) {
      return LxImportResult.error(
        '文件里没有可导入的歌曲（type=$kind'
        '${skipped > 0 ? '，跳过 $skipped 首' : ''}）',
      );
    }
    return LxImportResult(sheets: sheets, kind: kind, skipped: skipped);
  }

  static MusicTrack? _fromLxMusicInfo(Map raw) {
    final source = _appSource('${raw['source'] ?? ''}');
    // local：洛雪本地文件路径在这台设备上并不存在，导进来只会是一堆
    // 「点了不放」的灰条，直接跳过并计数。
    if (source == null) return null;

    final meta = raw['meta'] is Map
        ? Map<String, dynamic>.from(raw['meta'] as Map)
        : const <String, dynamic>{};
    final id = '${meta['songId'] ?? raw['songmid'] ?? raw['id'] ?? ''}'.trim();
    final name = '${raw['name'] ?? ''}'.trim();
    if (id.isEmpty || name.isEmpty) return null;

    return MusicTrack(
      id: id,
      source: source,
      title: name,
      artist: '${raw['singer'] ?? ''}',
      album: '${meta['albumName'] ?? ''}',
      cover: _str(meta['picUrl'] ?? raw['img'] ?? raw['pic']),
      duration: _parseInterval(raw['interval']),
      // 原样带回：洛雪插件取流要 hash / strMediaMid / qualitys 这些字段
      extra: <String, dynamic>{...raw.cast<String, dynamic>(), 'source': source},
    );
  }

  // ---------------------------------------------------------------------
  // 工具
  // ---------------------------------------------------------------------

  static const Map<String, String> _toLxSources = <String, String>{
    'bili': 'bilibili',
  };

  static const Map<String, String> _fromLxSources = <String, String>{
    'bilibili': 'bili',
  };

  static String _lxSource(String source) => _toLxSources[source] ?? source;

  static String? _appSource(String source) {
    final mapped = _fromLxSources[source] ?? source;
    const supported = <String>{
      'kg',
      'kw',
      'tx',
      'wy',
      'mg',
      'bili',
      'sd',
      'qs',
      'qishui',
    };
    return supported.contains(mapped) ? mapped : null;
  }

  /// 去掉宿主/插件给 id 加的平台前缀（`tx-123`、`kg_abc`），只留纯 id。
  static String _pureId(String id) => id.trim().replaceFirst(
    RegExp(
      r'^(tx|wy|kg|kw|mg|sd\d*|qq|qishui|cloud|bili)[-_:]',
      caseSensitive: false,
    ),
    '',
  );

  static String? _str(Object? value) {
    final text = '${value ?? ''}'.trim();
    return text.isEmpty ? null : text;
  }

  static String? _formatInterval(Duration? duration) {
    if (duration == null || duration.inSeconds <= 0) return null;
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }

  /// `"03:45"` / `"1:02:03"` → Duration。
  static Duration? _parseInterval(Object? value) {
    if (value is num && value > 0) {
      return Duration(milliseconds: value > 10000 ? value.toInt() : (value * 1000).toInt());
    }
    final text = '${value ?? ''}'.trim();
    if (text.isEmpty) return null;
    final parts = text.split(':');
    if (parts.length < 2 || parts.length > 3) return null;
    final nums = parts.map(int.tryParse).toList();
    if (nums.any((e) => e == null)) return null;
    var seconds = 0;
    for (final n in nums) {
      seconds = seconds * 60 + n!;
    }
    return seconds <= 0 ? null : Duration(seconds: seconds);
  }
}

/// 一次解析的结果。[error] 非空表示整份文件不能用（此时 [sheets] 为空）。
class LxImportResult {
  LxImportResult({required this.sheets, required this.kind, this.skipped = 0})
    : error = null;

  LxImportResult.error(this.error)
    : sheets = const <MusicSheet>[],
      kind = '',
      skipped = 0;

  final List<MusicSheet> sheets;
  final String kind;
  final int skipped;
  final String? error;

  int get trackCount =>
      sheets.fold<int>(0, (sum, sheet) => sum + sheet.tracks.length);
}
