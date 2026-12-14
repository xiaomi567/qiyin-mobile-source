import 'package:flutter/material.dart';

/// 播放页二级页（歌词 / 播放列表）转场。
///
/// 和大页面的「整页淡入」不同，这里只负责**内容和背景**的淡入上浮；
/// 封面位置 / 尺寸的变化交给 Hero（tag: player-cover）完成 ——
/// 于是就是参考视频里的效果：
///   · 点「歌词」，封面从中间大图缩到左上角小图，歌词自下浮上来；
///   · 点「列表」，封面同样缩到左上角，队列淡入；
///   · 点左上角那枚小封面（头像），封面又长回中间大图，内容淡出。
///
/// 之所以单独放在一个文件里：播放页 / 歌词页 / 队列页三个页面互相 import
/// 会形成环，路由函数单独拎出来谁都能用。
/// [duration] / [curve] 可单独指定：
/// 播放列表要的是「慢一点、更舒缓」的节奏，歌词页保持原来的利落感。
Route<T> playerDetailRoute<T>(
  Widget child, {
  Duration duration = const Duration(milliseconds: 320),
  Duration reverseDuration = const Duration(milliseconds: 280),
  Curve curve = Curves.easeOutCubic,
  Curve reverseCurve = Curves.easeInCubic,
  double slideFrom = 0.03,
}) {
  return PageRouteBuilder<T>(
    opaque: true,
    barrierColor: Colors.black,
    transitionDuration: duration,
    reverseTransitionDuration: reverseDuration,
    pageBuilder: (_, __, ___) => child,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: curve,
        reverseCurve: reverseCurve,
      );
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: Offset(0, slideFrom),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        ),
      );
    },
  );
}
