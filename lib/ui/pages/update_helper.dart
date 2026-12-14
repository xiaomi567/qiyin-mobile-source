import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/app_config.dart';
import '../../services/platform_service.dart';
import '../../services/settings_store.dart';
import '../../services/update_service.dart';

/// 同一版本的更新提醒节流：24 小时内只弹一次，跨重启保留。
const String kUpdatePromptVersionKey = 'update.prompt_version';
const String kUpdatePromptAtKey = 'update.prompt_at';

/// 这个版本是否还该弹提醒（换版本立刻弹，同版本 24 小时内只弹一次）。
Future<bool> shouldPromptUpdate(int versionCode) async {
  if (versionCode <= 0) return false;
  try {
    final prefs = await SharedPreferences.getInstance();
    if ((prefs.getInt(kUpdatePromptVersionKey) ?? 0) != versionCode) return true;
    final at = prefs.getInt(kUpdatePromptAtKey) ?? 0;
    final gap = DateTime.now().millisecondsSinceEpoch - at;
    return gap > const Duration(hours: 24).inMilliseconds;
  } catch (_) {
    return true;
  }
}

/// 记录「这个版本已经提醒过」，避免冷启动反复弹。
Future<void> markUpdatePrompted(int versionCode) async {
  if (versionCode <= 0) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(kUpdatePromptVersionKey, versionCode);
    await prefs.setInt(
      kUpdatePromptAtKey,
      DateTime.now().millisecondsSinceEpoch,
    );
  } catch (_) {}
}

/// 检查更新并弹窗。抽成共享函数，供「更多 / 社区」等页面的「关于」卡片复用。
Future<void> checkAppUpdate(BuildContext context) async {
  // APK 更新通道已关闭：手动点「检查更新」也只给一句说明，不再请求更新源。
  if (!AppConfig.apkUpdateEnabled) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('当前版本已关闭 APK 更新推送，请自行安装新版安装包')),
    );
    return;
  }
  final settings = context.read<SettingsStore>();
  final service = context.read<UpdateService>();
  final messenger = ScaffoldMessenger.of(context);

  var endpoint = settings.updateUrl.trim();
  if (endpoint.isEmpty) endpoint = AppConfig.updateUrl.trim();

  if (endpoint.isEmpty) {
    final controller = TextEditingController(text: 'https://');
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('设置更新地址'),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(
            hintText: '发布页或 JSON 地址',
            hintStyle: TextStyle(fontSize: 12),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('保存并检查'),
          ),
        ],
      ),
    );
    if (value == null || value.isEmpty || !context.mounted) return;
    await settings.setUpdateUrl(value);
    endpoint = value;
  }

  try {
    final info = await service.checkAll([AppConfig.updateEndpoint, endpoint]);
    if (!context.mounted) return;
    if (info == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('更新信息解析失败，请检查地址')),
      );
      return;
    }
    if (!info.hasNewer && !info.blocked) {
      // 已是最新版本（含 1.36）：直接提示已最新，不再弹全版本推送通知。
      messenger.showSnackBar(
        SnackBar(
          content: Text('已是最新版本 ${AppConfig.versionName}'),
        ),
      );
      return;
    }
    if (!context.mounted) return;
    showUpdateDialog(context, info);
  } catch (e) {
    if (!context.mounted) return;
    messenger.showSnackBar(SnackBar(content: Text('检查更新失败：$e')));
  }
}

