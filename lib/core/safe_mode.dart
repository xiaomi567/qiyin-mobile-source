import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 启动看门狗。
///
/// 每次启动先在私有目录写一个 `launch.pending` 标记，首帧真正呈现后删掉。
/// 下次启动时如果标记还在，说明**上一次启动死在了首帧之前**
///（用户看到的就是白屏 / 闪退），本次直接进安全模式：
/// 只渲染一个最小界面，不初始化音源、不建播放器、不碰 JS 运行时，
/// 让用户至少能进得去、能清缓存、能退出。
class SafeMode {
  SafeMode._();

  /// 本次启动是否应进入安全模式（由 [check] 设置）。
  static bool active = false;

  static File? _marker;

  static Future<File?> _file() async {
    if (_marker != null) return _marker;
    try {
      final dir = await getApplicationSupportDirectory();
      _marker = File('${dir.path}/launch.pending');
      return _marker;
    } catch (_) {
      return null;
    }
  }

  /// main() 里、首帧之前调用：有残留标记就进安全模式，并清掉标记。
  static Future<void> check() async {
    try {
      final f = await _file();
      if (f == null) return;
      if (await f.exists()) {
        active = true;
        try {
          await f.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 写标记：表示「这次启动还没走到首帧」。
  static Future<void> arm() async {
    try {
      final f = await _file();
      if (f == null) return;
      await f.writeAsString(
        '${DateTime.now().millisecondsSinceEpoch}',
        flush: true,
      );
    } catch (_) {}
  }

  /// 首帧完成：清标记，表示这次启动成功。
  static Future<void> ok() async {
    try {
      final f = await _file();
      if (f == null) return;
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
