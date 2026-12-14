import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_config.dart';
import '../../services/license_service.dart';
import '../pages/sponsor_shop_page.dart';
import 'activate_success.dart';

/// 激活后解锁的功能清单（试用结束 / 领取 / 购买弹窗统一文案）。
const String kPremiumBenefits =
    '全播放页皮肤 · 横屏播放皮肤 · 调音Pro · 音频输出 · '
    '歌单同步 · 网盘歌单 · 云盘歌单……亮点很多';

/// 价格档位文案。
const String kPremiumPricing =
    '基础永久版 25r｜顶级永久版 66r（含全部音源 + 优先处理特权）';

/// 分支版本提示。
const String kPremiumOtherForms = '另有 TV版 / 车机版 / 平板版，请进群咨询';

/// 未激活卡密时的功能门禁。
///
/// 用法：
/// ```dart
/// onTap: () async {
///   if (!await ensurePremium(context, '下载歌曲')) return;
///   showDownloadSheet(context, track);
/// }
/// ```
/// 返回 true 表示已激活、可以继续；false 表示未激活，已经弹过提示。
/// 未激活时这些入口本来就不会展示，这里只作为兜底拦截。
Future<bool> ensurePremium(BuildContext context, String feature) async {
  if (LicenseService.instance.premium) return true;
  if (!context.mounted) return false;
  await showPremiumDialog(context, feature: feature);
  return false;
}

/// 未激活 / 到期提示：说明「XX 需要激活」，并直接给输入框，输完即可解锁。
Future<void> showPremiumDialog(
  BuildContext context, {
  String? feature,
  bool expired = false,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (_) => _PremiumDialog(feature: feature, expired: expired),
  );
}

class _PremiumDialog extends StatefulWidget {
  const _PremiumDialog({this.feature, this.expired = false});

  final String? feature;
  final bool expired;

  @override
  State<_PremiumDialog> createState() => _PremiumDialogState();
}

