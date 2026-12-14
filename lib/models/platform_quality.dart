/// 各音乐平台支持的音质档位（「音质设置」页展示用）。
///
/// 只做展示与选择：真正取流时由插件按平台能力降级，
/// 这里列的是平台官方档位，按「高 → 低」排列。
class QualityOption {
  const QualityOption({
    required this.key,
    required this.title,
    this.tag = '',
    this.desc = '',
  });

  /// 音质标识（与插件 quality 字段一致）：master / hires / flac / 320k / 128k …
  final String key;

  /// 档位名称（无损 / 超清母带 …）
  final String title;

  /// 权益标签：SVIP / VIP / 空
  final String tag;

  /// 一句话说明（码率 / 位深）
  final String desc;
}

class PlatformQualitySpec {
  const PlatformQualitySpec({
    required this.id,
    required this.name,
    required this.enabled,
    required this.options,
  });

  /// 音源标识：wy / tx / kg / kw / mg / sd / apple
  final String id;
  final String name;

  /// 该平台当前是否已接入（未接入的只展示档位，不可选）
  final bool enabled;
  final List<QualityOption> options;

  QualityOption? optionOf(String key) {
    for (final o in options) {
      if (o.key == key) return o;
    }
    return null;
  }

  /// 该平台支持的最高档位。
  QualityOption? get best => options.isEmpty ? null : options.first;
}

/// 平台音质表（网易云 / QQ / 酷狗 / 酷我 / 咪咕 / 汽水 / Apple Music / JOOX）。
const List<PlatformQualitySpec> kPlatformQualities = [
  PlatformQualitySpec(
    id: 'wy',
    name: '网易云音乐',
    enabled: true,
    options: [
      QualityOption(key: 'master', title: '超清母带 · Master', tag: 'SVIP', desc: '192kHz / 24bit · 母带级'),
      QualityOption(key: 'surround', title: '沉浸环绕声 · Surround', tag: 'SVIP', desc: 'Surround · 沉浸环绕'),
      QualityOption(key: 'spatial', title: '高清臻音 · Spatial', tag: 'SVIP', desc: 'Spatial · 高清臻音'),
      QualityOption(key: 'flac', title: '无损 · Lossless', tag: 'VIP', desc: 'Lossless 真无损'),
      QualityOption(key: '320k', title: '超高 · Exhigh', desc: 'Exhigh · 320kbps'),
      QualityOption(key: '128k', title: '标准', desc: 'Standard · 128kbps'),
    ],
  ),
  // QQ 音乐：对齐音质面板官方六档（DTS:X空间音频 / 臻品母带 / Master母带 /
  // 无损品质 / 高品质 / 标准品质）。dts 与 hi_res 是聚合脚本声明的档位，
  // 以前没映射会露出英文 key，现在都收敛到官方中文名。
  PlatformQualitySpec(
    id: 'tx',
    name: 'QQ音乐',
    enabled: true,
    options: [
      QualityOption(key: 'dts', title: 'DTS:X空间音频', tag: 'SVIP', desc: 'DTS:X 空间音频 · 沉浸式'),
      QualityOption(key: 'master', title: '臻品母带', tag: 'SVIP', desc: '母带级解析 · 细节更丰富'),
      QualityOption(key: 'hires', title: 'Master 母带', tag: 'SVIP', desc: '录音室母带级听感'),
      QualityOption(key: 'flac', title: '无损音质', tag: 'VIP', desc: '原声细节完整保留'),
      QualityOption(key: '320k', title: '高品质', desc: '细节更丰富'),
      QualityOption(key: '128k', title: '标准音质', desc: '流畅稳定 · 省流量'),
    ],
  ),
  // 酷狗音乐：按用户要求去掉 Master母带 / Hi-Res 24bit / 蝰蛇全景声，
  // 只保留官方三档（无损 / 高品质 / 标准）。
  PlatformQualitySpec(
    id: 'kg',
    name: '酷狗音乐',
    enabled: true,
    options: [
      QualityOption(key: 'flac', title: '无损', tag: 'VIP', desc: '16bit/44.1kHz · 无损'),
      QualityOption(key: '320k', title: '高品质', desc: '320kbps · 高品质'),
      QualityOption(key: '128k', title: '标准', desc: '128kbps · 标准音质，省流量'),
    ],
  ),
  PlatformQualitySpec(
    id: 'kw',
    name: '酷我音乐',
    enabled: true,
    options: [
      QualityOption(key: 'flac', title: '无损', tag: 'VIP', desc: 'FLAC 真无损'),
      QualityOption(key: '320k', title: '超品', desc: '320kbps'),
      QualityOption(key: '192k', title: '较高', desc: '192kbps'),
      QualityOption(key: '128k', title: '标准', desc: '128kbps'),
    ],
  ),
  PlatformQualitySpec(
    id: 'mg',
    name: '咪咕音乐',
    enabled: true,
    options: [
      QualityOption(key: 'flac', title: '无损', tag: 'VIP', desc: 'FLAC 真无损'),
      QualityOption(key: '320k', title: '高品质', desc: '320kbps'),
      QualityOption(key: '128k', title: '标准', desc: '128kbps'),
    ],
  ),
  // 波点音乐已按需求下线：不再出现在音质设置 / 搜索 / 换源里。
  // 汽水：按用户要求去掉「超清全景声(atmos)」「录音室音质(hires)」，
  // 只保留官方三档（无损 / 超高 / 标准）。
  PlatformQualitySpec(
    id: 'sd',
    name: '汽水音乐',
    enabled: true,
    options: [
      QualityOption(key: 'flac', title: '无损', tag: 'VIP', desc: 'Lossless'),
      QualityOption(key: '320k', title: '超高', desc: 'Exhigh · 高品'),
      QualityOption(key: '128k', title: '标准', desc: 'Standard'),
    ],
  ),
  // JOOX 已按需求下线：不再出现在音质设置 / 搜索胶囊 / 换源清单里。
  PlatformQualitySpec(
    id: 'apple',
    name: 'Apple Music',
    enabled: true,
    options: [
      QualityOption(
        key: 'flac',
        title: '无损',
        desc: 'Apple 原文件（ALAC / FLAC）',
      ),
      QualityOption(key: '320k', title: '高品质', desc: '320kbps'),
      QualityOption(key: '128k', title: '标准', desc: '128kbps'),
    ],
  ),
];

