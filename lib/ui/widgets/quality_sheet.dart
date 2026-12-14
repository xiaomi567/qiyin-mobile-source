import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_config.dart';
import '../../core/cover_palette.dart';
import '../../models/music_track.dart';
import '../../models/platform_quality.dart';
import '../../models/quality_catalog.dart';
import '../../plugins/music_plugin.dart';
import '../../plugins/plugin_manager.dart';
import '../../services/actual_quality_store.dart';
import '../../services/download_service.dart';
import '../../services/guazi_api.dart';
import '../../services/license_service.dart';
import '../../services/huawei_api.dart';
import '../../services/player_service.dart';
import '../../services/settings_store.dart';
import 'platform_icon.dart';
import 'premium_gate.dart';

/// 通用档位名：直接复用 [kQualityNameMap]，全 App 只有一份口径。
const Map<String, String> kQualityLabels = kQualityNameMap;

/// 官方规格文案（码率 / 位深），下载面板副标题用。
String qualitySpecLabel(String quality) {
  switch (quality) {
    case '64k':
      return '64kbps MP3';
    case '128k':
      return '128kbps MP3';
    case '192k':
      return '192kbps MP3';
    case '320k':
      return '320kbps MP3';
    case 'flac':
      return 'FLAC 16bit / 44.1kHz';
    case 'flac24bit':
    case 'hires':
      return 'FLAC 24bit / 96kHz';
    case 'master':
      return '母带 24bit / 192kHz';
    case 'atmos':
    case 'atmos_plus':
      return '杜比全景声';
    default:
      return '无损 / 高解析';
  }
}

String qualityLabel(String quality) =>
    kQualityLabels[quality] ?? quality.toUpperCase();

/// 汽水官方五档标题：播放页「切换音质」与下载页共用同一套名称与顺序，
/// 与汽水音质页一致（超清全景声 / 录音室音质 / 无损 / 超高 / 标准）。
String qishuiQualityTitle(String quality) {
  switch (quality) {
    case 'atmos':
      return '超清全景声';
    case 'hires':
      return '录音室音质';
    case 'flac':
      return '无损';
    case '320k':
      return '超高';
    case '128k':
      return '标准';
    default:
      return qualityLabel(quality);
  }
}

/// 汽水官方档位英文名（对应音质页「超清全景声 · Spatial」）。
String qishuiQualityEn(String quality) => switch (quality) {
  'atmos' => 'Spatial',
  'hires' => 'Studio',
  'flac' => 'Lossless',
  '320k' => 'Exhigh',
  '128k' => 'Standard',
  _ => quality.toUpperCase(),
};

/// 兼容旧调用点。
String qishuiCarQualityTitle(String quality) => qishuiQualityTitle(quality);

/// 插件/接口常见的「同一档位不同写法」。
///
/// 插件声明的是 flac / 320k，实际取流回包却常写成 lossless / highest /
/// hi_res；以前直接按原串查标签表必然落空，播放页就露出「LOSSLESS」这种
/// 英文 key，看着像没识别。这里统一收敛到插件声明的那一套 key 再查。
const Map<String, List<String>> _qualityAliases = {
  'lossless': ['flac', 'lossless'],
  'flac24bit': ['flac24bit', 'hires', 'flac'],
  'hires': ['hires', 'hi_res', 'flac24bit'],
  'hi_res': ['hires', 'hi_res', 'flac24bit'],
  'highest': ['320k', 'highest', 'exhigh'],
  'exhigh': ['320k', 'exhigh'],
  'high': ['320k', 'high'],
  'higher': ['192k', 'higher'],
  'medium': ['128k', 'medium'],
  'standard': ['128k', 'standard', 'normal'],
  'normal': ['128k', 'normal'],
  'studio': ['hires', 'studio'],
  'spatial': ['atmos', 'spatial'],
  'surround': ['atmos', 'surround'],
  'atmos': ['atmos', 'spatial', 'surround'],
  'master': ['master'],
};

List<String> _qualityKeysOf(String quality) {
  final q = quality.trim();
  final out = <String>[q];
  final alias = _qualityAliases[q.toLowerCase()];
  if (alias != null) {
    for (final a in alias) {
      if (!out.contains(a)) out.add(a);
    }
  }
  return out;
}

/// 在某个音源声明的标签表里查这一档的中文名（带别名收敛）。
String _labelOfSource(PluginSource item, String quality) {
  for (final key in _qualityKeysOf(quality)) {
    final label = item.qualityLabels[key];
    if (label != null && label.trim().isNotEmpty) return label;
  }
  return quality;
}

/// 优先使用音源自己声明的中文标签（例如汽水的「极高」「空间音频」）。
/// 播放页音质胶囊的识别结果缓存。
/// 胶囊在 build 里每帧都会算一遍（遍历已导入插件 / 查官方档位表），
/// 缓存后重建时直接命中；key 带上「实测档位 + 插件数量」，取流回写实际
/// 档位、或用户增删音源后会自动失效，不会显示过期名字。
final Map<String, String> _qualityLabelCache = <String, String>{};

String qualityLabelFor(
  BuildContext context,
  MusicTrack track,
  String quality, {
  String? source,
}) {
  final manager = context.read<PluginManager>();
  final realQ = ActualQualityStore.instance.get(track.uid) ?? '';
  final key =
      '${track.uid}|$quality|$realQ|${source ?? ''}|'
      '${manager.pluginRevision}';
  final hit = _qualityLabelCache[key];
  if (hit != null) return hit;
  final label = _qualityLabelForUncached(
    context,
    track,
    quality,
    source: source,
  );
  if (_qualityLabelCache.length > 200) _qualityLabelCache.clear();
  _qualityLabelCache[key] = label;
  return label;
}

