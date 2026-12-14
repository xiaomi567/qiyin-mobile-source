import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../plugins/plugin_manager.dart';

/// 批量导入时选中的一个本地文件。
///
/// [code] 为已读出的脚本全文；读取失败 / 内容为空时置 null 并把原因放进
/// [error]，这样对话框不必再碰文件 IO（手机上是内容 URI，失败点最好只在
/// 一处，便于把错误原文直接展示给用户）。
class BatchSourceFile {
  const BatchSourceFile({required this.name, this.code, this.error});

  final String name;
  final String? code;
  final String? error;
}

enum _RowState { pending, running, ok, fail, skipped }

class _BatchRow {
  _BatchRow(this.name, {this.code, this.error});

  final String name;
  final String? code;
  final String? error;
  _RowState state = _RowState.pending;
  String message = '';
}

/// 批量导入本地音源（长按「本地导入」触发）。
///
/// 逐个调用 [PluginManager.importPlugin]：LX 脚本会各自成为独立音源，
/// MusicFree 插件按内置 / 自定义规则合并，和单文件导入行为完全一致。
/// 串行执行是必要的——每个 LX 脚本都要起一次沙箱，并发会把手机拖死。
Future<void> showPluginBatchImport(
  BuildContext context, {
  required List<BatchSourceFile> files,
  required PluginManager manager,
}) {
  if (files.isEmpty) return Future<void>.value();
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _BatchImportDialog(files: files, manager: manager),
  );
}

class _BatchImportDialog extends StatefulWidget {
  const _BatchImportDialog({required this.files, required this.manager});

  final List<BatchSourceFile> files;
  final PluginManager manager;

  @override
  State<_BatchImportDialog> createState() => _BatchImportDialogState();
}

class _BatchImportDialogState extends State<_BatchImportDialog> {
  late final List<_BatchRow> _rows = widget.files
      .map((f) => _BatchRow(f.name, code: f.code, error: f.error))
      .toList();
  bool _finished = false;
  bool _canceled = false;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    for (final row in _rows) {
      if (!mounted || _canceled) return;
      if (row.code == null || row.code!.trim().isEmpty) {
        setState(() {
          row.state = _RowState.skipped;
          row.message = row.error ?? '文件内容为空';
        });
        continue;
      }
      setState(() => row.state = _RowState.running);
      try {
        final message = await widget.manager.importPlugin(row.code!);
        if (!mounted) return;
        setState(() {
          row.state = _RowState.ok;
          row.message = message;
        });
      } catch (e) {
        if (!mounted) return;
        setState(() {
          row.state = _RowState.fail;
          row.message = '$e'.replaceFirst('Exception: ', '');
        });
      }
    }
    if (!mounted) return;
    setState(() => _finished = true);
  }

  int get _okCount => _rows.where((r) => r.state == _RowState.ok).length;
  int get _failCount =>
      _rows.where((r) => r.state == _RowState.fail).length +
      _rows.where((r) => r.state == _RowState.skipped).length;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final total = _rows.length;
    final summary = _finished
        ? '成功 $_okCount 个${_failCount > 0 ? ' · 失败 $_failCount 个' : ''}'
        : (_canceled ? '已停止' : '正在导入 ${_okCount + _failCount + 1}/$total');
    return Dialog(
      backgroundColor: colors.surfaceContainer,
      insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 40),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440, maxHeight: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.library_add_rounded,
                    size: 20,
                    color: colors.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '批量导入音源',
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    '$total 个文件',
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                summary,
                style: TextStyle(
                  color: _failCount > 0 && _finished
                      ? colors.primary
                      : colors.onSurfaceVariantSummary,
                  fontSize: 12,
                ),
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                itemCount: _rows.length,
                itemBuilder: (context, index) {
                  final row = _rows[index];
                  return _RowTile(row: row, colors: colors);
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  if (!_finished)
                    TextButton(
                      onPressed: () {
                        _canceled = true;
                        setState(() {});
                      },
                      child: const Text('停止'),
                    ),
                  TextButton(
                    onPressed: _finished
                        ? () => Navigator.of(context).pop()
                        : (_canceled
                              ? () => Navigator.of(context).pop()
                              : null),
                    child: Text(_finished ? '完成' : '导入中…'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RowTile extends StatelessWidget {
  const _RowTile({required this.row, required this.colors});

  final _BatchRow row;
  final MiuixColors colors;

  @override
  Widget build(BuildContext context) {
    final Widget leading;
    switch (row.state) {
      case _RowState.running:
        leading = SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2, color: colors.primary),
        );
        break;
      case _RowState.ok:
        leading = const Icon(
          Icons.check_circle_rounded,
          size: 17,
          color: Color(0xFF3FBF9F),
        );
        break;
      case _RowState.fail:
        leading = Icon(Icons.error_outline_rounded, size: 17, color: colors.error);
        break;
      case _RowState.skipped:
        leading = Icon(
          Icons.remove_circle_outline_rounded,
          size: 17,
          color: colors.onSurfaceVariantSummary,
        );
        break;
      case _RowState.pending:
        leading = Icon(
          Icons.schedule_rounded,
          size: 16,
          color: colors.onSurfaceVariantSummary,
        );
        break;
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: leading,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  row.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (row.message.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      row.message,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: row.state == _RowState.fail ||
                                row.state == _RowState.skipped
                            ? colors.error
                            : colors.onSurfaceVariantSummary,
                        fontSize: 11,
                        height: 1.35,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
