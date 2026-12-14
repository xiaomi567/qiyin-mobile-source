import 'dart:async';

import 'package:flutter/material.dart';

/// 激活成功弹窗：两处入口（体验卡到期弹窗输入卡密、赞助页输入卡密）
/// 共用。展示 10 秒后自动消失，也可以点任意按钮 / 点空白提前关掉。
Future<void> showActivateSuccess(BuildContext context) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (_) => const _ActivateSuccessDialog(),
  );
}

const String _thanks =
    '感谢你激活栖音音乐，解锁更多丰富有趣的权益，欢迎加入栖音这个温暖小窝✨';

const String _intro =
    '栖音有着精致耐看的界面、丝滑流畅的动画、风格独特的播放页；'
    '支持云盘歌单、网盘歌单，还有精心调校的音频输出、打磨许久的调音Pro，'
    '搭配状态栏歌词、沉浸式锁屏播放、音乐漫游、歌单自动同步等功能。';

const String _future = '往后的日子里，栖音会持续维护，陪着你一起，在音乐路上同行。';

const String _welcome = '🎉激活成功！欢迎来到栖音，愿音乐一直陪伴你。';

class _ActivateSuccessDialog extends StatefulWidget {
  const _ActivateSuccessDialog();

  @override
  State<_ActivateSuccessDialog> createState() => _ActivateSuccessDialogState();
}

class _ActivateSuccessDialogState extends State<_ActivateSuccessDialog> {
  Timer? _timer;
  int _left = 10;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      if (_left <= 1) {
        t.cancel();
        Navigator.of(context).maybePop();
        return;
      }
      setState(() => _left--);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    final card = dark ? const Color(0xFF1B1B22) : Colors.white;
    final fg = dark ? Colors.white : const Color(0xFF1B1B1F);
    final sub = dark ? Colors.white70 : const Color(0xFF6E6E78);

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 26, vertical: 40),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420, maxHeight: 560),
        child: Container(
          padding: const EdgeInsets.fromLTRB(22, 26, 22, 16),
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
            children: [
              Container(
                width: 58,
                height: 58,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    colors: [
                      scheme.primary,
                      Color.lerp(scheme.primary, Colors.white, 0.38)!,
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: const Icon(
                  Icons.celebration_rounded,
                  color: Colors.white,
                  size: 28,
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                '激活成功',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 14),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _thanks,
                        style: TextStyle(
                          fontSize: 13.5,
                          height: 1.75,
                          fontWeight: FontWeight.w600,
                          color: fg,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _intro,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.8,
                          color: sub,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _future,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.8,
                          color: sub,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        _welcome,
                        style: TextStyle(
                          fontSize: 13.5,
                          height: 1.7,
                          fontWeight: FontWeight.w700,
                          color: scheme.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: FilledButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  style: FilledButton.styleFrom(
                    backgroundColor: scheme.primary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: Text(
                    '开始使用（$_left）',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
