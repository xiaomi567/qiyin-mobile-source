import 'package:flutter/foundation.dart';

import 'platform_quality.dart';

/// 音质目录：把「插件 / LX 脚本自己声明的音质档位」汇总成各平台的档位表。
///
/// 为什么要这一层：
///   · LX 脚本在 `inited` 里声明 `sources[].qualitys`（汽水 / 酷狗 / QQ /
///     网易云 / JOOX 各不相同，酷狗 7 档、QQ 8 档、JOOX 7 档），
///     以前下载页只认内置的固定 4~6 档，脚本声明的新档位（hires /
///     flac24bit / atmos_plus / master）根本不出现，「音质页与脚本对不上」。
///   · 这里在插件加载 / 启用 / 停用 / 增删后重建目录，音质面板与下载页
///     都从同一份目录取档位，自动读取脚本声明的音质，不再写死。
///
/// 只做「档位清单 + 显示名」，不参与取流；取流仍由插件按档位降级。
class QualityCatalog extends ChangeNotifier {
  QualityCatalog._();

  static final QualityCatalog instance = QualityCatalog._();

  /// 平台 → 脚本声明的档位（并集）。
  final Map<String, List<String>> _keys = <String, List<String>>{};

  /// 平台 → 脚本给出的中文档位名（gzQualityLabels / qualityLabels）。
  final Map<String, Map<String, String>> _labels =
      <String, Map<String, String>>{};

  int _revision = 0;

  /// 音源集合版本号：插件启停 / 脚本加载完会 +1，UI 据此刷新缓存。
  int get revision => _revision;

  /// 开始一轮重建（插件集合变化时先清空，避免停用插件的档位残留）。
  void begin() {
    _keys.clear();
    _labels.clear();
  }

  /// 登记一个音源声明的档位（多个插件声明同一平台时取并集）。
  void declare(
    String platform,
    List<String> qualities, [
    Map<String, String>? labels,
  ]) {
    final p = normalizeQualityPlatform(platform);
    if (p.isEmpty || qualities.isEmpty) return;
    final merged = <String>{...(_keys[p] ?? const <String>[]), ...qualities};
    _keys[p] = merged.toList();
    if (labels != null && labels.isNotEmpty) {
      _labels.putIfAbsent(p, () => <String, String>{}).addAll(labels);
    }
  }

  /// 一轮重建结束：广播一次，音质面板 / 下载页自动刷新。
  void commit() {
    _revision++;
    notifyListeners();
  }

  /// 插件为这个平台声明的档位（已排序，空表示没有脚本声明）。
  List<String> declaredOf(String platform) =>
      sortQualityKeys(_keys[normalizeQualityPlatform(platform)] ?? const []);

  Map<String, String> labelsOf(String platform) =>
      _labels[normalizeQualityPlatform(platform)] ?? const <String, String>{};

  /// 音质面板 / 下载页要展示的档位 key（高 → 低）。
  ///
  /// [declared] 是当前曲目所属音源自己声明的档位，优先级最高；
  /// 没有时用目录里该平台的并集；再没有才退回内置平台表。
  List<String> qualitiesOf(
    String platform, {
    List<String> declared = const <String>[],
  }) {
    final p = normalizeQualityPlatform(platform);
    // 汽水：
    //   · 当前音源自己声明了就按它来（CIT / 墨澜这类聚合脚本的 qs 是
    //     128k / 192k / 320k / flac / hires / atmos 六档，192k 是它真能
    //     取到的档位，不能按官方页面口径吞掉 —— 吞掉后「全档检测」少一档、
    //     音质面板也没有 192k，用户看到的就是「识别不全」）；
    //   · 没有声明（内置五档源）才用官方音质页那五档。
    if (p == 'sd') {
      // 按用户要求去掉「超清全景声(atmos)」「录音室音质(hires)」两档。
      // 即使脚本声明了这两档也过滤掉，保证音质面板 / 下载页只列官方三档。
      if (declared.isNotEmpty) {
        return sortQualityKeys(
          declared.where((q) => q != 'atmos' && q != 'hires'),
        );
      }
      return const <String>['flac', '320k', '128k'];
    }
    // 酷狗：按用户要求去掉画横线的档位（两个 Master 母带 / Hi-Res 24bit /
    // 蝰蛇全景声 = master/hires/flac24bit/atmos/atmos_plus），只留
    // 无损 / 高品质 / 标准 / acappella。脚本声明里带这些也过滤掉。
    if (p == 'kg') {
      const dropped = <String>{
        'master', 'hires', 'flac24bit', 'atmos', 'atmos_plus',
      };
      if (declared.isNotEmpty) {
        return sortQualityKeys(declared.where((q) => !dropped.contains(q)));
      }
      final kgScript = declaredOf(p).where((q) => !dropped.contains(q));
      if (kgScript.isNotEmpty) {
        return sortQualityKeys([
          ...baseQualityKeysOf(p).where((q) => !dropped.contains(q)),
          ...kgScript,
        ]);
      }
      return baseQualityKeysOf(p).where((q) => !dropped.contains(q)).toList();
    }
    // QQ 音乐：按用户要求固定为官方六档，与音质页截图完全一致：
    //   DTS:X空间音频 / 臻品母带 / Master母带 / 无损音质 / 高品质 / 标准音质。
    // 脚本声明里多出的 atmos / atmos_plus / flac24bit / wav / 192k 一律过滤，
    // 否则「识别」出来八档、还带画横线档位，和官方音质页对不上。
    if (p == 'tx' || p == 'qq') {
      return const <String>['dts', 'master', 'hires', 'flac', '320k', '128k'];
    }
    if (declared.isNotEmpty) return sortQualityKeys(declared);
    final fromScript = declaredOf(p);
    // 脚本声明的档位与内置平台表取并集：脚本能多给母带 / Hi-Res /
    // 24bit / 全景声就自动补上，但不会把平台本来就有的档位吃掉。
    if (fromScript.isNotEmpty) {
      return sortQualityKeys([...baseQualityKeysOf(p), ...fromScript]);
    }
    return baseQualityKeysOf(p);
  }