String _qualityLabelForUncached(
  BuildContext context,
  MusicTrack track,
  String quality, {
  String? source,
}) {
  // 换源播放时音质名要跟随实际取流平台（例如原本酷狗的歌
  // 用备用汽水接口取流，这里应显示汽水的「高品/无损」而不是酷狗档位）。
  final src = (source == null || source.isEmpty) ? track.source : source;
  // Apple Music 只有一个真实档位：官方下发的 256k AAC。
  // 以前这里走通用分支：插件没就绪时 pluginForSource 落空，就把用户设的
  // 偏好（无损 / Hi-Res / 母带）直接印上去，看着就是「苹果歌显示母带」。
  if (src == 'apple' || src.split(':').first == 'apple') {
    return 'AAC 256k';
  }
  // 实际下发过的档位优先：服务端可能因为会员/曲目规格把 hires 降成 320k，
  // 这时还按用户偏好印「录音室音质」就是假报。
  // 记忆是同步读内存（<1μs），播放页首帧就能显示真值，不用等取流往返。
  // 【汽水例外】用户明确要求汽水音质页面固定：选了无损 / 录音室就一直显示
  // 该档，不再因为某次取流临时降级就跳成「标准」。汽水取流已改走 best=1
  // 整首兜底（sodaBest），不会再把标准音质当无损返回，显示固定更安全。
  final realQ = ActualQualityStore.instance.get(track.uid);
  if (realQ != null &&
      realQ.isNotEmpty &&
      realQ != quality &&
      _baseSource(src) != 'sd') {
    // 递归一次即可：第二次 realQ == quality，不会继续递归。
    return qualityLabelFor(context, track, realQ, source: source);
  }
  // 第三方插件（外部汽水 / 网易云 / QQ / 酷狗脚本）一律用它自己声明的
  // 档位名，绝不套用栖音或官方平台的叫法 —— 它们的档位根本不是同一套，
  // 硬套就是「乱识别」。
  final manager0 = context.read<PluginManager>();
  // 外部导入插件优先：歌单里的 source 常和插件声明的 id 对不上，
  // 只按 source 匹配会落空 → 档位名变成通用 Hi-Res/无损，看着就是"没识别"。
  final extOwner = manager0.externalOwnerForPanel(track);
  final owner = extOwner ?? manager0.ownerOfSource(src);
  final own = extOwner == null && manager0.isOwnTrack(track);
  if (!own) {
    if (owner != null) {
      final base = src.contains(':') ? src.split(':').last : src;
      for (final item in owner.sources) {
        final tail = item.id.contains(':') ? item.id.split(':').last : item.id;
        if (item.id == src || item.id == base || tail == base) {
          final label = _labelOfSource(item, quality);
          if (label != quality) return label;
        }
      }
      // 歌单里存的是插件主 id / 老 id，和 sources 对不上时：单音源插件
      // 直接按它自己声明的档位显示，别退化成通用的 Hi-Res / 无损。
      if (owner.sources.length == 1) {
        final label = _labelOfSource(owner.sources.first, quality);
        if (label != quality) return label;
      }
    }
    // 外部插件没给中文名：按它所属平台的官方口径显示（酷狗蝰蛇 /
    // QQ 臻品 / 网易云母带 / JOOX 母带无损）。QualityCatalog 已把
    // 「脚本声明名 → 平台官方名 → 通用名」串成一条链，这里直接用。
    final auto = QualityCatalog.instance.labelOf(_baseSource(src), quality);
    if (auto != quality) return auto;
    return qualityLabel(quality);
  }
  // 汽水（内置 sd / qs / 车机）：五档名称与播放页、下载页完全统一。
  final qbase = src.contains(':') ? src.split(':').last : src;
  if (qbase == 'sd' ||
      qbase.startsWith('sd') ||
      qbase == 'qs' ||
      qbase.startsWith('qs') ||
      qbase == 'qishui_car') {
    if (const ['atmos', 'hires', 'flac', '320k', '128k'].contains(quality)) {
      return qishuiQualityTitle(quality);
    }
  }
  // 华为音乐：未登录只下发 AQ 标准流，档位按取流时**实测识别**到的显示，
  // 不把「标准 128k」硬说成 320k / 无损。
  if (src == 'hw') {
    final detected = HuaweiApi.instance.detectedQuality(track.id);
    if (detected != null && detected.isNotEmpty) {
      return HuaweiApi.qualityLabel(detected);
    }
  }
  // 平台官方叫法优先：插件自己声明的标签各平台写法不一，
  // 直接按官方口径显示才对得上 App 里的档位。
  final official = kOfficialQualityLabels[_baseSource(src)]?[quality];
  if (official != null) return official;
  final manager = context.read<PluginManager>();
  final plugin =
      manager.pluginForSource(src) ?? manager.pluginForSourceLoose(src);
  if (plugin != null) {
    final base = src.contains(':') ? src.split(':').last : src;
    for (final item in plugin.sources) {
      final tail = item.id.contains(':') ? item.id.split(':').last : item.id;
      if (item.id == src || item.id == base || tail == base) {
        final label = _labelOfSource(item, quality);
        if (label != quality) return label;
      }
    }
    if (plugin.sources.length == 1) {
      final label = _labelOfSource(plugin.sources.first, quality);
      if (label != quality) return label;
    }
  }
  return qualityLabel(quality);
}

/// 对外暴露的 source 归一：页面（音源检测 / 下载）判断平台时用它，
/// 保证与音质面板、播放页胶囊用的是同一套归一规则。
String qualityBaseSource(String source) => _baseSource(source);

/// 某个音源在某个档位上的**统一显示名**：
/// 平台官方叫法优先，其次通用档位名。
///
/// 音源检测页、下载页、播放页胶囊、音质面板都走这一个函数，
/// 避免同一个 key 在不同页面显示成三个名字。
String qualityNameForPlatform(String source, String quality) {
  final label = kOfficialQualityLabels[_baseSource(source)]?[quality];
  if (label != null && label.trim().isNotEmpty) return label;
  return qualityLabel(quality);
}

/// 把 `tx:xxx` / `lx2:wy` / `gdjoox` 这类来源收敛到平台 key。
///
/// 导入脚本会给音源 id 加前缀（`lx2_tx` / `mf_qq`），LX 的 JOOX 源叫 `jo`，
/// 内置 JOOX 叫 `gdjoox`；统一走 [normalizeQualityPlatform]，
/// 音质面板、下载页、播放设置、取流链路用的是同一套归一规则。
String _baseSource(String source) => normalizeQualityPlatform(source);