class _PremiumDialogState extends State<_PremiumDialog> {
  final _controller = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 打开 App 内嵌的赞助页（不跳外部浏览器）。
  /// 弹窗覆盖在上层且用 rootNavigator，push 时也用 rootNavigator，
  /// 这样赞助页压在弹窗之上，返回后弹窗仍在。
  Future<void> _openSponsor() async {
    if (!mounted) return;
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute<void>(builder: (_) => const SponsorShopPage()),
    );
  }

  Future<void> _submit() async {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      setState(() => _error = '请输入卡密');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final ok = await LicenseService.instance.activate(text);
    if (!mounted) return;
    if (ok) {
      final nav = Navigator.of(context, rootNavigator: true);
      nav.pop();
      // 用 navigator 的 context：弹窗自己 pop 掉之后它已经 unmounted，
      // 拿弹窗 context 再 showDialog 会静默失败（表现就是「没有欢迎弹窗」）。
      await showActivateSuccess(nav.context);
      return;
    }
    setState(() {
      _busy = false;
      _error = LicenseService.instance.error ?? '激活失败，请检查卡密';
    });
  }

  /// 解绑本机：把设备从卡密上摘掉，管理页同步显示未绑定。
  Future<void> _unbind() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('解绑本机'),
        content: const Text(
          '解绑后这张卡密会与本机脱钩，可以拿去激活新设备；'
          '本机会回到未激活状态。解绑会同步到卡密管理网页。\n\n'
          '如果只是想换一张卡密，不用解绑，直接在上面输入新卡密即可。',
          style: TextStyle(fontSize: 13, height: 1.6),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认解绑'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() => _busy = true);
    final ok = await LicenseService.instance.unbind();
    if (!mounted) return;
    setState(() => _busy = false);
    final msg = ok
        ? '已解绑本机，卡密可给新设备使用（管理页已同步）'
        : (LicenseService.instance.error ?? '解绑失败，请稍后重试');
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    if (ok) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final card = dark ? const Color(0xFF1B1B22) : Colors.white;
    final fg = dark ? Colors.white : const Color(0xFF1B1B1F);
    final sub = dark ? Colors.white60 : const Color(0xFF8A8A90);
    final blue = Theme.of(context).colorScheme.primary;
    final feature = widget.feature;

    return Dialog(
      backgroundColor: card,
      insetPadding: const EdgeInsets.symmetric(horizontal: 28),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 24, 22, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF5B9CFF), Color(0xFF8A6BFF)],
                    ),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: const Icon(
                    Icons.lock_outline_rounded,
                    size: 19,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Text(
                    widget.expired
                        ? '体验卡已到期'
                        : (feature == null ? '激活卡密' : '「$feature」需要激活'),
                    style: TextStyle(
                      color: fg,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              widget.expired
                  ? '到期后仍可继续使用默认功能，激活后解锁：\n$kPremiumBenefits'
                  : '输入卡密后可解锁：\n$kPremiumBenefits',
              style: TextStyle(color: sub, fontSize: 12, height: 1.55),
            ),
            // 基础永久赞助：一次赞助，永久解锁全权益。点击在 App 内打开赞助页。
            const SizedBox(height: 12),
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: _busy ? null : _openSponsor,
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    gradient: LinearGradient(
                      colors: dark
                          ? const [Color(0xFF2A2140), Color(0xFF1E2A44)]
                          : const [Color(0xFFFFF4E2), Color(0xFFF3E9FF)],
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                    ),
                    border: Border.all(
                      color: const Color(0xFFB8862B).withOpacity(0.55),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        alignment: Alignment.center,
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            colors: [Color(0xFFFFB74D), Color(0xFFFF7043)],
                          ),
                          borderRadius: BorderRadius.all(Radius.circular(11)),
                        ),
                        child: const Icon(
                          Icons.workspace_premium_rounded,
                          size: 20,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  '基础永久赞助',
                                  style: TextStyle(
                                    color: fg,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFE0353A),
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                  child: const Text(
                                    '¥19.9',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '一次赞助，永久解锁全权益',
                              style: TextStyle(color: sub, fontSize: 11.5),
                            ),
                            Text(
                              '永久一次赞助，后续版本更新',
                              style: TextStyle(color: sub, fontSize: 11),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: sub,
                        size: 20,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _controller,
              autofocus: true,
              enabled: !_busy,
              keyboardType: TextInputType.number,
              style: TextStyle(color: fg, fontSize: 15, letterSpacing: 1.2),
              decoration: InputDecoration(
                hintText: '请输入 12 位数字卡密',
                hintStyle: TextStyle(
                  color: sub,
                  fontSize: 13,
                  letterSpacing: 0,
                ),
                filled: true,
                fillColor: dark
                    ? const Color(0xFF23232B)
                    : const Color(0xFFF4F5F8),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 13,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(13),
                  borderSide: BorderSide.none,
                ),
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 9),
              Text(
                _error!,
                style: const TextStyle(color: Color(0xFFE0353A), fontSize: 12),
              ),
            ],
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _busy
                    ? null
                    : () async {
                        await Clipboard.setData(
                          const ClipboardData(text: AppConfig.activateGroupNo),
                        );
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              '群号 ${AppConfig.activateGroupNo} 已复制，打开 QQ 加群激活',
                            ),
                            duration: const Duration(seconds: 4),
                          ),
                        );
                      },
                icon: Icon(Icons.groups_rounded, size: 17, color: blue),
                label: Text(
                  '加 Q 群 ${AppConfig.activateGroupNo} 激活 / 续费',
                  style: TextStyle(color: blue, fontSize: 12.5),
                ),
              ),
            ),
            // 解绑入口必须在**用户能看到的激活弹窗里**（以前只放在整页
            // 激活页，大家在「体验卡到期 / 门禁」弹窗里根本找不到）。
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _busy ? null : _unbind,
                icon: Icon(Icons.link_off_rounded, size: 16, color: sub),
                label: Text(
                  '解绑本机（同步到卡密管理）',
                  style: TextStyle(color: sub, fontSize: 12),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: _busy ? null : () => Navigator.of(context).pop(),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                    child: Text(
                      '稍后再说',
                      style: TextStyle(color: sub, fontSize: 14),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: FilledButton(
                    onPressed: _busy ? null : _submit,
                    style: FilledButton.styleFrom(
                      backgroundColor: blue,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                      ),
                    ),
                    child: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text(
                            '立即激活',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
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
