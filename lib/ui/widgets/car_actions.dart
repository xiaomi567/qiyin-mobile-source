import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/platform_service.dart';
import '../../services/player_service.dart';
import '../theme/tv_theme.dart';

/// 车机通用按钮：胶囊底 + 图标 + 文字，行驶中也能一眼点中。
///
/// 车机没有侧滑返回 / 手势栏，所以「回桌面」和「退出」必须常驻在界面上，
/// 首页顶栏与播放页顶栏共用这一份实现。
class CarPill extends StatelessWidget {
  const CarPill({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
    this.minWidth = 0,
    this.compact = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;
  final double minWidth;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fg = danger ? const Color(0xFFFF8A8A) : TvPalette.text;
    final h = compact ? 42.0 : 50.0;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(15),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        height: h,
        constraints: BoxConstraints(minWidth: minWidth),
        padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 18),
        decoration: BoxDecoration(
          color: danger
              ? const Color(0xFFFF6B6B).withValues(alpha: 0.16)
              : Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(15),
          border: Border.all(
            color: danger
                ? const Color(0xFFFF6B6B).withValues(alpha: 0.55)
                : TvPalette.line.withValues(alpha: 0.55),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: compact ? 20 : 22,
              color: danger ? fg : scheme.primary,
            ),
            SizedBox(width: compact ? 5 : 7),
            Text(
              label,
              style: TextStyle(
                fontSize: compact ? 14 : 16,
                fontWeight: FontWeight.w700,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 回桌面：应用退到后台，音乐继续播放。
class CarDeskButton extends StatelessWidget {
  const CarDeskButton({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    return CarPill(
      icon: Icons.play_arrow_rounded,
      label: '桌面',
      compact: compact,
      onTap: () {
        PlatformService.moveToBack();
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('已回到桌面，音乐继续播放'),
              duration: Duration(seconds: 2),
            ),
          );
      },
    );
  }
}

/// 退出：两次点击才真正退出（防行驶中误触）。
///
/// 第一次点按变红提示「再点一次退出」，3 秒内不再点就自动复位；
/// 确认后先暂停播放，再结束进程与前台服务。
class CarExitButton extends StatefulWidget {
  const CarExitButton({super.key, this.compact = false});

  final bool compact;

  @override
  State<CarExitButton> createState() => _CarExitButtonState();
}

class _CarExitButtonState extends State<CarExitButton> {
  bool _armed = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _tap() {
    if (!_armed) {
      setState(() => _armed = true);
      _timer?.cancel();
      _timer = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _armed = false);
      });
      return;
    }
    _timer?.cancel();
    setState(() => _armed = false);
    final player = context.read<PlayerService>();
    if (player.isPlaying) player.pause();
    PlatformService.exitApp();
  }

  @override
  Widget build(BuildContext context) {
    return CarPill(
      icon: Icons.pause_rounded,
      label: _armed ? '再点一次退出' : '退出',
      danger: _armed,
      compact: widget.compact,
      minWidth: _armed
          ? (widget.compact ? 140 : 176)
          : (widget.compact ? 84 : 104),
      onTap: _tap,
    );
  }
}
