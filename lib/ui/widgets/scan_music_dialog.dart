import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../services/local_music_service.dart';

/// 「扫描音乐」面板：实时列出正在扫描到的文件名，扫完切成结果卡。
///
/// 扫描是边扫边显示的（不是转圈），用户能直接看到命中了哪些文件；
/// 结束后换成一张「完成扫描」结果卡：总数 + 新增 / 更新 / 删除，
/// 扫完就知道发生了什么，不用再靠猜。
class ScanMusicDialog extends StatefulWidget {
  const ScanMusicDialog({
    super.key,
    required this.names,
    required this.done,
    required this.start,
    required this.onClose,
  });

  final ValueNotifier<List<String>> names;
  final ValueNotifier<bool> done;
  final DateTime start;
  final VoidCallback onClose;

  @override
  State<ScanMusicDialog> createState() => _ScanMusicDialogState();
}

class _ScanMusicDialogState extends State<ScanMusicDialog> {
  final ScrollController _ctrl = ScrollController();
  LocalScanStats? _stats;

  @override
  void initState() {
    super.initState();
    widget.names.addListener(_follow);
    widget.done.addListener(_grabStats);
    if (widget.done.value) _grabStats();
  }

  @override
  void dispose() {
    widget.names.removeListener(_follow);
    widget.done.removeListener(_grabStats);
    _ctrl.dispose();
    super.dispose();
  }

  void _grabStats() {
    if (!widget.done.value) return;
    final s = LocalMusicService.instance.lastScan;
    if (s != null && mounted) setState(() => _stats = s);
  }

  void _follow() {
    // 自动跟到底部，扫描过程能看到列表在往下走
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_ctrl.hasClients) return;
      _ctrl.jumpTo(_ctrl.position.maxScrollExtent);
    });
  }

  /// 完成后的结果卡（浅灰圆角 + 蓝色勾，共扫描 / 新增 / 更新 / 删除）。
  Widget _resultCard(MiuixColors colors, int fallbackTotal) {
    final s = _stats;
    final total = s?.total ?? fallbackTotal;
    final added = s?.added ?? total;
    final updated = s?.updated ?? 0;
    final removed = s?.removed ?? 0;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF24242B) : const Color(0xFFEFEDF6),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: const BoxDecoration(
                  color: Color(0xFF3B5BDB),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.check_rounded,
                  size: 15,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 9),
              Text(
                '完成扫描',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: colors.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '共扫描 $total 首歌曲',
            style: TextStyle(
              fontSize: 14.5,
              height: 1.45,
              color: colors.onSurface.withValues(alpha: 0.88),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '新增 $added 首 · 更新 $updated 首 · 删除 $removed 首',
            style: TextStyle(
              fontSize: 13,
              height: 1.45,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return PopScope(
      // 扫描没结束不允许返回，避免半截数据
      canPop: false,
      child: Dialog(
        backgroundColor: colors.surface,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 60),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(26),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420, maxHeight: 620),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 16),
            child: ValueListenableBuilder<bool>(
              valueListenable: widget.done,
              builder: (_, done, __) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      done ? '扫描完成' : '扫描音乐',
                      style: TextStyle(
                        fontSize: 23,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        color: colors.onSurface,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      done ? '本机曲库已是最新' : '正在读取本机音频文件',
                      style: TextStyle(
                        fontSize: 13.5,
                        color: colors.onSurfaceVariantSummary,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Flexible(
                      child: ValueListenableBuilder<List<String>>(
                        valueListenable: widget.names,
                        builder: (_, names, ___) {
                          if (done) {
                            return SingleChildScrollView(
                              child: _resultCard(colors, names.length),
                            );
                          }
                          if (names.isEmpty) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 26),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  SizedBox(
                                    width: 15,
                                    height: 15,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: colors.onSurfaceVariantSummary,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Text(
                                    '正在扫描…',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      color: colors.onSurfaceVariantSummary,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }
                          return Scrollbar(
                            controller: _ctrl,
                            thumbVisibility: true,
                            child: ListView.builder(
                              controller: _ctrl,
                              padding: EdgeInsets.zero,
                              itemCount: names.length,
                              itemBuilder: (_, i) => Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 3,
                                ),
                                child: Text(
                                  names[i],
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    height: 1.45,
                                    color: colors.onSurface.withValues(
                                      alpha: 0.88,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 14),
                    ValueListenableBuilder<bool>(
                      valueListenable: widget.done,
                      builder: (_, doneNow, ___) =>
                          ValueListenableBuilder<List<String>>(
                            valueListenable: widget.names,
                            builder: (_, names, ____) {
                              final total = _stats?.total ?? names.length;
                              return SizedBox(
                                height: 50,
                                child: FilledButton(
                                  onPressed: doneNow ? widget.onClose : null,
                                  style: FilledButton.styleFrom(
                                    backgroundColor: colors.primary,
                                    disabledBackgroundColor: colors.onSurface
                                        .withValues(alpha: 0.07),
                                    disabledForegroundColor:
                                        colors.onSurfaceVariantSummary,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(15),
                                    ),
                                  ),
                                  child: Text(
                                    doneNow ? '完成（$total 首）' : '扫描中（共 $total 首）',
                                    style: const TextStyle(
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
