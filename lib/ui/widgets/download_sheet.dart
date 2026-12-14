import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_config.dart';
import '../../core/cover_palette.dart';
import '../../models/music_track.dart';
import '../../models/platform_quality.dart';
import '../../plugins/plugin_manager.dart';
import '../../services/download_service.dart';
import '../../services/download_settings.dart';
import '../../services/guazi_api.dart';
import 'quality_sheet.dart';
import 'track_cover.dart';

/// 下载面板：播放页「三个点」里点「下载」打开。
///
/// 配色跟随当前歌曲封面（浅色玻璃卡），档位按音源插件声明自动列出，
/// 打开时逐个解析真实体积，选中后由底部大按钮开始下载。
Future<void> showDownloadSheet(BuildContext context, MusicTrack track) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => _DownloadSheet(track: track),
  );
}

class _DownloadSheet extends StatefulWidget {
  const _DownloadSheet({required this.track});

  final MusicTrack track;

  @override
  State<_DownloadSheet> createState() => _DownloadSheetState();
}

class _DownloadSheetState extends State<_DownloadSheet> {
  MusicTrack get track => widget.track;

  /// 内置汽水源固定五档：顺序与官方音质页一致
  /// （超清全景声 → 录音室音质 → 无损 → 超高 → 标准）。
  static const List<String> _qsTiers = <String>[
    'atmos',
    'hires',
    'flac',
    '320k',
    '128k',
  ];

  /// 只有「栖音自营」的汽水才走官方五档 + 官方体积。
  /// 外部导入的汽水插件（source 也叫 sd）档位和体积口径都不同，
  /// 硬套会把它识别成栖音汽水（显示录音室/全景声、体积全错）。
  bool get _own => context.read<PluginManager>().isOwnTrack(track);

  /// 只有「栖音自营的汽水」才走官方五档 + PC 真实体积；
  /// 外部导入的汽水插件（也声明汽水）档位和体积口径都不同，必须排除。
  /// 按插件实例归属判定，不认裸 source 字符串（导入的栖音汽水 source 是
  /// customN，但同样是栖音自营）。
  bool get _isQishui {
    final m = context.read<PluginManager>();
    // 外部导入插件（BakaMusic 的 qishui.js 等）用它自己的档位与口径，
    // 绝不套栖音自营的官方五档 —— 两个面板不同。
    if (m.externalOwnerForPanel(track) != null) return false;
    return m.isOwnQishuiTrack(track) || m.isOwnQishuiSource(track.source);
  }

  /// 外部导入的汽水插件（BakaMusic qishui.js）：档位/规格按它自己那套，
  /// 与播放页音质面板保持一致（录音室 / 无损 / 全景声 / 高品 / 标准）。
  bool get _isExtQishui {
    final p = context.read<PluginManager>().externalOwnerForPanel(track);
    return p != null &&
        (p.displayName.contains('汽水') ||
            p.displayName.toLowerCase().contains('qishui'));
  }

  /// 外部汽水六档文案（与插件音质页一致）。
  static const Map<String, String> _extQsTitles = {
    'atmos': '超清全景声',
    'hires': '录音室音质',
    'flac': '无损',
    '320k': '超高',
    '128k': '标准',
  };

  /// 聚合源 V8 四平台（网易云 / QQ / 酷狗 / 波点）：档位与体积对齐洛希。
  bool get _isLxAgg {
    if (!_own) return false;
    final s = track.source.contains(':')
        ? track.source.split(':').last
        : track.source;
    return const {'wy', 'qq', 'tx', 'kg', 'bd', 'netease'}.contains(s);
  }

  /// Apple Music（CIT：`am` / `apple`）。
  ///
  /// 这三档是三种完全不同的编码，体积跟「码率 × 时长」的对不上：
  /// 无损是 FLAC（一分多钟就 30MB+），320K / 128K 是 AAC（比同码率 mp3 小），
  /// 按码率估算会出现「无损只有 8MB、320K 反而 9.8MB」的倒挂。
  /// 所以这个源的每一档都实测一次 Content-Length。
  bool get _isApple {
    final s = track.source.contains(':')
        ? track.source.split(':').last
        : track.source;
    return const {'am', 'apple', 'applemusic', 'gdapple'}.contains(
      s.toLowerCase(),
    );
  }

