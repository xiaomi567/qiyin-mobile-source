import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../platform/app_form.dart';
import 'license_service.dart';

/// 启动时引导加入 Q 群。
///
/// 规则：
///   · 已激活会员（含永久会员 / 顶级会员）不弹 —— 付费用户不再被打扰；
///   · 车机 / TV 不弹 —— 那两块屏的启动过程不该被对话框挡住；
///   · 「下次提醒」与「确认收到」都只是关掉本次弹窗，下次启动仍然会提醒；
///   · 「确认收到」只在本次运行内不再重复弹（防抖），不写本地标记。
class QqGroupPrompt {
  QqGroupPrompt._();

  static const String groupNumber = '854106605';

  /// 正在弹（防抖：会员校验回调可能连续触发两次）。
  static bool _showing = false;

  /// 本次运行内已点过「确认收到」：同一进程不再重复弹，
  /// 但下次冷启动会重新提醒（不落盘）。
  static bool _ackedThisRun = false;

  /// 首次启动时调用；不满足条件时静默返回。
  static Future<void> maybeShow(BuildContext context) async {
    if (_showing || _ackedThisRun) return;
    if (!context.mounted) return;

    // 已激活会员（永久会员 / 顶级会员）不再弹。
    // 注意不能用 premium：首次启动会自动领 1 天体验卡，那也是 activated，
    // 用它判断等于所有人都不弹。这里只认真正的会员等级。
    if (LicenseService.instance.member) return;

    final form = DeviceForm.current;
    if (form == AppForm.car || form == AppForm.tv) return;

    _showing = true;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _QqGroupDialog(
          onLater: () => Navigator.of(dialogContext).pop(),
          onAck: () {
            // 不写持久化标记：下次启动照样提醒，只在本次运行内不再弹。
            _ackedThisRun = true;
            if (dialogContext.mounted) Navigator.of(dialogContext).pop();
          },
        ),
      );
    } finally {
      _showing = false;
    }
  }
}

class _QqGroupDialog extends StatelessWidget {
  const _QqGroupDialog({required this.onLater, required this.onAck});

  final VoidCallback onLater;
  final VoidCallback onAck;

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(
      const ClipboardData(text: QqGroupPrompt.groupNumber),
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('群号已复制，去 QQ 粘贴搜索即可'),
          duration: Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final onBg = dark ? const Color(0xFFF2F2F6) : const Color(0xFF17171C);
    final sub = dark ? const Color(0xFF9A9AA6) : const Color(0xFF6E6E7A);
    return Dialog(
      backgroundColor: dark ? const Color(0xFF1C1C22) : Colors.white,
      insetPadding: const EdgeInsets.symmetric(horizontal: 28),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 24, 22, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Icon(
                Icons.forum_rounded,
                size: 28,
                color: colors.primary,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              '加入栖音音乐 Q 群',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: onBg,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '遇到播放问题、想加音源，或者想第一时间拿到新版本，都可以进群反馈。',
              textAlign: TextAlign.center,
              style: TextStyle(color: sub, fontSize: 13, height: 1.5),
            ),
            const SizedBox(height: 16),
            InkWell(
              onTap: () => _copy(context),
              borderRadius: BorderRadius.circular(14),
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: colors.primary.withValues(alpha: 0.22),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'QQ 群号',
                            style: TextStyle(
                              color: sub,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            QqGroupPrompt.groupNumber,
                            style: TextStyle(
                              color: colors.primary,
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.1,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.copy_rounded,
                      size: 18,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '点一下群号即可复制',
              style: TextStyle(color: sub, fontSize: 10.5),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 44,
                    child: TextButton(
                      onPressed: onLater,
                      style: TextButton.styleFrom(
                        foregroundColor: sub,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text(
                        '下次提醒',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: SizedBox(
                    height: 44,
                    child: FilledButton(
                      onPressed: onAck,
                      style: FilledButton.styleFrom(
                        backgroundColor: colors.primary,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text(
                        '确认收到',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
