import 'package:flutter/widgets.dart';

/// 懒加载版 IndexedStack：只构建「当前页 + 访问过的页」。
///
/// Flutter 自带的 IndexedStack 会在首帧把全部 children 都构建一遍——
/// 栖息首页四个页签（首页十几个区块 / 本地音乐 / 音乐库 / 设置）一次性
/// 全 build，首帧要解码几十张封面、创建几十个滚动区块，这正是
/// 「首次进入首页卡一下」和「刚打开下滑掉帧」的来源之一。
///
/// 这里维护一个「已构建下标集合」：首次只构建 index 指向的那一页，
/// 之后切到哪一页才把那一页加进来（且保留，避免来回切反复重建）。
/// 未构建的页用零高度的 SizedBox 占位，保持 children 数量与位置不变。
class LazyIndexedStack extends StatefulWidget {
  const LazyIndexedStack({
    super.key,
    required this.index,
    required this.children,
    this.alignment = AlignmentDirectional.topStart,
    this.textDirection,
    this.sizing = StackFit.loose,
  });

  final int index;
  final List<Widget> children;
  final AlignmentGeometry alignment;
  final TextDirection? textDirection;
  final StackFit sizing;

  @override
  State<LazyIndexedStack> createState() => _LazyIndexedStackState();
}

class _LazyIndexedStackState extends State<LazyIndexedStack> {
  // 已经构建过的页下标；首帧只含 widget.index。
  final Set<int> _built = <int>{};

  @override
  void initState() {
    super.initState();
    _built.add(widget.index);
  }

  @override
  void didUpdateWidget(covariant LazyIndexedStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 下标越界时兜底到 0，避免 IndexedStack 抛错。
    final idx = widget.index >= 0 && widget.index < widget.children.length
        ? widget.index
        : 0;
    if (!_built.contains(idx)) {
      // 在 build 之前登记，保证这一帧就把它构建出来（setState 会再触发一帧，
      // 但这里直接改集合，build 中读取即可，无需额外 setState）。
      _built.add(idx);
    }
  }

  @override
  Widget build(BuildContext context) {
    final idx = widget.index >= 0 && widget.index < widget.children.length
        ? widget.index
        : 0;
    if (!_built.contains(idx)) _built.add(idx);
    return IndexedStack(
      index: idx,
      alignment: widget.alignment,
      textDirection: widget.textDirection,
      sizing: widget.sizing,
      children: [
        for (var i = 0; i < widget.children.length; i++)
          if (_built.contains(i)) widget.children[i] else const SizedBox.shrink(),
      ],
    );
  }
}