/// 音质选项图标字：母带=金色圆盘 / Hi-Res=H / 无损=SQ / 高品=HQ / 标准=标
String qualityGlyph(String quality) {
  switch (quality) {
    case 'hires':
      return 'H';
    case 'flac24bit':
      return '24B';
    case 'master':
      return ''; // 金色母带圆盘图标（自绘）
    case 'flac':
      return 'SQ';
    case '320k':
    case '192k':
    case 'jyeffect':
      return 'HQ';
    case '128k':
    case '64k':
      return '标';
    case 'atmos':
    case 'atmos_plus':
    case 'sky':
    case 'surround':
    case 'spatial':
      return '空';
    case 'dolby':
      return '杜';
    default:
      return '音';
  }
}

/// 图标颜色：Hi-Res / SQ 粉色，母带金色，其余灰白
Color qualityGlyphColor(String quality) {
  switch (quality) {
    case 'master':
      return const Color(0xFFE2B25E);
    case 'hires':
    case 'flac':
    case 'flac24bit':
      return const Color(0xFFD9737F);
    default:
      return const Color(0xFF8A8A96);
  }
}

/// 各档位码率（kbps）。下载页与音质面板共用这一份表：
/// 两处算出来的字节数完全一致，不会再出现「面板 19.8MB、下载页 24.1MB」。
int qualityKbps(String quality) => switch (quality) {
  '64k' => 64,
  '128k' => 128,
  '192k' => 192,
  '256k' => 256,
  '320k' => 320,
  'flac' => 990,
  // 24bit / 96kHz FLAC 实际码率约 2300kbps，以前落进 default（320k），
  // 面板上「Hi-Res 24bit」只有 11MB，跟档位说明完全对不上。
  'flac24bit' => 2300,
  'hires' => 2300,
  'wav' => 2116,
  'master' => 5100,
  'surround' => 2450,
  'spatial' => 3050,
  'dolby' => 1200,
  'atmos' || 'atmos_plus' || 'sky' => 2500,
  _ => 320,
};

/// 洛希口径的平台各档码率（下载面板块级估算与音质面板共用）。
const Map<String, Map<String, int>> kTierBitrate = {
  'wy': {
    'master': 5100,
    'surround': 2450,
    'spatial': 3050,
    'flac': 990,
    '320k': 320,
    '128k': 128,
  },
  'qq': {
    'master': 5850,
    'atmos': 2500,
    'hires': 970,
    'flac': 984,
    '320k': 320,
    '128k': 128,
  },
  // 归一后 QQ 的 key 是 tx，同一套码率。
  'tx': {
    'master': 5850,
    'atmos': 2500,
    'hires': 970,
    'flac': 984,
    '320k': 320,
    '192k': 192,
    '128k': 128,
  },
  'kg': {'master': 3750, 'atmos': 2230, 'flac': 984, '320k': 320, '128k': 128},
  // Apple Music（CIT）：实测三档的码率与通用表差得很远 —— 无损是 FLAC
  // 约 1754kbps，320K / 128K 下发的是 AAC（约 260 / 69kbps，比同码率 mp3
  // 小得多）。不单列的话无损会被算成 30MB、320K 算成 10MB，
  // 面板上就会出现「无损比 320K 还小」的倒挂。
  'apple': {'flac': 1754, '320k': 260, '128k': 69},
  'joox': {
    'master': 5100,
    'hires': 2300,
    'flac': 990,
    'atmos': 2500,
    '320k': 320,
    '192k': 192,
    '128k': 128,
  },
};

/// 按码率 × 时长算这一档的字节数（下载页 / 音质面板同一公式）。
int estimatedQualityBytes(String source, String quality, int seconds) {
  final base = _baseSource(source);
  final tail = source.contains(':') ? source.split(':').last : source;
  final key = kTierBitrate.containsKey(base)
      ? base
      : (kTierBitrate.containsKey(tail) ? tail : base);
  final kbps = kTierBitrate[key]?[quality] ?? qualityKbps(quality);
  final sec = seconds > 20 ? seconds : 240;
  return (kbps * 1000 / 8 * sec).round();
}

/// 插件在曲目 extra 里带的真实字节（`qualities[q].size` / `sizes[q]`）。
int? _extraBytes(MusicTrack track, String quality) {
  final qs = track.extra['qualities'];
  if (qs is Map) {
    final entry = qs[quality];
    final size = entry is Map ? entry['size'] : null;
    if (size is num && size > 0) return size.toInt();
  }
  final flat = track.extra['sizes'];
  if (flat is Map) {
    final v = flat[quality];
    if (v is num && v > 0) return v.toInt();
  }
  return null;
}

/// 字节 → 「19.8 MB」；下载页与音质面板统一一位小数、同一写法。
String formatQualitySize(int bytes) =>
    '${(bytes / 1048576).toStringAsFixed(1)} MB';

/// 封面主色 → 面板强调色。
///
/// 封面偏白 / 灰时直接用会让白底面板「看不出颜色」，这里把过亮的色压深、
/// 几乎无彩度的退回传入色，保证选中块与无损徽标始终看得清。
Color _readableAccent(Color c, Color fallback) {
  final hsl = HSLColor.fromColor(c);
  if (hsl.saturation < 0.08) return fallback;
  if (hsl.lightness > 0.66) {
    return hsl
        .withLightness(0.54)
        .withSaturation(math.max(hsl.saturation, 0.45))
        .toColor();
  }
  if (hsl.lightness < 0.18) {
    return hsl.withLightness(0.34).toColor();
  }
  return c;
}

/// 预计文件大小（按音质码率 × 歌曲时长估算）。
String qualitySizeLabel(String quality, Duration? duration) {
  final seconds = (duration != null && duration.inSeconds > 20)
      ? duration.inSeconds
      : 240;
  final mb = qualityKbps(quality) * seconds / 8 / 1024;
  if (mb >= 1) return '约 ${mb.toStringAsFixed(0)} MB/首';
  return '约 ${(mb * 1024).toStringAsFixed(0)} KB/首';
}