/// 音质 key → 中文名（**全 App 唯一一份通用口径**）。
///
/// 以前这里一套（极高 320k / 高解析无损）、播放页与音质面板各一套
/// （高品 / Hi-Res），同一个档位在「音源检测」「播放页胶囊」「音质面板」
/// 显示成三个名字，用户看着就是「识别不一致、信息对不上」。
/// 现在全部走这张表，平台官方叫法（QQ 臻品 / 酷狗蝰蛇）只在有平台上下文时覆盖。
const Map<String, String> kQualityNameMap = {
  'dts': 'DTS:X空间音频',
  'master': '母带',
  'hires': 'Hi-Res',
  'flac24bit': 'Hi-Res 24bit',
  'flac': '无损',
  'lossless': '无损',
  'wav': 'WAV 无损',
  'atmos': '全景声',
  'atmos_plus': '全景声 2.0',
  'surround': '沉浸环绕声',
  'spatial': '高清臻音',
  'jyeffect': '臻音',
  'sky': '环绕声',
  'dolby': '杜比全景声',
  '256k': 'AAC 256k',
  '320k': '高品',
  'highest': '高品',
  'high': '高品',
  '192k': '较高',
  'higher': '较高',
  '128k': '标准',
  'medium': '标准',
  'standard': '标准',
  '64k': '流畅',
  'local': '本地',
};

String qualityLabelOf(String key) => kQualityNameMap[key] ?? key;

