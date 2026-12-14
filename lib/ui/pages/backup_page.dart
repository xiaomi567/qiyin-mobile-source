import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../plugins/plugin_manager.dart';
import '../../services/backup_service.dart';
import '../../services/library_store.dart';
import '../../services/settings_store.dart';
import '../widgets/page_bg.dart';

/// 数据备份与恢复：自动备份（每天一次 / 满 7 天自动清理）、
/// 立即备份、导出分享、从文件导入恢复。
class BackupPage extends StatefulWidget {
  const BackupPage({super.key});

  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  List<File> _backups = const [];
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final files = await BackupService.instance.autoBackups();
    if (!mounted) return;
    setState(() {
      _backups = files;
      _loading = false;
    });
  }

  Future<void> _backupNow() async {
    if (_busy) return;
    setState(() => _busy = true);
    final library = context.read<LibraryStore>();
    final settings = context.read<SettingsStore>();
    final file = await BackupService.instance.manualBackupNow(library, settings);
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          file == null
              ? '备份失败，请重试'
              : '已备份到新文件夹 ${file.parent.path.split('/').last}（点「导入恢复」会直接跳到这里）',
        ),
        duration: const Duration(seconds: 4),
      ),
    );
    await _refresh();
  }

  Future<void> _export() async {
    if (_busy) return;
    setState(() => _busy = true);
    final library = context.read<LibraryStore>();
    final settings = context.read<SettingsStore>();
    final file =
        await BackupService.instance.exportSnapshot(library, settings);
    if (!mounted) return;
    setState(() => _busy = false);
    if (file == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('导出失败，请重试')),
      );
      return;
    }
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          subject: '栖音音乐数据备份',
          title: '栖音音乐数据备份',
          text: '栖音音乐数据备份（收藏 / 最近播放 / 歌单（含云盘、汽水）/ 设置）',
        ),
      );
    } catch (e) {
      // 个别机型（小米 / HyperOS）分享通道不可用时，至少把文件路径告诉用户
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('分享失败，备份文件已保存在：${file.path}')),
      );
    }
  }

  Future<void> _import() async {
    if (_busy) return;
    final picked = await FilePicker.pickFile(
      dialogTitle: '选择备份文件',
      // 直接跳到「立即备份」生成的文件夹，不用手动一层层找
      initialDirectory: BackupService.instance.lastManualDir,
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    final path = picked?.path;
    if (path == null || !mounted) return;

    final data = await BackupService.instance.readSnapshotFile(path);
    if (!mounted) return;
    if (data == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('备份文件无效或已损坏')),
      );
      return;
    }

    final lib = (data['library'] as Map);
    int count(String key) {
      final list = lib[key];
      return list is List ? list.length : 0;
    }

    final extra = data['extraSheets'];
    int extraCount(String key) {
      final list = extra is Map ? extra[key] : null;
      return list is List ? list.length : 0;
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('恢复备份'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '将用备份中的数据覆盖当前音乐库、设置与音源插件：\n'
              '· 收藏 ${count('favorites')} 首\n'
              '· 最近播放 ${count('recent')} 首\n'
              '· 歌单 ${count('sheets')} 个\n'
              '· 云盘 / 网盘歌单 ${extraCount('cloud')} 个\n'
              '· 汽水歌单 ${extraCount('qishui')} 个\n'
              '此操作不可撤销。',
              style: const TextStyle(fontSize: 13, height: 1.6),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _busy = true);
    final library = context.read<LibraryStore>();
    final settings = context.read<SettingsStore>();
    final done = await BackupService.instance
        .applySnapshot(data, library, settings);
    if (!mounted) return;
    setState(() => _busy = false);
    _refreshPlugins(settings);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(done ? '恢复完成，音源插件重启后生效' : '备份中没有可恢复的数据')),
    );
  }

  /// 恢复的设置里若含汽水 sessionid，需要重建插件才会生效。
  void _refreshPlugins(SettingsStore settings) {
    try {
      if (settings.qishuiSessionId.isNotEmpty) {
        unawaited(
          context
              .read<PluginManager>()
              .updateQishuiSession(settings.qishuiSessionId),
        );
      }
    } catch (_) {}
  }

  Future<void> _restoreFrom(File file) async {
    final data = await BackupService.instance.readSnapshotFile(file.path);
    if (!mounted) return;
    if (data == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('备份文件无效或已损坏')),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('恢复备份'),
        content: Text(
          '将用 ${file.path.split('/').last} 中的数据覆盖当前音乐库与设置，'
          '此操作不可撤销。',
          style: const TextStyle(fontSize: 13, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _busy = true);
    final library = context.read<LibraryStore>();
    final settings = context.read<SettingsStore>();
    final done =
        await BackupService.instance.applySnapshot(data, library, settings);
    if (!mounted) return;
    setState(() => _busy = false);
    _refreshPlugins(settings);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(done ? '恢复完成，音源插件重启后生效' : '备份中没有可恢复的数据')),
    );
  }

  Future<void> _delete(File file) async {
    await BackupService.instance.deleteAutoBackup(file);
    await _refresh();
  }

  String _fileSize(File file) {
    try {
      final bytes = file.lengthSync();
      if (bytes < 1024) return '$bytes B';
      if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    } catch (_) {
      return '';
    }
  }

  String _fileTime(File file) {
    try {
      final t = file.lastModifiedSync();
      return '${t.year}-${_pad(t.month)}-${_pad(t.day)} '
          '${_pad(t.hour)}:${_pad(t.minute)}';
    } catch (_) {
      return '';
    }
  }

  String _pad(int n) => n.toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsStore>();
    final colors = MiuixTheme.of(context).colors;
    final last = BackupService.instance.lastAutoBackupAt;

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded, color: colors.onSurface),
        ),
        title: Text(
          '数据备份与恢复',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 40),
        children: [
          MiuixCard(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: MiuixText(
                          '自动备份',
                          style: MiuixTheme.of(context).textStyles.body1,
                        ),
                      ),
                      Switch(
                        value: settings.autoBackup,
                        activeThumbColor: colors.primary,
                        onChanged: (v) => settings.setAutoBackup(v),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  MiuixText(
                    last == null
                        ? '开启后每天自动备份一次，旧数据满 7 天自动清理。'
                        : '上次备份：${last.year}-${_pad(last.month)}-'
                            '${_pad(last.day)} ${_pad(last.hour)}:${_pad(last.minute)}',
                    style: MiuixTheme.of(context).textStyles.footnote2,
                    color: colors.onSurfaceVariantSummary,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: MiuixButton(
                  onPressed: _busy ? null : _backupNow,
                  child: const Text('立即备份'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: MiuixButton(
                  onPressed: _busy ? null : _export,
                  child: const Text('导出备份'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: MiuixButton(
                  onPressed: _busy ? null : _import,
                  child: const Text('导入恢复'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '导出后会弹出系统分享面板，可发送到微信 / QQ / 网盘保存；'
            '备份内容：收藏 / 最近播放 / 歌单 / 设置 / 音源插件（含导入的落雪源、MusicFree 源与音源顺序）。\n'
            '导入时选择此前导出的 .json 文件即可完整恢复；音源插件恢复后需重启应用生效。',
            style: TextStyle(
              color: colors.onSurfaceVariantSummary,
              fontSize: 11.5,
              height: 1.6,
            ),
          ),
          const SizedBox(height: 18),
          MiuixSmallTitle('本地备份（保留 7 天）'),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else if (_backups.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                '暂无本地备份',
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary,
                  fontSize: 12.5,
                ),
              ),
            )
          else
            ..._backups.map(
              (file) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: MiuixCard(
                  onPressed: _busy ? null : () => _restoreFrom(file),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.restore_page_outlined,
                          size: 20,
                          color: colors.onSurfaceVariantSummary,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                file.path.split('/').last,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: colors.onSurface,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                '${_fileTime(file)}  ·  ${_fileSize(file)}'
                                '  ·  点击恢复',
                                style: TextStyle(
                                  color: colors.onSurfaceVariantSummary,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: () => _delete(file),
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 18,
                            color: colors.onSurfaceVariantActions,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