/// 更新 / 推送通知弹窗（自动检测与手动检查共用）。
///
/// 版式对齐「发现新版本」卡片：白色大圆角、左上标题、圆点列表、
/// 蓝色下载直链、右下角「稍后 / 立即更新」。
///
/// [broadcast] 为 true 且本地已是最新版本时，按「更新通知」展示。
///
/// [onLater] 点「稍后」时调用（弹窗关闭后执行，不依赖 context）。
/// [onUpdate] 点「立即更新」时调用。
Future<void> showUpdateDialog(
  BuildContext context,
  UpdateInfo info, {
  bool broadcast = false,
  Future<void> Function()? onLater,
  Future<void> Function()? onUpdate,
}) {
  final messenger = ScaffoldMessenger.of(context);
  final title = info.blocked
      ? '当前版本已停用'
      : (info.hasNewer ? '发现新版本 ${info.versionName}' : '更新通知');
  final canLater = !info.force && !info.blocked;
  return showDialog<void>(
    context: context,
    barrierDismissible: canLater,
    barrierColor: const Color(0x8A000000),
    builder: (dialogContext) => PopScope(
      canPop: canLater,
      child: Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 46),
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(dialogContext).size.height * 0.72,
          ),
          decoration: BoxDecoration(
            color: const Color(0xFFFDFDFD),
            borderRadius: BorderRadius.circular(28),
            boxShadow: const [
              BoxShadow(
                color: Color(0x30000000),
                blurRadius: 30,
                offset: Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 23,
                    height: 1.25,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF111111),
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 0, 22, 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (info.blocked)
                        _UpdateNoteRow(
                          text: '旧版本已停用，更新到最新版后才能继续使用。',
                        )
                      else if (info.force)
                        _UpdateNoteRow(
                          text: '发现新版本 ${info.versionName}，需要更新后才能继续使用。',
                        )
                      else if (broadcast && !info.hasNewer)
                        const _UpdateNoteRow(
                          text: '当前已是最新版本，可重新下载安装或分享给好友。',
                        ),
                      if (info.notice.isNotEmpty)
                        _UpdateNoteRow(text: info.notice),
                      for (final note in info.notes) _UpdateNoteRow(text: note),
                      if (info.url.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        _UpdateLink(
                          url: info.url,
                          onTap: () => _openDownload(context, info.url),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (canLater)
                      _UpdateAction(
                        label: '稍后',
                        onTap: () {
                          Navigator.of(dialogContext).pop();
                          final later = onLater;
                          if (later != null) unawaited(later());
                        },
                      ),
                    const SizedBox(width: 6),
                    _UpdateAction(
                      label: info.hasNewer ? '立即更新' : '重新下载',
                      bold: true,
                      onTap: () async {
                        Navigator.of(dialogContext).pop();
                        final done = onUpdate;
                        if (done != null) unawaited(done());
                        if (info.url.isEmpty) {
                          messenger.showSnackBar(
                            const SnackBar(content: Text('还没有下载地址，稍后再试')),
                          );
                          return;
                        }
                        final ok = await PlatformService.openUrl(info.url);
                        if (!ok) {
                          await Clipboard.setData(
                            ClipboardData(text: info.url),
                          );
                          messenger.showSnackBar(
                            const SnackBar(
                              content: Text('无法唤起浏览器，下载地址已复制'),
                            ),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Future<void> _openDownload(BuildContext context, String url) async {
  final ok = await PlatformService.openUrl(url);
  if (ok) return;
  await Clipboard.setData(ClipboardData(text: url));
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(content: Text('无法唤起浏览器，下载地址已复制')),
  );
}

/// 更新条目：圆点 + 自动识别 `**重点**` 加粗。
class _UpdateNoteRow extends StatelessWidget {
  const _UpdateNoteRow({required this.text});

  final String text;

  static final RegExp _bold = RegExp(r'\*\*(.+?)\*\*');

  List<TextSpan> _spans() {
    const base = TextStyle(
      fontSize: 13.5,
      height: 1.58,
      color: Color(0xFF70707A),
    );
    const strong = TextStyle(
      fontSize: 13.5,
      height: 1.58,
      color: Color(0xFF2B2B31),
      fontWeight: FontWeight.w600,
    );
    final out = <TextSpan>[];
    var index = 0;
    for (final m in _bold.allMatches(text)) {
      if (m.start > index) {
        out.add(TextSpan(text: text.substring(index, m.start), style: base));
      }
      out.add(TextSpan(text: m.group(1), style: strong));
      index = m.end;
    }
    if (index < text.length) {
      out.add(TextSpan(text: text.substring(index), style: base));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 0.5, right: 7),
            child: Text(
              '·',
              style: TextStyle(
                fontSize: 16,
                height: 1.5,
                color: Color(0xFF8A8A8E),
              ),
            ),
          ),
          Expanded(child: Text.rich(TextSpan(children: _spans()))),
        ],
      ),
    );
  }
}

/// 蓝色下载直链：点一下唤起浏览器，长按复制。
class _UpdateLink extends StatelessWidget {
  const _UpdateLink({required this.url, required this.onTap});

  final String url;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      onLongPress: () async {
        await Clipboard.setData(ClipboardData(text: url));
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('下载地址已复制')),
        );
      },
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text(
          url,
          style: const TextStyle(
            fontSize: 13,
            height: 1.5,
            color: Color(0xFF2F6BFF),
          ),
        ),
      ),
    );
  }
}

/// 底部文字按钮：与截图一致，纯文字、蓝色、无背景。
class _UpdateAction extends StatelessWidget {
  const _UpdateAction({
    required this.label,
    required this.onTap,
    this.bold = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 15,
            fontWeight: bold ? FontWeight.w600 : FontWeight.w500,
            color: const Color(0xFF2F6BFF),
          ),
        ),
      ),
    );
  }
}