/// 把脚本声明的音质标识归一成宿主认的 key。
///
/// 落雪 / LX 脚本的写法很杂：`FLAC`、`flac24bit`、`flac_24bit`、`sq`、
/// `lossless`、`high`、`320`、`Hi-Res`…… 不统一就会「识别不准」——
/// 同一个无损在音质面板显示成 `FLAC`、下载页又显示成「高品」。
/// 归一后所有页面（音质面板 / 下载页 / 播放设置）读的都是同一套 key。
String normalizeQualityKey(String raw) {
  var s = raw.trim().toLowerCase();
  if (s.isEmpty) return s;
  s = s.replaceAll(RegExp(r'[\s_\-]'), '');
  switch (s) {
    case 'sq':
    case 'lossless':
    case 'flaclossless':
      return 'flac';
    case 'flac24':
    case 'flac24bit':
    case 'flac24192':
    case '24bit':
    case '24bitflac':
      return 'flac24bit';
    case 'hires':
    case 'highres':
    case 'hireslossless':
      return 'hires';
    case 'hq':
    case 'high':
    case 'exhigh':
    case 'highest':
    case 'veryhigh':
      return '320k';
    case 'standard':
    case 'std':
    case 'normal':
    case 'low':
    case 'basic':
      return '128k';
    case 'medium':
      return '192k';
    case 'jymaster':
    case 'master':
    case 'mastertape':
      return 'master';
    case 'atmosplus':
      return 'atmos_plus';
    case 'dolby':
    case 'dolbyatmos':
      return 'atmos';
    case '320':
      return '320k';
    case '192':
      return '192k';
    case '128':
      return '128k';
    case '64':
      return '64k';
  }
  // 纯数字 + k / bps 写法（320kbps → 320k）
  final mbps = RegExp(r'^(\d{2,3})\s*kbps$').firstMatch(s);
  if (mbps != null) return '${mbps.group(1)}k';
  return s;
}


/// 音质档位从高到低的统一排序权重。
///
/// 音质页与下载页都按这张表排：脚本 / 接口声明的是「低 → 高」的数组，
/// 直接反转让母带跑到底下；这里用固定权重，四平台（汽水 / 酷狗 / QQ /
/// 网易云）与 JOOX 一眼看下去都是「母带 → Hi-Res → 无损 → 320K → 128K」。
const Map<String, int> kQualityRank = {
  // QQ DTS:X 空间音频是聚合脚本声明的最高档（单曲 200MB 级），排最前。
  'dts': -1,
  'master': 0,
  'hires': 1,
  'flac24bit': 2,
  'flac': 3,
  'lossless': 4,
  'wav': 5,
  'atmos': 6,
  'atmos_plus': 7,
  'surround': 8,
  'spatial': 9,
  'jyeffect': 10,
  'sky': 11,
  'dolby': 12,
  '320k': 20,
  'highest': 21,
  'high': 22,
  '256k': 23,
  '192k': 24,
  'higher': 25,
  '128k': 30,
  'medium': 31,
  'standard': 32,
  '64k': 40,
};

/// 按 [kQualityRank] 排序（高 → 低），未知档位排在最后并保持原顺序。
List<String> sortQualityKeys(Iterable<String> keys) {
  // 统一归一后再排：脚本写的 `FLAC` / `sq` 与宿主 key 混在一起时，
  // 权重查不到会被当成未知档位排到最后（看着像「音质识别错乱」）。
  final list = keys.map(normalizeQualityKey).toSet().toList();
  final indexed = <String, int>{};
  for (var i = 0; i < list.length; i++) {
    indexed[list[i]] = i;
  }
  list.sort((a, b) {
    final ra = kQualityRank[a.toLowerCase()] ?? 99;
    final rb = kQualityRank[b.toLowerCase()] ?? 99;
    if (ra != rb) return ra.compareTo(rb);
    return (indexed[a] ?? 0).compareTo(indexed[b] ?? 0);
  });
  return list;
}

