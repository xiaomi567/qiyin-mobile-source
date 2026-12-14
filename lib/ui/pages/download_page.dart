import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../models/platform_quality.dart';
import '../../models/quality_catalog.dart';
import '../../services/download_service.dart';
import '../../services/download_settings.dart';
import '../widgets/page_bg.dart';
import '../widgets/platform_icon.dart';
import '../widgets/track_cover.dart';

/// 下载管理：保存位置 / 各平台下载音质 / 已下载歌曲（大小 + 音质）。
class DownloadPage extends StatefulWidget {
  const DownloadPage({super.key});

  @override
  State<DownloadPage> createState() => _DownloadPageState();
}

class _DownloadPageState extends State<DownloadPage> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // 插件加载 / 启停后音质目录会变（LX 脚本声明的档位不同），
    // 下载页实时跟着刷新，不用退出重进。
    QualityCatalog.instance.addListener(_onCatalogChanged);
  }

  @override
  void dispose() {
    QualityCatalog.instance.removeListener(_onCatalogChanged);
    super.dispose();
  }

  void _onCatalogChanged() {
    if (mounted) setState(() {});
  }

  String _sizeLabel(int bytes) {
    if (bytes <= 0) return '未知大小';
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  Future<void> _pickDir() async {
    final dir = await FilePicker.getDirectoryPath(dialogTitle: '选择下载文件夹');
    if (dir == null || dir.isEmpty) return;
    await DownloadSettings.instance.setDir(dir);
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('下载目录已改为 $dir')),
    );
  }

  Future<void> _resetDir() async {
    await DownloadSettings.instance.resetDir();
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已恢复系统下载目录')),
    );
  }

  Future<void> _pickQuality(PlatformQualitySpec spec) async {
    final settings = DownloadSettings.instance;
    final current = settings.qualityFor(spec.id);
    final colors = MiuixTheme.of(context).colors;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Row(
                children: [
                  Text(
                    '${spec.name} · 下载音质',
                    style: TextStyle(
                      color: colors.onSurface,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            for (final o in spec.options)
              InkWell(
                onTap: () => Navigator.of(ctx).pop(o.key),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              o.title,
                              style: TextStyle(
                                color: colors.onSurface,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            if (o.desc.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                o.desc,
                                style: TextStyle(
                                  color: colors.onSurfaceVariantSummary,
                                  fontSize: 11.5,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (o.key == current)
                        Icon(
                          Icons.check_circle_rounded,
                          size: 20,
                          color: colors.primary,
                        ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await settings.setQuality(spec.id, picked);
    setState(() {});
  }

  Future<void> _delete(Map<String, dynamic> entry) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除下载'),
        content: Text('确定删除「${entry['title']}」的本地文件吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    await DownloadService.instance.removeEntry(entry);
    if (!mounted) return;
    setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final ds = DownloadService.instance;
    final settings = DownloadSettings.instance;
    final entries = ds.downloaded;
    // 档位自动读取：内置平台表 + 已启用 LX / MusicFree 脚本声明的
    // qualitys（酷狗 7 档、QQ 8 档、网易云 / JOOX 7 档，含 hires /
    // flac24bit / atmos_plus / master），下载页与音质面板同一份。
    final specs = kPlatformQualities
        .where((s) => DownloadSettings.platforms.contains(s.id))
        .map(QualityCatalog.instance.specFor)
        .toList();

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        centerTitle: true,
        title: Text(
          '下载管理',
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
          _sectionTitle('保存位置', colors),
          MiuixCard(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                  child: Row(
                    children: [
                      Icon(
                        Icons.folder_outlined,
                        size: 22,
                        color: colors.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              settings.custom ? '自定义文件夹' : '系统下载文件夹',
                              style: TextStyle(
                                color: colors.onSurface,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              settings.custom
                                  ? settings.dir
                                  : DownloadSettings.defaultDirPath,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.onSurfaceVariantSummary,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: colors.dividerLine),
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: _busy ? null : _pickDir,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          child: Center(
                            child: Text(
                              '更改文件夹',
                              style: TextStyle(
                                color: colors.primary,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (settings.custom) ...[
                      Container(width: 1, height: 20, color: colors.dividerLine),
                      Expanded(
                        child: InkWell(
                          onTap: _busy ? null : _resetDir,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            child: Center(
                              child: Text(
                                '恢复默认',
                                style: TextStyle(
                                  color: colors.onSurfaceVariantSummary,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _sectionTitle('下载音质', colors),
          MiuixCard(
            child: Column(
              children: [
                for (var i = 0; i < specs.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: colors.dividerLine),
                  _qualityRow(specs[i], settings, colors),
                ],
              ],
            ),
          ),
          const SizedBox(height: 18),
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 4, bottom: 8),
            child: Row(
              children: [
                Text(
                  '已下载',
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${entries.length} 首 · ${_sizeLabel(ds.downloadedBytes)}',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          if (entries.isEmpty)
            MiuixCard(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 28),
                child: Column(
                  children: [
                    Icon(
                      Icons.download_done_rounded,
                      size: 34,
                      color: colors.outline,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '还没有下载的歌曲',
                      style: TextStyle(
                        color: colors.onSurfaceVariantSummary,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            MiuixCard(
              child: Column(
                children: [
                  for (var i = 0; i < entries.length; i++) ...[
                    if (i > 0) Divider(height: 1, color: colors.dividerLine),
                    _downloadedRow(entries[i], colors),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text, MiuixColors colors) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
    child: Text(
      text,
      style: TextStyle(
        color: colors.onSurface,
        fontSize: 15,
        fontWeight: FontWeight.w700,
      ),
    ),
  );

  Widget _qualityRow(
    PlatformQualitySpec spec,
    DownloadSettings settings,
    MiuixColors colors,
  ) {
    final current = settings.qualityFor(spec.id);
    final platform = detectPlatform([spec.name, spec.id]);
    return InkWell(
      onTap: () => _pickQuality(spec),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
        child: Row(
          children: [
            PlatformIcon(platform: platform, size: 32, showTile: false),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    spec.name,
                    style: TextStyle(
                      color: colors.onSurface,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '下载音质 · ${QualityCatalog.instance.labelOf(spec.id, current)}',
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: colors.onSurfaceVariantSummary,
            ),
          ],
        ),
      ),
    );
  }

  Widget _downloadedRow(Map<String, dynamic> m, MiuixColors colors) {
    final quality = '${m['quality'] ?? ''}';
    final size = (m['size'] as num?)?.toInt() ?? 0;
    final title = '${m['title'] ?? ''}';
    final artist = '${m['artist'] ?? ''}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 9, 8, 9),
      child: Row(
        children: [
          TrackCover(url: '${m['cover'] ?? ''}', size: 46, radius: 12),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        qualityLabelOf(quality),
                        style: TextStyle(
                          color: colors.primary,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        artist.isEmpty ? _sizeLabel(size) : '$artist · ${_sizeLabel(size)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _busy ? null : () => _delete(m),
            icon: Icon(
              Icons.delete_outline_rounded,
              size: 20,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
        ],
      ),
    );
  }
}
