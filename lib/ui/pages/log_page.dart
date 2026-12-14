import 'dart:async';

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:share_plus/share_plus.dart';

import '../../services/log_service.dart';
import '../widgets/page_bg.dart';
import 'player_page.dart';

/// 日志页：查看 / 导出 / 清空本地日志。
/// 启动时若检测到上次崩溃，会在顶部提示。
class LogPage extends StatefulWidget {
  const LogPage({super.key});

  @override
  State<LogPage> createState() => _LogPageState();
}

class _LogPageState extends State<LogPage> {
  List<File> _files = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final files = await LogService.instance.logFiles();
    if (!mounted) return;
    setState(() {
      _files = files;
      _loading = false;
    });
  }

  Future<void> _export() async {
    // 顺带上传一份到服务端，方便远程排查（失败静默）
    unawaited(LogService.instance.upload());
    final file = await LogService.instance.exportFile();
    if (!mounted) return;
    if (file == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('导出失败，请重试')),
      );
      return;
    }
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        subject: '栖音音乐日志',
        title: '栖音音乐日志',
        text: '栖音音乐运行日志（崩溃 / 异常记录）',
      ),
    );
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空日志'),
        content: const Text('将删除全部本地日志文件，确定吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await LogService.instance.clear();
    await _refresh();
  }

  Future<void> _view(File file) async {
    final content = await file.readAsString();
    if (!mounted) return;
    Navigator.of(context).push(
      appleRoute(_LogViewPage(
          title: file.path.split('/').last,
          content: content,
        )),
    );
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
    final colors = MiuixTheme.of(context).colors;
    final crash = LogService.instance.lastCrash;
    final crashAt = LogService.instance.lastCrashAt;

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
          '日志',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        actions: [
          IconButton(
            onPressed: _clear,
            tooltip: '清空',
            icon: Icon(
              Icons.delete_sweep_outlined,
              color: colors.onSurfaceVariantActions,
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 40),
        children: [
          if (crash != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: MiuixCard(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.warning_amber_rounded,
                            size: 18,
                            color: Color(0xFFFF8A80),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '检测到上次崩溃',
                            style: TextStyle(
                              color: colors.onSurface,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '${crashAt == null ? '' : '${_pad(crashAt.month)}-${_pad(crashAt.day)} '
                            '${_pad(crashAt.hour)}:${_pad(crashAt.minute)}  '}$crash',
                        maxLines: 6,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 11.5,
                          height: 1.6,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '可导出日志反馈给开发者协助排查。',
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          MiuixCard(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: MiuixText(
                      '软件崩溃、闪退时自动收集日志，'
                      '可在维护排障时导出反馈。',
                      style: MiuixTheme.of(context).textStyles.footnote2,
                      color: colors.onSurfaceVariantSummary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  MiuixButton(
                    onPressed: _export,
                    child: const Text('导出日志'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),
          MiuixSmallTitle('日志文件'),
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
          else if (_files.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                '暂无日志',
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary,
                  fontSize: 12.5,
                ),
              ),
            )
          else
            ..._files.map(
              (file) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: MiuixCard(
                  onPressed: () => _view(file),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.description_outlined,
                          size: 20,
                          color: colors.onSurfaceVariantSummary,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            '${file.path.split('/').last}  ·  ${_fileTime(file)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.onSurface,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          color: colors.onSurfaceVariantActions,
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

class _LogViewPage extends StatelessWidget {
  const _LogViewPage({required this.title, required this.content});

  final String title;
  final String content;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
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
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: colors.onSurface, fontSize: 16),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: SelectableText(
          content,
          style: TextStyle(
            color: colors.onSurfaceVariantSummary,
            fontSize: 11,
            height: 1.6,
            fontFamily: 'monospace',
          ),
        ),
      ),
    );
  }
}
