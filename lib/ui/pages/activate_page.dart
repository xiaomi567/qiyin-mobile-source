import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_config.dart';
import '../../services/license_service.dart';
import '../../services/monitor_service.dart';
import '../widgets/activate_success.dart';

/// 激活门：未激活时压在界面上，关不掉（吞点击 + 吞返回键），
/// 只有输入有效卡密这一条路。
class ActivateGate extends StatefulWidget {
  const ActivateGate({super.key, this.title, this.subtitle});

  /// 顶部标题。试用到期时传「免费试用已结束」，默认是「激活栖音音乐」。
  final String? title;
  final String? subtitle;

  @override
  State<ActivateGate> createState() => _ActivateGateState();
}

class _ActivateGateState extends State<ActivateGate> {
  final _controller = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final ok = await LicenseService.instance.activate(_controller.text);
    if (!mounted) return;
    if (ok) {
      _controller.clear();
      await showActivateSuccess(context);
      return;
    }
    _controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _controller.text.length,
    );
    _focus.requestFocus();
  }

  Future<void> _unbind() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('解绑本机'),
        content: const Text(
          '解绑后这张卡密会与本机脱钩，可以拿去激活新设备；'
          '本机会回到未激活状态，需要重新输入卡密才能继续使用。\n\n'
          '解绑会同步到卡密管理网页，不需要再找管理员操作。',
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
    final ok = await LicenseService.instance.unbind();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? '已解绑本机，卡密可给新设备使用（管理页已同步）'
              : (LicenseService.instance.error ?? '解绑失败，请稍后重试'),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final license = LicenseService.instance;
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final card = dark ? const Color(0xFF1B1B22) : Colors.white;
    final fg = dark ? Colors.white : const Color(0xFF1B1B1F);
    final sub = dark ? Colors.white60 : const Color(0xFF8A8A90);
    final model = MonitorService.instance.modelName ?? '';

    return PopScope(
      canPop: false,
      child: Material(
        color: Colors.transparent,
        child: Stack(
          children: [
            Positioned.fill(
              child: AbsorbPointer(
                child: Container(
                  color: Colors.black.withValues(alpha: 0.62),
                ),
              ),
            ),
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(26, 30, 26, 22),
                    decoration: BoxDecoration(
                      color: card,
                      borderRadius: BorderRadius.circular(26),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x33000000),
                          blurRadius: 40,
                          offset: Offset(0, 18),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          height: 62,
                          width: 62,
                          alignment: Alignment.center,
                          margin: const EdgeInsets.only(bottom: 18),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: LinearGradient(
                              colors: [
                                scheme.primary,
                                Color.lerp(scheme.primary, Colors.white, 0.35)!,
                              ],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                          ),
                          child: const Icon(
                            Icons.lock_open_rounded,
                            color: Colors.white,
                            size: 30,
                          ),
                        ),
                        Text(
                          widget.title ?? '激活栖音音乐',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            color: fg,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          widget.subtitle ?? '输入你购买的卡密，激活后本机即可使用',
                          style: TextStyle(fontSize: 13, color: sub),
                        ),
                        const SizedBox(height: 20),
                        TextField(
                          controller: _controller,
                          focusNode: _focus,
                          autofocus: true,
                          keyboardType: TextInputType.number,
                          textAlign: TextAlign.center,
                          maxLength: 20,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 3,
                            color: fg,
                          ),
                          onSubmitted: (_) => _submit(),
                          decoration: InputDecoration(
                            counterText: '',
                            hintText: '请输入数字卡密',
                            hintStyle: TextStyle(
                              fontSize: 15,
                              letterSpacing: 0,
                              color: sub,
                            ),
                            filled: true,
                            fillColor: dark
                                ? const Color(0xFF26262F)
                                : const Color(0xFFF4F5F8),
                            contentPadding:
                                const EdgeInsets.symmetric(vertical: 16),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                        if (model.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Text(
                            '本机：$model · 一机一码',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 11.5, color: sub),
                          ),
                        ],
                        if (license.error != null) ...[
                          const SizedBox(height: 12),
                          Text(
                            license.error!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: Color(0xFFE0353A),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        const SizedBox(height: 18),
                        SizedBox(
                          height: 50,
                          child: FilledButton(
                            onPressed: license.busy ? null : _submit,
                            style: FilledButton.styleFrom(
                              backgroundColor: scheme.primary,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                            ),
                            child: license.busy
                                ? const SizedBox(
                                    height: 20,
                                    width: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Text(
                                    '立即激活',
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        // 没有卡密？直接给加群入口（复制群号，去 QQ 搜索加入）
                        GestureDetector(
                          onTap: () async {
                            await Clipboard.setData(
                              const ClipboardData(
                                text: AppConfig.activateGroupNo,
                              ),
                            );
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  '群号 ${AppConfig.activateGroupNo} 已复制，打开 QQ 搜索加入即可购买卡密',
                                ),
                                duration: Duration(seconds: 4),
                              ),
                            );
                          },
                          child: Container(
                            height: 44,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: scheme.primary.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.groups_rounded,
                                  size: 17,
                                  color: scheme.primary,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '没有卡密？加 Q 群 ${AppConfig.activateGroupNo}',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.primary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        // 解绑入口：换机 / 重装后旧记录占着名额时，用户自己
                        // 点一下就能释放，不用再去麻烦管理员。
                        TextButton(
                          onPressed: license.busy ? null : _unbind,
                          child: Text(
                            '解绑本机（同步到卡密管理）',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: scheme.primary,
                            ),
                          ),
                        ),
                        Text(
                          '解绑后卡密可给新设备使用，本机需重新激活',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 10.5, color: sub),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
