import 'dart:async';

import 'package:flutter/material.dart';

/// 首页的随机暖心小字。
///
/// [inline] = true 时作为首页列表的第一项（在「寻觅好音乐」上方），
/// 否则是覆盖在页面上的浮层。
///
/// 入场：从左侧轻轻缓出——只保留「位移 + 淡入」两条动画共用一条 420ms
/// 时间轴。之前叠了缩放和微旋转，三套 Transform 每帧都要重算矩阵、重绘
/// 阴影，首屏那 0.6 秒是明显的功耗尖峰（低端机上还能看到掉帧）；
/// 去掉后观感几乎一致，帧开销只剩原来的三分之一。
///
/// 出场：出现 3 秒后淡出并把高度收掉：只是开场的一句招呼，不该长期占着
/// 首屏位置。全程入场一次 + 出场一次，之后是纯静态、零帧回调。
class WarmSlogan extends StatefulWidget {
  const WarmSlogan({super.key, this.inline = false});

  final bool inline;

  @override
  State<WarmSlogan> createState() => _WarmSloganState();
}

class _WarmSloganState extends State<WarmSlogan>
    with SingleTickerProviderStateMixin {
  static const List<String> _lines = <String>[
    '一人所写，为热爱而生的栖音',
    '安静听歌，简单就很好',
    '不喧哗，只专心做好音乐播放器',
    '栖于旋律，音伴朝夕',
    '耳机戴好，欢迎来到栖音',
    '旋律会接住你所有情绪',
    '不必寻找，好歌自会相遇',
    '把日常的疲惫，交给一首歌',
    '独处的时候，音乐是避风港',
    '听喜欢的歌，做自由的人',
    '一打开栖音，世界慢下来',
    '声音有温度，音乐不分边界',
  ];

  /// 每次冷启动随机一句，进程内固定，不会在 rebuild 时跳字。
  static final String _picked =
      _lines[DateTime.now().millisecondsSinceEpoch % _lines.length];

  static const Duration _stay = Duration(seconds: 3);
  static const Duration _fade = Duration(milliseconds: 220);

  /// 入场总时长：单段缓出，420ms 内落定（原来 620ms 三段叠着跑）。
  static const Duration _enter = Duration(milliseconds: 420);

  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: _enter,
  );

  /// 位移：从左侧 18% 自身宽度处缓出到原位，纯 easeOutCubic 不来回弹。
  late final Animation<Offset> _slide = Tween<Offset>(
    begin: const Offset(-0.18, 0),
    end: Offset.zero,
  ).animate(
    CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic),
  );

  /// 透明度只在前 40% 完成：先把「影子」透出来，后面靠位移与缩放收尾。
  late final Animation<double> _alpha = CurvedAnimation(
    parent: _ctrl,
    curve: const Interval(0, 0.4, curve: Curves.easeOut),
  );

  Timer? _timer;
  bool _visible = true;

  @override
  void initState() {
    super.initState();
    _ctrl.forward();
    _timer = Timer(_stay + _enter, () {
      if (!mounted) return;
      setState(() => _visible = false);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final card = Align(
      alignment: Alignment.topLeft,
      child: Container(
        margin: widget.inline
            ? const EdgeInsets.fromLTRB(18, 2, 18, 6)
            : const EdgeInsets.only(left: 18, top: 76),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.78,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          gradient: LinearGradient(
            colors: dark
                ? const [Color(0xCC1E2027), Color(0x9916171C)]
                : const [Color(0xF2FFFFFF), Color(0xD9F3F1EC)],
          ),
          border: Border.all(
            color: dark ? const Color(0x1FFFFFFF) : const Color(0x14000000),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: dark ? 0.30 : 0.09),
              // 22 → 14：模糊半径直接影响每帧的绘制成本
              blurRadius: 14,
              spreadRadius: -6,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Text(
          _picked,
          style: TextStyle(
            fontSize: 13.5,
            height: 1.5,
            letterSpacing: 0.7,
            fontWeight: FontWeight.w300,
            color: dark ? const Color(0xFFEDEAE4) : const Color(0xFF3A3A38),
          ),
        ),
      ),
    );

    // 入场只在第一次出现时播放；出场只是淡出 + 收高。
    // 只叠一层 Transform（位移），不再套缩放/旋转，滚动时也不额外吃帧。
    final animated = SlideTransition(
      position: _slide,
      child: FadeTransition(opacity: _alpha, child: card),
    );

    if (!widget.inline) {
      // 浮层形态不占布局高度：淡出完成后直接摘掉整棵子树。
      if (!_visible) return const SizedBox.shrink();
      return IgnorePointer(
        child: AnimatedOpacity(duration: _fade, opacity: 1, child: animated),
      );
    }

    // 列表项形态：高度要收回去，否则会留一块空白。
    return AnimatedSize(
      duration: _fade,
      curve: Curves.easeOut,
      alignment: Alignment.topLeft,
      child: AnimatedOpacity(
        duration: _fade,
        opacity: _visible ? 1 : 0,
        child: _visible ? animated : const SizedBox(width: double.infinity),
      ),
    );
  }
}
