import 'package:flutter/services.dart';

/// 轻量平台能力：调用系统浏览器打开链接。
class PlatformService {
  PlatformService._();

  static const MethodChannel _channel = MethodChannel(
    'com.miumusic.miu_music/native',
  );

  /// 打开外部链接，返回是否成功唤起浏览器。
  static Future<bool> openUrl(String url) async {
    if (url.trim().isEmpty) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('openUrl', {'url': url});
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 保存图片到系统相册，返回是否成功。
  static Future<bool> saveImageToGallery(
    Uint8List bytes, {
    String? name,
  }) async {
    if (bytes.isEmpty) return false;
    try {
      final fileName =
          name ?? 'qiyin_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final ok = await _channel.invokeMethod<bool>('saveImage', {
        'bytes': bytes,
        'name': fileName,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 回桌面：把任务退到后台，播放继续（车机专用）。
  static Future<bool> moveToBack() async {
    try {
      final ok = await _channel.invokeMethod<bool>('moveToBack');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 退出应用（车机专用，调用前应自行暂停播放）。
  static Future<bool> exitApp() async {
    try {
      final ok = await _channel.invokeMethod<bool>('exitApp');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 当前 Android SDK 版本（非 Android 返回 0）。
  static Future<int> androidSdk() async {
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>('deviceInfo');
      final sdk = map?['sdk'];
      return sdk is num ? sdk.toInt() : 0;
    } catch (_) {
      return 0;
    }
  }
}
