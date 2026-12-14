import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_form.dart';

/// 遥控器 / 键盘可聚焦控件。
///
/// 手机端的列表项多是 GestureDetector，TV 上根本拿不到焦点；
/// 这里给 TV / 桌面提供一个统一入口：焦点环 + 放大 + 方向键遍历 +
/// 确认键触发 + 自动滚入可视区。
class TvFocusable extends StatefulWidget {
  const TvFocusable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.autofocus = false,
    this.radius = 18,
    this.padding,
    this.scaleOnFocus = true,
    this.enabled = true,
    this.focusNode,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool autofocus;
  final double radius;
  final EdgeInsets? padding;
  final bool scaleOnFocus;
  final bool enabled;
  final FocusNode? focusNode;

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class _TvFocusableState extends State<TvFocusable> {
  FocusNode? _ownNode;
  bool _focused = false;
  bool _hovered = false;

  /// 首帧 autofocus 拿到焦点时**不要**滚动。
  ///
  /// 之前这里对每次获焦都调 ensureVisible，开机自动聚焦首页「播放全部」时
  /// 会把整页往上滚掉一截，顶部的问候语 / 搜索框直接被滚出屏幕。
  bool _skipEnsureVisible = false;

  FocusNode get _node => widget.focusNode ?? (_ownNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _skipEnsureVisible = widget.autofocus;
  }

  @override
  void dispose() {
    _ownNode?.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = event.logicalKey;
    final activate =
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.gameButtonA ||
        k == LogicalKeyboardKey.space;
    if (activate) {
      widget.onTap?.call();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.goBack || k == LogicalKeyboardKey.escape) {
      // 返回键交给系统 / 导航栈处理
      return KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  void _onFocus(bool value) {
    if (_focused == value) return;
    setState(() => _focused = value);
    if (value && _skipEnsureVisible) {
      _skipEnsureVisible = false;
      return;
    }
    if (value) {
      // 焦点离开屏幕时自动滚动到可视区（TV 上最容易被忽略的体验点）
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = context;
        if (!mounted || !ctx.mounted) return;
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.35,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final interactive =
        widget.enabled && (widget.onTap != null || widget.onLongPress != null);
    final highlight = _focused || _hovered;
    final scale = widget.scaleOnFocus && _focused ? 1.03 : 1.0;

    Widget content = widget.child;
    if (widget.padding != null) {
      content = Padding(padding: widget.padding!, child: content);
    }

    return Focus(
      focusNode: _node,
      autofocus: widget.autofocus,
      canRequestFocus: interactive,
      onFocusChange: _onFocus,
      onKeyEvent: _onKey,
      child: MouseRegion(
        cursor: interactive ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.enabled ? widget.onTap : null,
          onLongPress: widget.enabled ? widget.onLongPress : null,
          child: AnimatedScale(
            scale: scale,
            duration: const Duration(milliseconds: 130),
            curve: Curves.easeOut,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 130),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(widget.radius),
                color: highlight
                    ? scheme.primary.withValues(alpha: 0.16)
                    : Colors.transparent,
                // 焦点环用 onSurface（深色主题下是近白）：主色按钮 / 蓝色卡片
                // 上再画一圈蓝边是看不见的，白色描边在任何底色上都够醒目。
                border: Border.all(
                  color: _focused
                      ? scheme.onSurface.withValues(alpha: 0.92)
                      : (_hovered
                            ? scheme.onSurface.withValues(alpha: 0.35)
                            : Colors.transparent),
                  width: _focused ? 3 : 1.5,
                ),
                boxShadow: _focused
                    ? [
                        BoxShadow(
                          color: scheme.primary.withValues(alpha: 0.35),
                          blurRadius: 18,
                          spreadRadius: 1,
                        ),
                      ]
                    : null,
              ),
              child: content,
            ),
          ),
        ),
      ),
    );
  }
}

/// 让一组控件成为一个独立的方向键遍历组，进入页面时把焦点交给第一个。
class TvFocusScope extends StatelessWidget {
  const TvFocusScope({super.key, required this.child, this.autofocus = true});

  final Widget child;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: FocusScope(autofocus: autofocus, child: child),
    );
  }
}

/// 统一给「用了手势点击、但不是 InkWell」的卡片加一层键盘可聚焦。
/// 手机上原样返回（不多一层 Focus，避免影响触摸手势）。
class FocusIfNav extends StatelessWidget {
  const FocusIfNav({
    super.key,
    required this.child,
    this.onTap,
    this.autofocus = false,
    this.radius = 18,
  });

  final Widget child;
  final VoidCallback? onTap;
  final bool autofocus;
  final double radius;

  @override
  Widget build(BuildContext context) {
    if (!DeviceForm.usesFocusNav) return child;
    return TvFocusable(
      onTap: onTap,
      autofocus: autofocus,
      radius: radius,
      child: child,
    );
  }
}

/// 全局键盘映射：桌面快捷键 + TV 遥控器按键。
/// 在输入框内时不拦截（否则打不出空格）。
class PlaybackKeyBindings extends StatelessWidget {
  const PlaybackKeyBindings({
    super.key,
    required this.child,
    required this.onPlayPause,
    required this.onNext,
    required this.onPrevious,
    this.onSeek,
    this.onToggleQueue,
  });

  final Widget child;
  final VoidCallback onPlayPause;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final void Function(Duration delta)? onSeek;
  final VoidCallback? onToggleQueue;

  static bool get _editing {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    var found = false;
    ctx.visitAncestorElements((element) {
      if (element.widget is EditableText) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  KeyEventResult _handle(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_editing) return KeyEventResult.ignored;
    final k = event.logicalKey;
    final ctrl =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;

    if (k == LogicalKeyboardKey.space ||
        k == LogicalKeyboardKey.mediaPlayPause) {
      onPlayPause();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaTrackNext) {
      onNext();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaTrackPrevious) {
      onPrevious();
      return KeyEventResult.handled;
    }
    if (ctrl && k == LogicalKeyboardKey.arrowRight) {
      onNext();
      return KeyEventResult.handled;
    }
    if (ctrl && k == LogicalKeyboardKey.arrowLeft) {
      onPrevious();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowRight &&
        HardwareKeyboard.instance.isAltPressed) {
      onSeek?.call(const Duration(seconds: 5));
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyQ && onToggleQueue != null) {
      onToggleQueue!.call();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _handle,
      child: child,
    );
  }
}