/// 平台 id 归一：`lx2_tx` / `tx:abc` / `qq` → `tx`；
/// `gdjoox` / `jo` / `joox` → `joox`；`qs` / `qishui` / `sd2` → `sd`。
///
/// 音质面板、下载页、播放设置、取流链路共用这一份规则，
/// 否则同一首歌在不同页面会按不同平台取档位，看着就是「识别不一致」。
String normalizeQualityPlatform(String source) {
  var s = source.trim().toLowerCase();
  if (s.isEmpty) return s;
  if (s.contains(':')) s = s.split(':').last;
  final prefix = RegExp(r'^[a-z][a-z0-9]*_([a-z]+)$').firstMatch(s);
  if (prefix != null) {
    final tail = prefix.group(1)!;
    if (const {
      'tx', 'qq', 'wy', 'kg', 'kw', 'mg', 'sd', 'qs', 'jo', 'joox',
      'netease', 'kugou', 'kuwo', 'migu', 'apple',
    }.contains(tail)) {
      s = tail;
    }
  }
  if (s.startsWith('sd') || s.startsWith('qs') || s.startsWith('qishui')) {
    return 'sd';
  }
  if (s == 'qq' || s == 'qqmusic') return 'tx';
  if (s == 'netease') return 'wy';
  if (s == 'kugou') return 'kg';
  if (s == 'kuwo') return 'kw';
  if (s == 'migu') return 'mg';
  if (s == 'jo' || s == 'joox' || s == 'gdjoox') return 'joox';
  if (s == 'gdapple' || s == 'am' || s == 'applemusic') return 'apple';
  return s;
}

/// 平台在音质表里的默认档位（按表内顺序，已是高 → 低）。
List<String> baseQualityKeysOf(String platform) {
  for (final spec in kPlatformQualities) {
    if (spec.id == platform) {
      return spec.options.map((e) => e.key).toList();
    }
  }
  return const <String>[];
}

/// 各平台官方音质叫法（音质面板 / 下载页 / 播放页胶囊统一用它）。
///
/// 以前这四份数据分散在 quality_sheet / download_page / play_settings 里，
/// 同一个 320k 在网易云叫「极高」、在 QQ 叫「高品质」、在酷狗叫「高品」，
/// 串档后用户看到的就是「识别不对」。现在只有这一份，且**包含脚本可能
/// 声明的新档位**（hires / flac24bit / atmos_plus），LX 音源自动读取时
/// 不会因为查不到名字而退化成「HI_RES」这种英文 key。
const Map<String, Map<String, String>> kOfficialQualityLabels = {
  'wy': {
    'master': '超清母带 · Master',
    'surround': '沉浸环绕声 · Surround',
    'spatial': '高清臻音 · Spatial',
    'hires': 'Hi-Res 无损',
    'flac24bit': 'Hi-Res 24bit · Lossless',
    'flac': '无损 · Lossless',
    'wav': 'WAV 无损 · Lossless',
    'atmos': '超清全景声 · Spatial',
    'atmos_plus': '全景声 2.0 · Spatial',
    '320k': '超高 · Exhigh',
    '192k': '较高 · 192k',
    '128k': '标准',
  },
  // QQ 六档：DTS:X空间音频 / 臻品母带 / Master母带 / 无损品质 / 高品质 / 标准品质。
  'tx': {
    'dts': 'DTS:X空间音频',
    'master': '臻品母带',
    'hires': 'Master 母带',
    'atmos': '臻品全景声',
    'atmos_plus': '臻品全景声',
    'flac24bit': 'Hi-Res 24bit',
    'flac': '无损音质',
    'wav': 'WAV 无损',
    '320k': '高品质',
    '192k': '较高',
    '128k': '标准音质',
  },
  // 聚合源 V8 里 QQ 的 source id 是 'qq'，档位与 tx 同一套。
  'qq': {
    'dts': 'DTS:X空间音频',
    'master': '臻品母带',
    'hires': 'Master 母带',
    'atmos': '臻品全景声',
    'atmos_plus': '臻品全景声',
    'flac24bit': 'Hi-Res 24bit',
    'flac': '无损音质',
    'wav': 'WAV 无损',
    '320k': '高品质',
    '192k': '较高',
    '128k': '标准音质',
  },
  // 酷狗四档：Master母带 / 无损 / 高品质 / 标准。
  'kg': {
    'hires': 'Master 母带',
    'master': 'Master 母带',
    'atmos': '蝰蛇全景声',
    'atmos_plus': '蝰蛇全景声',
    'flac24bit': 'Hi-Res 24bit',
    'flac': '无损',
    'wav': 'WAV 无损',
    '320k': '高品质',
    '192k': '较高',
    '128k': '标准',
  },
  'bd': {
    'master': '至臻母带 · Master',
    'atmos': '至臻全景声 · Atmos',
    'atmos_plus': '至臻全景声 · 2.0',
    'hires': '至臻音质 · 2.0',
    'flac24bit': 'Hi-Res 24bit · Lossless',
    'flac': '无损 · Lossless',
    'wav': 'WAV 无损 · Lossless',
    '320k': '超高 · Exhigh',
    '192k': '较高 · 192k',
    '128k': '标准',
  },
  // 汽水：官方音质页那五档 + 聚合脚本（CIT / 墨澜）真能取到的 192k。
  // 以前只给五档，脚本声明的 192k 落到通用名「较高」，看着像别的平台。
  'sd': {
    'atmos': '超清全景声',
    'hires': '录音室音质',
    'flac': '无损',
    '320k': '超高',
    '192k': '较高 · 192k',
    '128k': '标准',
  },
  'kw': {
    '128k': '标准',
    '192k': '较高',
    '320k': '高品',
    'flac24bit': 'Hi-Res 24bit',
    'hires': 'Hi-Res 24bit',
    'flac': '无损',
    'wav': 'WAV 无损',
  },
  'mg': {
    '128k': '标准',
    '192k': '较高',
    '320k': '高品',
    'flac24bit': 'Hi-Res 24bit',
    'hires': 'Hi-Res 24bit',
    'flac': '无损',
    'wav': 'WAV 无损',
  },
  // JOOX（QQ 音乐海外版）：官方档位是 母带无损 / Hi-Res 无损 / 无损 FLAC
  // / 高品质 320k / 较高 192k / 标准 128k。
  'joox': {
    'master': '母带无损 · Master',
    'hires': 'Hi-Res 无损',
    'flac24bit': 'Hi-Res 24bit · Lossless',
    'flac': '无损 · FLAC',
    'wav': 'WAV 无损',
    'atmos': '全景声 · Atmos',
    '320k': '高品质 · 320k',
    '192k': '较高 · 192k',
    '128k': '标准 · 128k',
  },
  // JOOX 在部分脚本里写作 'jo'。
  'jo': {
    'master': '母带无损 · Master',
    'hires': 'Hi-Res 无损',
    'flac24bit': 'Hi-Res 24bit · Lossless',
    'flac': '无损 · FLAC',
    '320k': '高品质 · 320k',
    '192k': '较高 · 192k',
    '128k': '标准 · 128k',
  },
};

