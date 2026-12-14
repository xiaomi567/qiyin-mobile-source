import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb, kDebugMode;
import 'package:flutter/services.dart';

/// 产品形态：一套业务内核，五种外壳。
///
/// 判定优先级：
/// 1. 编译期 `--dart-define=APP_FLAVOR=pad|tv|car`（Android 分支安装包各自固定）；
/// 2. 桌面平台（Windows / Linux / macOS）→ desktop；
/// 3. Android 手机包在大屏设备上自动升为 pad（短边 ≥ 600dp）。
enum AppForm { phone, pad, tv, car, desktop }

class DeviceForm {
  DeviceForm._();

  /// 编译期注入的形态（release 脚本 / gradle flavor 决定）。
  static const String _rawFlavor = String.fromEnvironment(
    'APP_FLAVOR',
    defaultValue: '',
  );

  static AppForm? _cached;

  /// 当前形态。只解析一次，避免每帧做 Platform 判定。
  static AppForm get current => _cached ??= _resolve();

  static AppForm _resolve() {
    switch (_rawFlavor) {
      case 'pad':
        return AppForm.pad;
      case 'tv':
        return AppForm.tv;
      case 'car':
        return AppForm.car;
      case 'phone':
        return AppForm.phone;
      case 'desktop':
        return AppForm.desktop;
    }
    // 调试用：一次编译跑多种形态（仅 debug 生效，release 恒为 null）
    //   MIU_FORM=pad ./miu_music
    if (kDebugMode) {
      final env = Platform.environment['MIU_FORM'];
      switch (env) {
        case 'pad':
          return AppForm.pad;
        case 'tv':
          return AppForm.tv;
        case 'car':
          return AppForm.car;
        case 'phone':
          return AppForm.phone;
        case 'desktop':
          return AppForm.desktop;
      }
    }
    if (!kIsWeb &&
        (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      return AppForm.desktop;
    }
    return AppForm.phone;
  }

  static bool get isDesktop => current == AppForm.desktop;
  static bool get isAndroid =>
      !kIsWeb &&
      (current == AppForm.phone ||
          current == AppForm.pad ||
          current == AppForm.tv ||
          current == AppForm.car);

  /// 触屏形态（有底部系统手势条 / 需要沉浸式边缘到边）。
  static bool get isTouch =>
      current == AppForm.phone ||
      current == AppForm.pad ||
      current == AppForm.car;

  /// 遥控器 / 键盘焦点导航形态：所有可点区域必须能获得焦点。
  static bool get usesFocusNav =>
      current == AppForm.tv || current == AppForm.desktop;

  /// 四端（手机 / 平板 / TV / 车机）全部接入在线更新。
  ///
  /// 请求会带 `form` 参数，服务端按形态下发对应端安装包，
  /// 所以不会出现「平板被推手机包」的串包问题。
  static bool get supportsInAppUpdate => isAndroid;

  /// 界面标题 / 桌面窗口标题。
  static String get displayName {
    switch (current) {
      case AppForm.pad:
        return '栖音音乐（平板）';
      case AppForm.tv:
        return '栖音音乐TV';
      case AppForm.car:
        return '栖音音乐车机版';
      case AppForm.desktop:
        return '栖音音乐';
      case AppForm.phone:
        return '栖音音乐';
    }
  }

  /// 简短名：空间受限的导航 / 通知栏使用。
  static String get shortName {
    switch (current) {
      case AppForm.pad:
        return '栖音平板';
      case AppForm.tv:
        return '栖音TV';
      case AppForm.car:
        return '栖音车机';
      default:
        return '栖音音乐';
    }
  }

  /// 启动时按形态设置窗口 / 屏幕方向。
  /// 必须在 runApp 之前调用，否则会看到一次方向翻转。
  static Future<void> applyWindowChrome() async {
    if (kIsWeb) return;
    switch (current) {
      case AppForm.tv:
        // TV 固定横屏，并隐藏系统栏（遥控器无手势栏）。
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
        break;
      case AppForm.car:
        // 车机：横屏中控与竖屏车机都要吃，四向全放开；
        // 页面本身按宽高比自适应（竖屏走单列、横屏走左右分栏）。
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
          DeviceOrientation.portraitDown,
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
        break;
      case AppForm.pad:
        // 平板四向都允许，大屏横竖都要能看。
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
          DeviceOrientation.portraitDown,
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
        break;
      case AppForm.phone:
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
        break;
      case AppForm.desktop:
        break;
    }
  }
}
