import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../models/platform_quality.dart';
import '../../services/download_service.dart';
import '../../services/guazi_api.dart';
import '../../services/player_service.dart';
import '../../services/settings_store.dart';
import '../widgets/page_bg.dart';
import '../widgets/platform_icon.dart';

/// 单个平台的音质页：列出该平台支持的档位，点一下即切换。
class QualityPlatformPage extends StatefulWidget {
  const QualityPlatformPage({super.key, required this.spec});

  final PlatformQualitySpec spec;

  @override
  State<QualityPlatformPage> createState() => _QualityPlatformPageState();
}

class _QualityPlatformPageState extends State<QualityPlatformPage> {
  /// 服务端算出来的「档位 → 字节数」。
  /// 内置汽水源 / 聚合源V8 的曲目 extra 里没有 size（那是 Baka 插件才有），
  /// 所以向 /lx/sizes 查一次：只读元数据，毫秒级，点开面板就能看到。
  Map<String, int> _remote = {};
  String _loadedFor = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadSizes());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 面板开着时切歌，大小要跟着换。
    _loadSizes();
  }

  Future<void> _loadSizes() async {
    if (!mounted) return;
    final track = context.read<PlayerService>().current;
    if (track == null) return;
    final raw = track.source;
    final base = raw.contains(':') ? raw.split(':').last : raw;
    // 只查有对应音质面板的平台（汽水 / 聚合源三平台）。
    const known = {'sd', 'wy', 'qq', 'tx', 'kg', 'kw', 'mg', 'bd', 'netease'};
    if (!known.contains(base)) return;
    // 面板平台必须和正在播的这首歌同一个源，否则拿到的是别的平台的 id。
    // 聚合源里 QQ 的 source id 是 'qq'，平台规格表用的是 'tx'。
    const specOf = {'qq': 'tx', 'netease': 'wy'};
    final specId = specOf[base] ?? base;
    if (specId != widget.spec.id) return;
    final key = '$base|${track.id}';
    if (key == _loadedFor) return;
    _loadedFor = key;
    final got = await GuaziApi.instance
        .qualitySizes(
          base,
          track.id,
          durationSeconds: track.duration?.inSeconds ?? 0,
        )
        // 音质面板允许「先出档位、体积后补」：导入的 LX 源体积接口
        // 常常 15s 才超时，页面会一直空着。3s 拿不到就直接用本地档位。
        .timeout(const Duration(seconds: 3), onTimeout: () => null);
    if (!mounted || got == null || got.isEmpty) return;
    setState(() {
      _remote = got;
    });
  }

  static const Map<String, IconData> _glyph = {
    'master': Icons.workspace_premium_rounded,
    'hires': Icons.graphic_eq_rounded,
    'flac24bit': Icons.album_rounded,
    'flac': Icons.album_outlined,
    'wav': Icons.waves_rounded,
    'atmos': Icons.surround_sound_rounded,
    'atmos_plus': Icons.surround_sound_outlined,
    '320k': Icons.hd_rounded,
    '256k': Icons.hd_outlined,
    '192k': Icons.high_quality_outlined,
    '128k': Icons.music_note_rounded,
  };

  /// 平台图标：Apple Music 不在内置枚举里，用苹果图标兜底。
  Widget _platformIcon(PlatformQualitySpec s) {
    final p = detectPlatform([s.name, s.id]);
    if (p == MusicPlatform.unknown) {
      return Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: const BoxDecoration(
          color: Color(0xFF111114),
          shape: BoxShape.circle,
        ),
        child: const Icon(Icons.apple, size: 22, color: Colors.white),
      );
    }
    return PlatformIcon(platform: p, size: 40, showTile: false);
  }

  Future<void> _pick(BuildContext context, QualityOption option) async {
    final settings = context.read<SettingsStore>();
    final player = context.read<PlayerService>();
    await settings.setPlatformQuality(widget.spec.id, option.key);
    // 只对**这个平台**生效：正在播的歌属于该平台才立刻重载，
    // 否则只记下选择，等下次播到该平台的歌时自动用上 ——
    // 以前不管在播的是什么源都会重载，等于把别的平台的歌也按这个档位重取。
    final track = player.current;
    if (track != null &&
        SettingsStore.qualityKeyOf(track.source) == widget.spec.id) {
      await player.setQuality(option.key);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsStore>();
    final colors = MiuixTheme.of(context).colors;
    final spec = widget.spec;
    final current = settings.qualityFor(spec.id);

    // 单曲文件大小：只有「正在播的歌」属于这个平台时才有意义。
    // 汽水插件（含自定义导入的）会在 extra.qualities 里带 size，
    // 这里读出来贴在每档下面，选的时候能直观看到 28.9MB / 9.8MB 的差别。
    final track = context.watch<PlayerService>().current;
    // 服务端 /lx/sizes 已按「洛希 / 汽水官方下载页」口径返回各档真实大小，
    // 优先用它；插件 extra 里的 size 只补服务端没给的档位。
    var sizes = <String, int>{..._remote};
    if (track != null) {
      final sameSource = track.source == spec.id ||
          (spec.id == 'sd' && (track.source.startsWith('custom') ||
              track.source == 'sd'));
      if (sameSource) {
        for (final e in qualitySizesOf(track.extra).entries) {
          sizes.putIfAbsent(e.key, () => e.value);
        }
        // 与下载页对齐：下载页已经解析出的真实字节优先级最高。
        for (final o in spec.options) {
          final known = DownloadService.instance.knownSize(track, o.key);
          if (known != null && known > 0) sizes[o.key] = known;
        }
      }
    }

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        centerTitle: true,
        title: Text(
          '${spec.name} 音质',
          style: TextStyle(color: colors.onSurface, fontSize: 17),
        ),
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded, color: colors.onSurface),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 40),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colors.surfaceContainer,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Row(
              children: [
                _platformIcon(spec),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        spec.name,
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '当前：${qualityLabelOf(current)} · 共 ${spec.options.length} 档',
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          for (final option in spec.options) ...[
            _QualityTile(
              option: option,
              selected: option.key == current,
              icon: _glyph[option.key] ?? Icons.music_note_rounded,
              sizeText: sizes[option.key] == null
                  ? ''
                  : formatAudioSize(sizes[option.key]!),
              onTap: () => _pick(context, option),
            ),
            const SizedBox(height: 8),
          ],
          const SizedBox(height: 6),
          Text(
            '所选档位会立即用于取流；平台没有该档位或没有权限时，会自动降级到可用档位。',
            style: TextStyle(
              color: colors.onSurfaceVariantSummary,
              fontSize: 11.5,
              height: 1.6,
            ),
          ),
        ],
      ),
    );
  }
}