  /// 某档位的显示名。
  ///
  /// 顺序：脚本自己给的中文名 → 平台官方叫法 → 内置平台表标题 → 通用名。
  /// 这样 LX 脚本换一版、多声明一个新档位，界面也能直接显示正确名字。
  String labelOf(String platform, String quality, {String? scriptLabel}) {
    final p = normalizeQualityPlatform(platform);
    final direct = scriptLabel?.trim();
    if (direct != null && direct.isNotEmpty) return direct;
    final fromScript = labelsOf(p)[quality]?.trim();
    if (fromScript != null && fromScript.isNotEmpty) return fromScript;
    final official = kOfficialQualityLabels[p]?[quality];
    if (official != null && official.trim().isNotEmpty) return official;
    for (final spec in kPlatformQualities) {
      if (spec.id != p) continue;
      final opt = spec.optionOf(quality);
      if (opt != null && opt.title.trim().isNotEmpty) return opt.title;
    }
    return qualityLabelOf(quality);
  }

  /// 下载页 / 音质设置页的完整选项（含说明、权益标签）。
  List<QualityOption> optionsFor(
    String platform, {
    List<String> declared = const <String>[],
  }) {
    final p = normalizeQualityPlatform(platform);
    final keys = qualitiesOf(p, declared: declared);
    final base = <String, QualityOption>{};
    for (final spec in kPlatformQualities) {
      if (spec.id != p) continue;
      for (final o in spec.options) {
        base[o.key] = o;
      }
    }
    return [
      for (final key in keys)
        QualityOption(
          key: key,
          title: labelOf(p, key),
          tag: base[key]?.tag ?? '',
          desc: _descOf(p, key, base[key]),
        ),
    ];
  }

  String _descOf(String platform, String key, QualityOption? base) {
    final d = base?.desc.trim() ?? '';
    if (d.isNotEmpty && d != '平台默认音质') return d;
    switch (key) {
      case 'master':
        return '192kHz / 24bit · 母带级';
      case 'hires':
        return '24bit / 96kHz · 高解析无损';
      case 'flac24bit':
        return '24bit / 96kHz · 高解析无损';
      case 'flac':
        return '16bit / 44.1kHz · 无损，保留细节';
      case 'atmos':
      case 'atmos_plus':
        return '空间音频，环绕听感';
      case '320k':
        return '320kbps · 高品质，接近 CD';
      case '192k':
        return '192kbps · 较高音质';
      case '128k':
        return '128kbps · 标准音质，省流量';
      default:
        return '平台默认音质';
    }
  }

  /// 供下载页替换内置 spec 的选项。
  PlatformQualitySpec specFor(PlatformQualitySpec base) {
    final options = optionsFor(base.id);
    return PlatformQualitySpec(
      id: base.id,
      name: base.name,
      enabled: base.enabled,
      options: options.isEmpty ? base.options : options,
    );
  }
}