/// 音质说明（简短，不涉及会员标识）。
String qualityDesc(String quality) {
  switch (quality) {
    case '64k':
      return '极省流量，适合弱网';
    case '128k':
      return '128kbps · 标准音质，省流量';
    case '192k':
      return '192kbps · 较高音质，均衡之选';
    case '256k':
      return '256kbps AAC · 高品质';
    case '320k':
      return '320kbps · 高品质，接近 CD';
    case 'wav':
      return '24bit/44.1kHz PCM · 2116kbps';
    case 'flac':
      return '16bit/44.1kHz · 无损，保留细节';
    case 'flac24bit':
      return '24bit/96kHz · 高解析无损';
    case 'hires':
      return '24bit/96kHz · 录音室 / 高解析无损';
    case 'master':
      return '192kHz/24bit · 母带级';
    case 'surround':
      return '沉浸环绕声 · Surround';
    case 'spatial':
      return '高清臻音 · Spatial';
    case 'dolby':
      return '杜比全景声 · 空间感强';
    case 'atmos':
      return '空间音频，环绕听感';
    case 'atmos_plus':
      return '空间音频 2.0，环绕听感';
    case 'sky':
      return '空间音频，环绕听感';
    case 'jyeffect':
      return '臻音，平台增强音效';
    default:
      return '平台默认音质';
  }
}

/// 平台枚举 → 官方中文名（面板右上角只显示平台，不再显示插件名）。
const Map<MusicPlatform, String> _platformTitles = {
  MusicPlatform.netease: '网易云音乐',
  MusicPlatform.qq: 'QQ音乐',
  MusicPlatform.kugou: '酷狗音乐',
  MusicPlatform.kuwo: '酷我音乐',
  MusicPlatform.migu: '咪咕音乐',
  MusicPlatform.soda: '汽水音乐',
  MusicPlatform.bodian: '波点音乐',
  MusicPlatform.bilibili: '哔哩哔哩',
  MusicPlatform.huawei: '华为音乐',
  MusicPlatform.apple: 'Apple Music',
  MusicPlatform.joox: 'JOOX',
};

/// 这首歌当前走的是哪个平台（面板标题 / 品牌图标用）。
MusicPlatform _platformOf(
  MusicTrack track,
  String src,
  PluginSource? declared,
  MusicPlugin? plugin,
) {
  // 先按**这首歌自己的 source** 识别平台：聚合脚本（CIT / 米饭 / 墨澜）
  // 一个插件同时声明 QQ / 网易云 / 酷狗 / 汽水，插件名里往往写着「汽水」，
  // 以前把它当提示优先匹配，于是播放 QQ 歌时面板标题、档位全变成汽水。
  final own = detectPlatform(<String?>[src, track.source]);
  if (own != MusicPlatform.unknown) return own;
  // source 自己说不出平台（自定义 id）时，才回退到脚本声明的源名 / 插件名。
  return detectPlatform(<String?>[declared?.name, plugin?.displayName]);
}

/// 面板右上角的平台名：**只显示平台**（汽水音乐 / 网易云音乐 / 酷狗音乐…），
/// 插件名不再出现在标题里 —— 同一个平台换插件后标题不该跳成「米饭音源」。
String _platformTitle(
  MusicPlatform platform,
  String src,
  PluginSource? declared,
) {
  final fixed = _platformTitles[platform];
  if (fixed != null) return fixed;
  final official = AppConfig.sourceName(_baseSource(src));
  if (official.isNotEmpty && official != _baseSource(src)) return official;
  final dn = declared?.name.trim() ?? '';
  if (dn.isNotEmpty) return dn;
  final full = AppConfig.sourceName(src);
  if (full.isNotEmpty && full != src) return full;
  return '当前音源';
}

/// 面板识别结果缓存：同一首歌反复打开音质面板 / 播放页读档位时零等待。
/// key 带「音源集合版本号」，装 / 卸 / 启 / 停插件后自动换一批缓存，
/// 不会继续沿用已停用插件的档位。
final Map<String, MusicPlugin?> _panelOwnerCache = {};