class _QualityTile extends StatelessWidget {
  const _QualityTile({
    required this.option,
    required this.selected,
    required this.icon,
    required this.onTap,
    this.sizeText = '',
  });

  final QualityOption option;
  final bool selected;
  final IconData icon;
  final VoidCallback onTap;

  /// 该档位这首歌的文件大小（拿不到就是空串）。
  final String sizeText;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        decoration: BoxDecoration(
          color: selected
              ? colors.primary.withValues(alpha: 0.10)
              : colors.surfaceContainer,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected
                ? colors.primary.withValues(alpha: 0.45)
                : Colors.transparent,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected
                    ? colors.primary.withValues(alpha: 0.16)
                    : colors.surfaceContainerHighest,
              ),
              child: Icon(
                icon,
                size: 20,
                color: selected ? colors.primary : colors.onSurfaceVariantSummary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        option.title,
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  if (option.desc.isNotEmpty || sizeText.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      sizeText.isEmpty
                          ? option.desc
                          : (option.desc.isEmpty
                              ? sizeText
                              : '${option.desc} · $sizeText'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.onSurfaceVariantSummary,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (selected)
              Container(
                width: 22,
                height: 22,
                decoration: const BoxDecoration(
                  color: Color(0xFFFF3B30),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.check_rounded,
                  size: 15,
                  color: Colors.white,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