/// 某平台某个档位的官方叫法（无平台上下文时退回通用名）。
String officialQualityName(String platform, String quality) {
  final q = normalizeQualityKey(quality);
  final direct = kOfficialQualityLabels[platform]?[q];
  if (direct != null && direct.trim().isNotEmpty) return direct;
  return qualityLabelOf(q);
}

String formatAudioSize(num bytes) {
  final b = bytes.toDouble();
  if (b <= 0) return '';
  if (b >= 1024 * 1024 * 1024) {
    return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)}GB';
  }
  if (b >= 1024 * 1024) {
    return '${(b / (1024 * 1024)).toStringAsFixed(1)}MB';
  }
  if (b >= 1024) return '${(b / 1024).toStringAsFixed(0)}KB';
  return '${b.toInt()}B';
}

/// 从曲目里取「各音质档位 → 文件大小」。
///
/// 汽水（Baka 插件）的 `qualities` 直接带 `size`（就是 CDN 上那条流的字节数，
/// 解密后的无损文件大小与它一致）；其他源没有这个字段就返回空表。
Map<String, int> qualitySizesOf(Map? extra) {
  final out = <String, int>{};
  if (extra == null) return out;
  final qs = extra['qualities'];
  if (qs is! Map) return out;
  qs.forEach((k, v) {
    if (v is! Map) return;
    final raw = v['size'] ?? v['Size'] ?? v['file_size'] ?? v['FileSize'];
    final n = raw is num ? raw.toInt() : int.tryParse('$raw') ?? 0;
    if (n > 0) out['$k'] = n;
  });
  return out;
}