  /// 下载面板档位文案：汽水按官方音质页的叫法显示，
  /// 与播放页「切换音质」面板完全同一套顺序与名称。
  String _qLabel(String q) {
    if (_isExtQishui) return _extQsTitles[q] ?? qualityLabelFor(context, track, q);
    if (_isQishui) {
      switch (q) {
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
      }
    }
    return qualityLabelFor(context, track, q);
  }

  /// 封面主色：整块面板的底色 / 强调色都由它推出来。
  Color _accent = const Color(0xFF51607A);
  String? _picked;
  bool _booted = false;
  final Set<String> _probing = <String>{};

  @override
  void initState() {
    super.initState();
    CoverPalette.of(
      track.cover,
      fallback: const Color(0xFF51607A),
    ).then((c) {
      if (mounted) setState(() => _accent = c);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_booted) return;
    _booted = true;
    final manager = context.read<PluginManager>();
    // 外部插件（BakaMusic 的 kg/qq/wy/qishui.js）冷启动时可能还没加载完：
    // 就绪后重算一次档位，面板自动换成插件自己那套，不用退出重开。
    // 本地已经带着档位体积（歌单同步带回来的），就没必要再等插件就绪
    final hasLocal = track.extra['qualities'] is Map ||
        track.extra['sizes'] is Map;
    // 本地有数就先灌进面板：首帧就能看到体积，不必等任何异步
    if (hasLocal) _primeLocalSizes();
    if (!hasLocal && manager.externalOwnerForPanel(track) == null) {
      unawaited(manager.awaitExternalOwner(
        track,
        timeout: const Duration(milliseconds: 700),
      ).then((p) {
        if (p != null && mounted) {
          setState(() {
            _booted = false;
            _picked = null;
          });
          didChangeDependencies();
        }
      }));
    }
    final list = _qualitiesOf(manager);
    if (list.isEmpty) return;
    final service = DownloadService.instance;
    final left = list
        .where((q) => !service.isDownloaded(track, q))
        .toList(growable: false);
    // 默认落在这个音源设置的「下载音质」档（下载管理里可改）
    final preferred = DownloadSettings.instance.qualityFor(track.source);
    _picked = left.contains(preferred)
        ? preferred
        : (left.isNotEmpty ? left.first : list.first);
    if (_isExtQishui || _isQishui) {
      // 汽水（外部 qishui.js / 栖音自营）：先用手上已有的真实字节占位，
      // 再向服务端要一次官方五档体积 —— 这是「本次解析」的真实值，
      // 和官方下载页逐字节对齐，不再用码率估算糊一个数字。
      _primeLocalSizes();
      _primeQishuiReal();
    } else if (_isLxAgg) {
      // 聚合源四平台：一次拿全洛希口径的真实体积，播放页与下载页同口径，
      // 也不会被取流回落链换成同一个 Content-Range。
      _primeLxSizesNet(manager);
    } else if (_isApple) {
      // Apple Music：三档编码结构不同，码率估算必错（无损会被算成 30MB、
      // 320K 被算成 10MB）。这里对每一档实测一次文件大小，只在
      // Range 0-1 的响应头里读 Content-Range，不会真下载。
      _primeLocalSizes();
      for (final q in list) {
        if (DownloadService.instance.knownSize(track, q) == null) {
          unawaited(_probeOne(q, manager));
        }
      }
    } else {
      // 本地优先：先读 extra 里现成的真实字节，再按码率×时长补齐，
      // 一个网络请求都不发。时长未知时先按 4 分钟估一个数（面板立刻
      // 有体积，不再是空白），网络校准在后台补。
      _primeLocalSizes();
      _primeLxSizes(manager);
    }
  }

  /// 汽水各档体积：插件 `qualities[].size` / `sizes{}` 是字节数，
  /// 本地直接换算。缺档就用估算值，绝不为体积去跑网络
  /// —— 下载页卡顿主要就来自这里。
  void _primeLocalSizes() {
    final out = <String, int>{};
    final qs = track.extra['qualities'];
    if (qs is Map) {
      for (final entry in qs.entries) {
        final v = entry.value;
        final size = v is Map ? v['size'] : null;
        if (size is num && size > 0) out['${entry.key}'] = size.toInt();
      }
    }
    final flat = track.extra['sizes'];
    if (flat is Map) {
      for (final entry in flat.entries) {
        final v = entry.value;
        if (v is num && v > 0) out.putIfAbsent('${entry.key}', () => v.toInt());
      }
    }
    if (out.isNotEmpty) DownloadService.instance.primeSizes(track, out);
    if (mounted) setState(() {});
  }

  /// 汽水五档真实体积：一次网络解析拿全（服务端读官方 bit_rates 的
  /// size 字段，五档互不相同），拿到就覆盖本地占位值。
  Future<void> _primeQishuiReal() async {
    final raw = track.id.trim();
    final m = RegExp(r'(\d{6,})$').firstMatch(raw);
    final sid = m?.group(1) ?? raw;
    if (sid.isEmpty) return;
    final sizes = await GuaziApi.instance.pcSizes(sid);
    if (!mounted || sizes == null || sizes.isEmpty) return;
    DownloadService.instance.primeSizes(track, sizes);
    setState(() {});
  }

  /// 洛希口径各档码率（kbps）。体积 = 码率 × 时长 —— 纯本地乘一次，
  /// 零网络就能把五/六档字节算出来，和服务端 /lx/sizes 的官方口径一致。
  /// 表在 [quality_sheet.dart] 里只有一份：播放页音质面板与下载页共用，
  /// 两处显示的字节数因此永远一致。
  static const Map<String, Map<String, int>> _brTable = kTierBitrate;

  /// 聚合源各档真实体积：先本地算（零网络），只有时长未知才走一次网络。
  void _primeLxSizes(PluginManager manager) {
    final base = track.source.contains(':')
        ? track.source.split(':').last
        : track.source;
    // 没收录的源（咪咕 / Apple / Joox…）只按标准两档的码率算，
    // 不瞎套网易云的母带码率，免得显示一个更离谱的假数字。
    final br = _brTable[base] ?? const <String, int>{'320k': 320, '128k': 128};
    final dur = track.duration?.inSeconds ?? 0;
    // 时长未知时按 4 分钟估：面板先有数，别为了体积去等网络。
    final estimateDur = dur > 0 ? dur : 240;
    final service = DownloadService.instance;
    final out = <String, int>{};
    br.forEach((q, kbps) {
      final known = service.knownSize(track, q);
      // 已经有真实字节（插件/歌单带回来的）就不覆盖
      out[q] = (known != null && known > 0)
          ? known
          : (kbps * 1000 / 8 * estimateDur).round();
    });
    service.primeSizes(track, out);
    if (mounted) setState(() {});
    // 时长未知才需要网络校准（有真实时长时上面算的就是官方口径）
    if (dur <= 0) unawaited(_primeLxSizesNet(manager));
  }

  Future<void> _primeLxSizesNet(PluginManager manager) async {
    final base = track.source.contains(':')
        ? track.source.split(':').last
        : track.source;
    final sizes = await GuaziApi.instance.qualitySizes(
      base,
      track.id,
      durationSeconds: track.duration?.inSeconds ?? 0,
    );
    final list = _qualitiesOf(manager);
    if (sizes == null || sizes.isEmpty) {
      for (final q in list) {
        unawaited(_probeOne(q, manager));
      }
      return;
    }
    DownloadService.instance.primeSizes(track, sizes);
    for (final q in list) {
      if ((sizes[q] ?? 0) <= 0) unawaited(_probeOne(q, manager));
    }
    if (mounted) setState(() {});
  }

  /// 当前音源实际支持的音质（插件声明）→ 按高到低排好。
  List<String> _qualitiesOf(PluginManager manager) {
    // 内置汽水源：五档固定、顺序固定，每档各是一个独立文件。
    if (_isQishui) return _qsTiers;
    // 外部汽水（qishui.js）：与播放页音质面板同一套五档 ——
    // 超清全景声 / 录音室音质 / 无损 / 超高 / 标准。
    if (_isExtQishui) return _qsTiers;
    // 插件可能还在加载 / 脚本声明异常：任何一步抛错都不能让整个面板
    // 打不开（以前表现为「下载页加载失败」，其实只是取档位时炸了）。
    List<String> raw;
    try {
      raw = manager.qualitiesFor(track);
    } catch (_) {
      raw = const <String>[];
    }
    final list = <String>{
      ...raw.map(normalizeQualityKey).where((e) => e.isNotEmpty),
    }.toList();
    if (list.isEmpty) return DownloadService.qualities;
    // 洛希顺序：母带 → 环绕声 / 臻音 / 全景声 → 高解析 → 无损 →
    // 超高 → 标准；新档必须排在无损前面，否则面板顺序会串。
    const rank = <String>[
      'master',
      'surround',
      'spatial',
      'atmos',
      'atmos_plus',
      'hires',
      'flac24bit',
      'flac',
      'wav',
      'jyeffect',
      'sky',
      '320k',
      '192k',
      '128k',
      '64k',
    ];
    int score(String q) {
      final i = rank.indexOf(q);
      return i < 0 ? rank.length : i;
    }

    list.sort((a, b) => score(a).compareTo(score(b)));
    return list;
  }

  Future<void> _probeOne(
    String q,
    PluginManager manager, {
    bool force = false,
  }) async {
    if (_probing.contains(q)) return;
    if (force) DownloadService.instance.forgetSize(track, q);
    _probing.add(q);
    try {
      await DownloadService.instance.probeSize(track, q, manager);
    } finally {
      _probing.remove(q);
      if (mounted) {
        setState(() {
          _picked = _picked ?? _bestPick(manager);
        });
      }
    }
  }

  /// 自动选档：跳过「服务端回落、与下一档同一个文件」的假高档，
  /// 默认落在真实可用的最高档（用户仍可手动点其它档）。
  String? _bestPick(PluginManager manager) {
    final service = DownloadService.instance;
    final list = _qualitiesOf(manager)
        .where((q) => !service.isDownloaded(track, q))
        .toList();
    if (list.isEmpty) return null;
    for (var i = 0; i < list.length; i++) {
      final q = list[i];
      if (service.knownSize(track, q) == null) return null;
      if (_sameAsLower(service, q, list, i) == null) return q;
    }
    return list.last;
  }

  Future<void> _start(String quality) async {
    final service = DownloadService.instance;
    final manager = context.read<PluginManager>();
    // 服务端回落时（母带 = 无损 = 同一个文件）按真实档位命名与入库，
    // 文件名 / 标签 / 大小三者才对得上。
    final list = _qualitiesOf(manager);
    final idx = list.indexOf(quality);
    var target = quality;
    // 汽水五档各自独立，不做「该档其实是下一档」的降级替换。
    if (!_isQishui && idx >= 0) {
      target = _sameAsLower(service, quality, list, idx) ?? quality;
    }
    final task = await service.start(track, target, manager);
    if (!mounted) return;
    if (task.state == DownloadState.failed) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(task.error ?? '下载失败'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } else if (target != quality) {
      setState(() => _picked = target);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '该曲没有「${_qLabel(quality)}」，'
            '已按「${_qLabel(target)}」下载',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  // ---------------- 配色 ----------------

  // 卡片底色：封面主色混白，但比例压到「一眼看得出是哪首歌的颜色」，
  // 太靠白会变成一张白卡（参考图里卡片是带明显色相的浅色玻璃）。
  Color get _bgTop => Color.lerp(_accent, Colors.white, 0.84)!;
  Color get _bgBottom => Color.lerp(_accent, Colors.white, 0.70)!;
  Color get _ink => const Color(0xFF1B1B1F);
  Color get _sub => const Color(0xFF7C7C84);
  Color get _line => Colors.black.withValues(alpha: 0.07);
  Color get _btnColor => Color.lerp(_accent, Colors.black, 0.16)!;

  @override
  Widget build(BuildContext context) {
    final service = DownloadService.instance;
    final manager = context.read<PluginManager>();
    final list = _qualitiesOf(manager);

    return SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Container(
            margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.78,
            ),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [_bgTop, _bgBottom],
              ),
              borderRadius: BorderRadius.circular(28),
              boxShadow: [
                BoxShadow(
                  color: _accent.withValues(alpha: 0.28),
                  blurRadius: 34,
                  offset: const Offset(0, 14),
                ),
              ],
            ),
            child: AnimatedBuilder(
              animation: service,
              builder: (context, _) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(height: 10),
                    Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: _ink.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    _header(),
                    _titleRow(),
                    _sizeNoteRow(),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
                        child: Column(
                          children: [
                            for (var i = 0; i < list.length; i++)
                              _row(list[i], service, manager, list, i),
                          ],
                        ),
                      ),
                    ),
                    _bottomBar(service),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              width: 52,
              height: 52,
              child: TrackCover(url: track.cover, size: 160, radius: 12),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _ink,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  track.artist.isEmpty ? '未知歌手' : track.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: _sub, fontSize: 12.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: _accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: _accent.withValues(alpha: 0.28)),
            ),
            child: Text(
              AppConfig.sourceName(track.source),
              style: TextStyle(
                color: Color.lerp(_accent, Colors.black, 0.35),
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _titleRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 6, 18, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            '选择下载音质',
            style: TextStyle(
              color: _ink,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.4,
            ),
          ),
          const SizedBox(width: 8),
          // 聚合源四平台的体积说明单独占一行（见 _sizeNoteRow），
          // 这里不再塞进标题右侧，避免长文案挤成多行。
          if (!_isLxAgg)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  _isQishui ? '官方音质大小 · 对齐汽水下载页' : '大小来自本次解析',
                  textAlign: TextAlign.right,
                  style: TextStyle(color: _sub, fontSize: 10.5, height: 1.25),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 聚合源 V8 四平台（网易云 / QQ / 酷狗 / 波点）的体积说明：
  /// 体积是打开面板时按解析结果估算的，实际下载可能因取流回落、
  /// 镜像换源而与面板显示有出入。
  Widget _sizeNoteRow() {
    if (!_isLxAgg) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          '文件大小由解析获取，实际下载时可能存在变动',
          style: TextStyle(color: _sub, fontSize: 10.5, height: 1.25),
        ),
      ),
    );
  }

  /// 与排在后面（更低）的档位拿到同一文件时，返回那一档的音质 key。
  /// HYW / 网易云等在缺档时会回落到下一档，此时两档大小、直链完全一样。
  String? _sameAsLower(
    DownloadService service,
    String quality,
    List<String> list,
    int index,
  ) {
    // 汽水五档是五个不同的文件（录音室 / 无损 / 全景声 / 高品 / 标准），
    // 不做「与下一档同一文件」的折叠，否则会把真实的高档误判成回落档。
    if (_isQishui) return null;
    final url = service.urlOf(track, quality);
    final size = service.knownSize(track, quality);
    if ((url == null || url.isEmpty) && size == null) return null;
    for (var j = index + 1; j < list.length; j++) {
      final lower = list[j];
      if (service.isDownloaded(track, lower)) continue;
      final lowerUrl = service.urlOf(track, lower);
      // 同一文件：直链一致，或字节数一致（服务端常换镜像 host，
      // 直链字符串不同但落下来的就是同一个文件）。
      if (url != null && lowerUrl != null && lowerUrl == url) return lower;
      if (size != null) {
        final lowerSize = service.knownSize(track, lower);
        if (lowerSize != null && (lowerSize - size).abs() < 4096) return lower;
      }
    }
    return null;
  }

  Widget _row(
    String q,
    DownloadService service,
    PluginManager manager,
    List<String> list,
    int index,
  ) {
    final done = service.isDownloaded(track, q);
    final task = service.taskOf(track, q);
    final running = task != null && task.busy;
    final failed = task?.state == DownloadState.failed;
    final picked = _picked == q;
    final label = _qLabel(q);
    final sameLower = done ? null : _sameAsLower(service, q, list, index);

    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: done
          ? null
          : () {
              setState(() => _picked = q);
              if (service.knownSize(track, q) == null) {
                unawaited(_probeOne(q, manager, force: true));
              }
            },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 4),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: _line)),
        ),
        child: Row(
          children: [
            _radio(picked: picked, done: done, running: running),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      color: _ink,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    done
                        ? '已下载 · 可在本地音乐里找到'
                        : (failed
                            ? '上次解析失败，点击重试'
                            : (sameLower != null
                                ? '该曲最高提供「${_qLabel(sameLower)}」· 与下一档同一文件'
                                : _subText(q, service))),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: _sub, fontSize: 11),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            _sizeText(q, service),
            if (running) ...[
              const SizedBox(width: 10),
              SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  value: task.progress > 0 ? task.progress : null,
                  color: _btnColor,
                  backgroundColor: _ink.withValues(alpha: 0.08),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _radio({
    required bool picked,
    required bool done,
    required bool running,
  }) {
    if (done) {
      return Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          color: _btnColor.withValues(alpha: 0.16),
          shape: BoxShape.circle,
        ),
        child: Icon(Icons.check_rounded, size: 14, color: _btnColor),
      );
    }
    if (running) {
      return Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: _btnColor, width: 1.6),
        ),
        child: Center(
          child: Container(
            width: 9,
            height: 9,
            decoration: BoxDecoration(color: _btnColor, shape: BoxShape.circle),
          ),
        ),
      );
    }
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: picked ? _btnColor : Colors.transparent,
        border: Border.all(
          color: picked ? _btnColor : _ink.withValues(alpha: 0.26),
          width: 1.4,
        ),
      ),
      child: picked
          ? const Icon(Icons.check_rounded, size: 13, color: Colors.white)
          : null,
    );
  }

  /// 副标题：`约 X MB · 规格描述`，X 用本次解析到的真实字节。
  /// 汽水五档的规格文案与官方下载页一致（空间音频 / 24bit… / 无损 / 320kbps）。
  String _subText(String q, DownloadService service) {
    final kb = service.knownSize(track, q);
    final head = (kb != null && kb > 0)
        ? '约 ${(kb / 1048576).toStringAsFixed(1)} MB · '
        : '';
    if (_isExtQishui || _isQishui) return '$head${_extSpec(q)}';
    if (_isApple) {
      // Apple 的 320K / 128K 下发的是 AAC（m4a），不是 mp3；无损是 FLAC。
      // 照通用的「320kbps MP3」写会让人以为文件格式和实际下载的不一样。
      final spec = switch (q) {
        'flac' => 'FLAC 无损',
        '320k' => 'AAC · 320kbps',
        '128k' => 'AAC · 128kbps',
        _ => qualitySpecLabel(q),
      };
      return '$head$spec';
    }
    return '$head${qualitySpecLabel(q)}';
  }

  /// 体积：只认真实解析出来的字节数，不再用码率估一个假数字。
  Widget _sizeText(String q, DownloadService service) {
    final known = service.knownSize(track, q);
    final text = known != null
        ? formatQualitySize(known)
        : '解析中…';
    return Text(
      text,
      style: TextStyle(
        color: known != null ? _ink : _sub,
        fontSize: 13,
        fontWeight: known != null ? FontWeight.w700 : FontWeight.w500,
      ),
    );
  }

  Widget _bottomBar(DownloadService service) {
    final picked = _picked;
    if (picked == null) return const SizedBox(height: 8);
    final task = service.taskOf(track, picked);
    final running = task != null && task.busy;
    final done = service.isDownloaded(track, picked);
    final label = _qLabel(picked);
    final enabled = !done && !running;

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (running && task.progress > 0) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: task.progress,
                minHeight: 3,
                backgroundColor: _ink.withValues(alpha: 0.08),
                valueColor: AlwaysStoppedAnimation<Color>(_btnColor),
              ),
            ),
            const SizedBox(height: 8),
          ],
          GestureDetector(
            onTap: enabled ? () => _start(picked) : null,
            child: Container(
              height: 52,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: enabled ? _btnColor : _ink.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(26),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    done
                        ? Icons.check_circle_outline_rounded
                        : Icons.cloud_download_outlined,
                    size: 18,
                    color: enabled ? Colors.white : _sub,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    running
                        ? '下载中 ${(task.progress * 100).clamp(0, 100).toStringAsFixed(0)}%'
                        : (done ? '已下载 $label' : '下载 $label'),
                    style: TextStyle(
                      color: enabled ? Colors.white : _sub,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.notifications_active_outlined,
                size: 12,
                color: _sub.withValues(alpha: 0.8),
              ),
              const SizedBox(width: 4),
              Text(
                '下载完成会通知你，文件自动进入本地音乐',
                style: TextStyle(
                  color: _sub.withValues(alpha: 0.9),
                  fontSize: 10.5,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 外部汽水各档位的规格说明（与播放页音质面板同一份口径）。
String _extSpec(String q) {
  switch (q) {
    case 'atmos':
      return '空间音频，环绕听感';
    case 'hires':
      return '24bit/96kHz · 高解析无损';
    case 'flac':
      return '16bit/44.1kHz · 无损，保留细节';
    case '320k':
      return '320kbps · 高品质，接近 CD';
    case '192k':
      return '192kbps · 中等音质，均衡';
    case '128k':
      return '128kbps · 普通音质，省流量';
  }
  return qualityDesc(q);
}