/// 音质选择面板（播放页 / 歌词页共用）：浅白背景 + 图标列表。
Future<void> showQualitySheet(
  BuildContext context,
  MusicTrack track, {
  Color accent = const Color(0xFFFF3B30),
}) async {
  final manager = context.read<PluginManager>();
  final player = context.read<PlayerService>();
  final settings = context.read<SettingsStore>();
  // 平台识别以「这首歌本身归属的平台」为准。
  // 【汽水歌单识别修复】汽水歌单里的曲目 source 是 qishui_car / sd，
  // 取不到流被兜底换源到网易云后 effectiveSource 会变成 wy —— 以前直接
  // 用 effectiveSource 识别，于是「汽水歌的音质页却显示成网易云」。
  // 汽水曲目一律锁回曲目自身 source，保证音质页 Always 汽水。
  // 非汽水歌维持原逻辑：换源到汽水播放时跟随实际取流平台显示汽水档位。
  // 【汽水音质页识别·最终修复】只要这首歌本身带任何汽水特征（source 含
  // qishui / 汽水 / sd / qs），就判定为汽水曲，src 直接归一为 'sd'。
  // 这样平台标题、品牌图标、档位表三处全部锁定汽水官方三档，绝不被
  // 取流失败换源后的 effectiveSource（wy / kg）带偏成网易云 / 酷狗音质页。
  // 换源只影响「实际从哪个平台取到流」，不改变「这首歌属于汽水歌单」这一事实。
  final rawSrc = track.source;
  final rawLow = rawSrc.toLowerCase();
  final looksQishui = rawLow.contains('qishui') ||
      rawSrc.contains('汽水') ||
      // 汽水歌单曲目打的永久标记：source 被写成 custom0/wy/kg 时也能认出汽水。
      track.extra['qishui'] == true ||
      DownloadService.isQishuiSource(rawSrc) ||
      manager.isSodaTrack(track) ||
      detectPlatform(<String?>[rawSrc]) == MusicPlatform.soda;
  final trackIsSoda = looksQishui;
  // 汽水曲归一到内置源 id 'sd'：让后续 _platformOf / isQishui / 档位表
  // 三处判定全部命中汽水，不再依赖 detectPlatform 的二次解析。
  final src = looksQishui
      ? 'sd'
      : ((player.current != null && player.current!.uid == track.uid)
          ? player.effectiveSource
          : rawSrc);
  // 识别提速（v1.46.64）：
  //   1. 先做**纯同步**归属解析（externalOwnerForPanel 是内存查表），
  //      命中就直接出面板 —— 绝大多数情况 0ms，不再先等 160ms。
  //   2. 只有真的找不到归属时才等一次，且只在「这首歌还没等过」时等。
  //   3. 缓存按音源集合版本号失效：停用旧插件、启用新插件后立刻重算。
  final cacheKey = '${track.uid}|${manager.pluginRevision}|$src';
  MusicPlugin? ext;
  if (_panelOwnerCache.containsKey(cacheKey)) {
    ext = _panelOwnerCache[cacheKey];
  } else {
    ext = manager.externalOwnerForPanel(track);
    if (ext == null) {
      // 歌单冷启动点进来时外部插件可能还没加载完（sources 为空 → 匹配落空）。
      // 只等一轮 140ms；脚本更慢就让面板先出来，档位随后自然对齐。
      ext = await manager.awaitExternalOwner(
        track,
        // 【识别提速】插件就绪已同步建索引，这里只等极短一轮兜底。
        timeout: const Duration(milliseconds: 90),
      );
      if (!context.mounted) return;
    }
    // 只缓存「认到了」的结果：负结果缓存会让刚启用的插件一直识别不到，
    // 表现就是用户说的「换了插件要重启 App 才生效」。
    if (ext != null) {
      if (_panelOwnerCache.length > 160) _panelOwnerCache.clear();
      _panelOwnerCache[cacheKey] = ext;
    }
  }
  // 旧插件已停用时不能继续拿它当归属，否则面板永远停在旧档位。
  var plugin = ext ?? manager.ownerOfSource(src);
  if (plugin != null && !manager.isEnabled(plugin)) plugin = null;
  // 脚本没加载完时 sources 是空的，档位会退回通用那套（看着像"没识别"）。
  // 本地 LX 脚本起沙箱实测 120~250ms；这里只等 120ms，且命中缓存不再等。
  if (plugin != null && plugin.status != PluginStatus.ready) {
    try {
      await plugin.initialize().timeout(const Duration(milliseconds: 90));
    } catch (_) {}
    if (!context.mounted) return;
  }

  PluginSource? declared;
  if (plugin != null) {
    for (final item in plugin.sources) {
      // 末段同名也算：歌单里的 source 可能带前缀（lx2:qs5），
      // 聚合脚本（米饭音源）的 id 则是 `custom1:kg`，两边都要对上。
      final tail = item.id.contains(':') ? item.id.split(':').last : item.id;
      final want = src.contains(':') ? src.split(':').last : src;
      if (item.id == src || item.id == want || tail == want) declared = item;
    }
    // 以前 id 对不上就无条件拿插件的第一个 source 顶上，结果「凡是 sd 的歌
    // 都套成某个汽水脚本的档位」——这就是假识别。现在只有这首歌确实
    // 归属该插件（resolvedOwnerOf 命中）时才允许用它的档位；
    // 否则宁可显示「未识别」，也不编一个插件名和一套档位出来。
    final trusted = ext != null && manager.resolvedOwnerOf(track) == ext;
    if (declared == null && trusted && plugin.sources.isNotEmpty) {
      declared = plugin.sources.first;
    }
  }
  final base = src.contains(':') ? src.split(':').last : src;
  // 换插件适配：精确 / 末段 id 都匹配不上时，按「平台」再找一次当前启用的
  // 外部插件 —— 停用旧脚本、启用新脚本后，歌单里存的 source id 通常已经
  // 对不上，靠这一步播放页才能切到新插件的音质面板。
  MusicPlugin? panelOwner = ext ?? plugin;
  // 换插件后立刻适配：即使旧插件还挂着归属，只要它已被停用，
  // 就直接按平台找当前启用的插件，不再等下一次冷启动。
  if (panelOwner != null && !manager.isEnabled(panelOwner)) {
    panelOwner = null;
    declared = null;
  }
  if (declared == null && base.isNotEmpty) {
    var alt = manager.enabledExternalForPlatform(base);
    // 新启用的脚本还没解析出 sources 时同步查表会落空：把它初始化一次再查。
    alt ??= await manager.enabledExternalForPlatformAsync(base);
    if (!context.mounted) return;
    final owner = alt;
    if (owner != null && owner != panelOwner) {
      // 新插件可能刚启用还没加载完：等它一次（最多 420ms），
      // 拿到 sources 后再把档位换成新插件的；比让用户重启 App 快得多。
      if (owner.status != PluginStatus.ready) {
        try {
          await owner.initialize().timeout(const Duration(milliseconds: 220));
        } catch (_) {}
        if (!context.mounted) return;
      }
      if (owner.sources.isNotEmpty) {
        panelOwner = owner;
        declared = owner.sources.firstWhere(
          (s) => (s.id.contains(':') ? s.id.split(':').last : s.id) == base,
          orElse: () => owner.sources.first,
        );
      }
    }
  }
  // 汽水（内置 sd / qs / 车机）：按用户要求去掉「超清全景声」「录音室音质」，
  // 播放通道与下载通道共用官方三档：无损 / 超高 / 标准。
  const qishuiQualities = <String>['flac', '320k', '128k'];
  // 汽水（栖音自营 or 外部 MusicFree 的 qishui.js）统一走官方三档：
  // 无损 / 超高 / 标准，与汽水音质页一致。
  // 用户要求外部汽水播放页也长这样（FLAC / 320K / 128K
  // 胶囊徽标 + 蓝色选中勾），所以不再维护两套面板。
  // 汽水判定必须落到「这首歌的 source 是汽水」上：只看插件名的话，
  // 聚合脚本（同时声明 tx/wy/kg/sd）的 QQ 歌也会被套成汽水档位。
  final isExtQishui =
      panelOwner != null &&
      (base == 'sd' ||
          base == 'qs' ||
          manager.isSodaTrack(track) ||
          (ext == null && manager.isOwnQishuiSource(src))) &&
      (panelOwner.displayName.contains('汽水') ||
          panelOwner.displayName.toLowerCase().contains('qishui'));
  // 脚本声明里带 192k 的汽水源（CIT / 墨澜 qs）：**取流仍支持第六档**，
  // 但播放页音质面板固定回官方五档（Atmos / 24Bit / FLAC / 320K / 128K），
  // 与汽水音质页一致 —— 用户要求面板就长这样，192K 不再单列一行。
  final isQishui =
      trackIsSoda ||
      isExtQishui ||
      base == 'sd' ||
      manager.isSodaTrack(track) ||
      (ext == null &&
          (manager.isOwnQishuiTrack(track) ||
              manager.isOwnQishuiSource(src)));
  // 档位来源（v1.46.66）：
  //   1. 汽水固定官方五档；
  //   2. 当前音源自己声明的 qualitys（LX 脚本的自动读取，酷狗 / QQ /
  //      网易云 / JOOX 各按脚本给的那一套）；
  //   3. 已启用脚本为这个平台声明的并集（歌单冷启动、插件未就绪也能用）；
  //   4. 内置平台表兜底。
  final platformKey = _baseSource(src);
  var qualities = isQishui
      ? qishuiQualities
      : QualityCatalog.instance.qualitiesOf(
          platformKey,
          declared: declared?.qualities ?? const <String>[],
        );
  if (qualities.isEmpty) {
    qualities = const <String>['flac', '320k', '128k'];
  }
  // 未激活会员：面板只列最低档（标准音质）——高音质是会员功能，
  // 入口整行隐藏，不再点开弹激活提示。
  if (!LicenseService.instance.premium && qualities.length > 1) {
    qualities = <String>[qualities.last];
  }

  // 体积口径统一（v1.46.64）：
  //   音质面板与下载页显示的是**同一份字节数**，不会再出现
  //   「面板 19.8MB、下载页 24.1MB」。
  //   顺序：下载页已解析的真实字节 → 官方接口（汽水 PC 派生文件 /
  //   聚合源元数据）→ 与下载页同一张码率表本地估算。
  const lxAgg = <String>{'wy', 'qq', 'tx', 'kg', 'bd', 'netease'};
  final isLxAgg = manager.isOwnTrack(track) && lxAgg.contains(base);
  final durSec = track.duration?.inSeconds ?? 0;
  final sizes = ValueNotifier<Map<String, int>?>(null);
  // 起手先把下载页已经算好的真实字节搬过来（零网络、零等待）。
  final seeded = <String, int>{};
  for (final q in qualities) {
    final known = DownloadService.instance.knownSize(track, q);
    if (known != null && known > 0) seeded[q] = known;
  }
  if (seeded.isNotEmpty) sizes.value = seeded;
  // 后台补一次官方体积，回来后同时写回 DownloadService ——
  // 先开音质面板再开下载页，两边数字也是同一份。
  if ((isQishui || isLxAgg) && track.id.isNotEmpty) {
    unawaited(() async {
      Map<String, int>? got;
      try {
        if (isQishui) {
          // 汽水：与下载页同源（PC 端派生文件的真实字节）。
          final sid =
              RegExp(r'(\d{6,})$').firstMatch(track.id.trim())?.group(1) ??
              track.id.trim();
          if (sid.isNotEmpty) {
            got = await GuaziApi.instance
                .pcSizes(sid)
                .timeout(const Duration(seconds: 4), onTimeout: () => null);
          }
        } else if (durSec <= 20) {
          // 聚合源四平台：时长已知时下载页走本地码率表（零网络），
          // 这里也一样，只有时长不明才需要一次往返。
          got = await GuaziApi.instance
              .qualitySizes(base, track.id, durationSeconds: durSec)
              .timeout(const Duration(seconds: 4), onTimeout: () => null);
        }
      } catch (_) {}
      if (got == null || got.isEmpty) return;
      DownloadService.instance.primeSizes(track, got);
      sizes.value = <String, int>{...?sizes.value, ...got};
    }());
  }
  if (!context.mounted) {
    sizes.dispose();
    return;
  }
  // QQ 音质页副标题用平台官方描述（母带级解析 · 细节更丰富 / 原声细节完整保留…），
  // 与 QQ 官方音质页截图逐档一致；其余平台仍用通用 qualityDesc。
  final officialDescs = <String, String>{
    for (final o in QualityCatalog.instance.optionsFor(platformKey))
      o.key: o.desc,
  };
  String sizeLabel(String q) {
    final known = DownloadService.instance.knownSize(track, q);
    if (known != null && known > 0) return formatQualitySize(known);
    final remote = sizes.value?[q];
    if (remote != null && remote > 0) return formatQualitySize(remote);
    // 外部插件（BakaMusic 等）把每档真实体积放在 extra.qualities 里。
    final extra = _extraBytes(track, q);
    if (extra != null && extra > 0) return formatQualitySize(extra);
    return '约 ${formatQualitySize(estimatedQualityBytes(src, q, durSec))}';
  }

  // 纯白面板：与系统浅色弹层一致（对齐汽水 / 网易云官方音质页）
  const bg = Color(0xFFFFFFFF);
  const onBg = Color(0xFF16161C);
  const hint = Color(0xFFA8A8B2);

  // 右上角只显示**平台名称**（汽水音乐 / 网易云音乐 / 酷狗音乐 / QQ音乐…），
  // 不再显示插件名；换插件后标题不会跳成「某某音源」。
  // 汽水曲标题强制锁定汽水，杜绝换源后胶囊跳成网易云 / 酷狗。
  final platform = trackIsSoda
      ? MusicPlatform.soda
      : _platformOf(track, src, declared, plugin);
  final platformName = trackIsSoda
      ? '汽水音乐'
      : _platformTitle(platform, src, declared);
  final recognized = declared != null || plugin != null;
  // 顶部信息栏对齐官方音质页：胶囊「平台名 · N档」+ 右侧「当前 X」。
  final currentQ = ActualQualityStore.instance.get(track.uid) ??
      player.effectiveQuality;
  String shortQualityName(String q) {
    final full = QualityCatalog.instance.labelOf(platformKey, q);
    return full
        .replaceAll('空间音频', '')
        .replaceAll('音质', '')
        .replaceAll('品质', '')
        .trim();
  }

  final currentShort = shortQualityName(currentQ);

  // 全平台统一：面板强调色自动跟随当前歌曲封面（与播放页背景同源，
  // 汽水 / 网易云 / 酷狗 / QQ / 酷我 / 咪咕 / Apple Music 都一样）。
  final accentN = ValueNotifier<Color>(accent);
  var accentClosed = false;
  unawaited(
    CoverPalette.of(track.cover, fallback: accent).then((c) {
      if (accentClosed) return;
      accentN.value = _readableAccent(c, accent);
    }),
  );

  final sheet = showModalBottomSheet<void>(
    context: context,
    backgroundColor: bg,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
    ),
    isScrollControlled: true,
    builder: (sheetContext) {
      return ValueListenableBuilder<Color>(
        valueListenable: accentN,
        builder: (_, ac, __) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetContext).size.height * 0.74,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 顶部小横条：告诉用户这是可下拉关闭的弹层
                Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(top: 10, bottom: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE6E6EC),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
                  child: Row(
                    children: [
                      const Text(
                        '音质',
                        style: TextStyle(
                          color: onBg,
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const Spacer(),
                      if (recognized) ...[
                        Container(
                          padding: const EdgeInsets.fromLTRB(5, 3, 10, 3),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF4F4F8),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: const Color(0xFFEDEDF3),
                              width: 0.8,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // 官方品牌图标：按平台直接取应用商店那枚
                              // （汽水 / 网易云 / QQ / 酷狗 / 酷我 / 咪咕…），
                              // 20 起步才看得清 logo 里的细节。
                              PlatformIcon(
                                platform: platform,
                                size: 20,
                                showTile: false,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '$platformName · ${qualities.length}档',
                                style: const TextStyle(
                                  color: Color(0xFF5F5F6B),
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.1,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '当前 $currentShort',
                          style: const TextStyle(
                            color: hint,
                            fontSize: 10,
                            letterSpacing: 0.1,
                          ),
                        ),
                      ] else
                        const Text(
                          '通用档位',
                          style: TextStyle(color: hint, fontSize: 11),
                        ),
                    ],
                  ),
                ),
                Flexible(
                  child: ValueListenableBuilder<Map<String, int>?>(
                    valueListenable: sizes,
                    builder: (context, sizesNow, _) => ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                      children: qualities.map((quality) {
                        // 选中态跟随「实际音质」：换到备用汽水接口后自动对齐官方档位。
                        // 实际档位有记忆（同步内存）时优先，避免用户选了 hires、
                        // 服务端只给 320k 时面板仍勾在「录音室」。
                        // 汽水例外：勾选必须跟着**用户选的那一档**走。
                        final realQ = ActualQualityStore.instance.get(
                          track.uid,
                        );
                        // 汽水漫游：默认「录音室音质」，没手动切过档时勾选跟着
                        // 这个默认档走，不会还勾在「标准」上；本次漫游里手动
                        // 切过档（player.roamQualityOverride）就按切过的那档高亮。
                        final roamDefault = track.extra['qishuiRoam'] == true
                            ? (player.roamQualityOverride ??
                                  '${track.extra['roamDefaultQuality'] ?? ''}'
                                      .trim())
                            : '';
                        final rawShownQ = isQishui
                            ? (roamDefault.isNotEmpty
                                  ? roamDefault
                                  : SettingsStore.qualityOfSource(src))
                            : (realQ ?? player.effectiveQuality);
                        // 面板只列官方五档：设置里若还留着脚本的 192k，
                        // 归到最接近的「超高 320K」高亮，避免整列都没有勾。
                        final shownQ = (isQishui && rawShownQ == '192k')
                            ? '320k'
                            : rawShownQ;
                        final selected = quality == shownQ;
                        final declaredLabel = declared?.labelOf(quality);
                        // 标题口径与播放页胶囊 / 音源检测页完全一致：
                        //   脚本自己声明的中文名 → 平台官方叫法 → 通用档位名。
                        // 走 QualityCatalog 后，脚本新声明的档位（hires /
                        // flac24bit / atmos_plus）也能直接显示正确中文名。
                        final title = isQishui
                            ? qishuiQualityTitle(quality)
                            : QualityCatalog.instance.labelOf(
                                platformKey,
                                quality,
                                scriptLabel: (declaredLabel != null &&
                                        declaredLabel != quality)
                                    ? declaredLabel
                                    : null,
                              );
                        // 副标题统一成「大小 · 规格」：大小与下载页同一份字节数。
                        // QQ 用官方描述（与音质页截图一致），其余用通用 qualityDesc。
                        final spec = (isQishui || platformKey == 'sd')
                            ? qishuiQualityEn(quality)
                            : ((platformKey == 'tx' || platformKey == 'qq') &&
                                    (officialDescs[quality] ?? '').isNotEmpty)
                                ? officialDescs[quality]!
                                : qualityDesc(quality);
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: 3,
                            horizontal: 4,
                          ),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            curve: Curves.easeOutCubic,
                            decoration: BoxDecoration(
                              // 未选中也给一层极浅底 + 细边：整列看起来是
                              // 一张张对齐的卡片，而不是散落的文字。
                              color: selected
                                  ? ac.withValues(alpha: 0.075)
                                  : const Color(0xFFFCFCFD),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: selected
                                    ? ac.withValues(alpha: 0.22)
                                    : const Color(0xFFF1F1F5),
                                width: selected ? 1.1 : 0.9,
                              ),
                            ),
                            child: Material(
                              color: Colors.transparent,
                              borderRadius: BorderRadius.circular(18),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(18),
                                onTap: () async {
                                  // 会员功能：未激活只放行最低档（标准音质），
                                  // 其余档位需要激活后使用。
                                  final lowest = quality == qualities.last;
                                  if (!lowest &&
                                      !LicenseService.instance.premium) {
                                    Navigator.of(sheetContext).pop();
                                    await showPremiumDialog(
                                      context,
                                      feature: '高音质播放',
                                    );
                                    return;
                                  }
                                  // 先收起面板再切音质：关闭动画与重新取流并行。
                                  Navigator.of(sheetContext).pop();
                                  // 音质按平台独立：只改**这首歌所属平台**的档位。
                                  final key = SettingsStore.qualityKeyOf(src);
                                  settings.setPlatformQuality(key, quality);
                                  player.setQuality(quality);
                                },
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    11,
                                    10,
                                    12,
                                    10,
                                  ),
                                  child: Row(
                                    children: [
                                      // 全平台统一胶囊徽标：字号 / 宽度 / 圆角
                                      // 一致，一列看下来左边缘齐平；不再一半
                                      // 胶囊一半圆圈。
                                      _GlyphQualityIcon(
                                        quality: quality,
                                        source: isQishui
                                            ? 'sd'
                                            : _baseSource(src),
                                        accent: ac,
                                      ),
                                      const SizedBox(width: 14),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              title,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: onBg,
                                                fontSize: 15.5,
                                                height: 1.2,
                                                letterSpacing: -0.1,
                                                fontWeight: selected
                                                    ? FontWeight.w700
                                                    : FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 3),
                                            Text(
                                              '${sizeLabel(quality)} · $spec',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: Color(0xFF9797A1),
                                                fontSize: 11.5,
                                                height: 1.25,
                                                letterSpacing: 0.1,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      // 选中态给一个勾：比只换底色更好认，
                                      // 也不抢标题的视觉重心。
                                      AnimatedOpacity(
                                        duration: const Duration(
                                          milliseconds: 160,
                                        ),
                                        opacity: selected ? 1 : 0,
                                        child: Icon(
                                          Icons.check_circle_rounded,
                                          size: 19,
                                          color: ac,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
              ],
            ),
          ),
        ),
      );
    },
  );
  return sheet.whenComplete(() {
    accentClosed = true;
    sizes.dispose();
    accentN.dispose();
  });
}


/// 汽水 / 酷狗音源专用音质徽标：胶囊形标签（Atmos / Hi-Res / FLAC / 320K / 128K）。
class _GlyphQualityIcon extends StatelessWidget {
  const _GlyphQualityIcon({
    required this.quality,
    required this.source,
    required this.accent,
  });

  final String quality;
  final String source;
  final Color accent;

  static String badgeText(String quality, [String? source]) {
    final plat = source ?? '';
    // QQ 音乐官方徽标（对齐音质面板截图）：
    //   DTS:X空间音频 → DTS:X / 臻品母带 → 臻品 / Master母带 → Master /
    //   无损品质 → FLAC / 高品质 → 320K / 标准品质 → 128K。
    if (plat == 'tx' || plat == 'qq') {
      switch (quality) {
        case 'dts':
          return 'DTS:X';
        case 'master':
          return '臻品';
        case 'hires':
          return 'Master';
        case 'atmos':
        case 'atmos_plus':
          return '臻全景';
        case 'flac':
          return 'FLAC';
        case '320k':
          return '320K';
        case '128k':
          return '128K';
      }
    }
    // 酷狗官方徽标：Master母带 → Master / 无损 → FLAC / 高品质 → 320K。
    if (plat == 'kg') {
      switch (quality) {
        case 'master':
        case 'hires':
          return 'Master';
        case 'flac':
          return 'FLAC';
        case '320k':
          return '320K';
        case '128k':
          return '128K';
      }
    }
    switch (quality) {
      case 'dts':
        return 'DTS:X';
      case 'atmos':
        return 'Atmos';
      case 'atmos_plus':
        return 'Atmos 2.0';
      case 'wav':
        return 'WAV';
      case 'hires':
        // 汽水的 Hi-Res 实际是 24bit/96kHz 录音室音质
        return plat == 'sd' ? '24Bit' : 'Master';
      case 'master':
        return 'MASTER';
      // 以前落到 default，直接印成「FLAC24BIT」，既撑破胶囊又和
      // 旁边的「Hi-Res」标题对不上。
      case 'flac24bit':
        return '24Bit';
      case 'flac':
        return 'FLAC';
      case '320k':
        return '320K';
      case '256k':
        return '256K';
      case '192k':
        return '192K';
      case '128k':
        return '128K';
      case '64k':
        return '64K';
      case 'jyeffect':
        return '臻音';
      case 'sky':
        return '环绕';
      default:
        return quality.toUpperCase();
    }
  }

  /// 徽标主色：按档位分层（母带金 / 高解析玫瑰 / 无损跟随封面主色 /
  /// 空间音频紫 / 有损中性灰紫），一列看下来等级层次更清楚。
  Color _tone() {
    switch (quality) {
      case 'master':
        return const Color(0xFFB0813A);
      case 'hires':
      case 'flac24bit':
        return const Color(0xFFC0596A);
      case 'flac':
      case 'wav':
        return Color.lerp(accent, const Color(0xFF000000), 0.10)!;
      case 'atmos':
      case 'atmos_plus':
      case 'sky':
      case 'surround':
      case 'spatial':
        return const Color(0xFF6B62B4);
      default:
        return const Color(0xFF6E6A8C);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tone = _tone();
    return SizedBox(
      width: 62,
      height: 30,
      child: Center(
        child: Container(
          width: 62,
          height: 28,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            // 极淡同色渐变 + 一像素描边：比纯色块干净，也不像标签纸
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                tone.withValues(alpha: 0.14),
                tone.withValues(alpha: 0.045),
              ],
            ),
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: tone.withValues(alpha: 0.26), width: 0.9),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              badgeText(quality, source),
              maxLines: 1,
              style: TextStyle(
                color: tone,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.35,
                height: 1,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 播放页音质胶囊文案。
///
/// 只订阅「音源集合版本号」：停用当前插件、启用新插件后自动重建，
/// 播放页胶囊立刻显示新插件声明的档位名，不用退出重进。
class QualityChipText extends StatelessWidget {
  const QualityChipText({
    super.key,
    required this.track,
    required this.quality,
    this.source,
    this.style,
    this.maxLines = 1,
  });

  final MusicTrack track;
  final String quality;
  final String? source;
  final TextStyle? style;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    // 版本号变化（启停插件 / 脚本加载完）→ 本组件单独重建。
    context.select<PluginManager, int>((m) => m.pluginRevision);
    return Text(
      qualityLabelFor(context, track, quality, source: source),
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
}
