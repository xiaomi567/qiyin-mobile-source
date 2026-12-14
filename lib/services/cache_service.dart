import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 缓存统计与清理。
///
/// 本播放器采用流式播放，歌曲本身不落地（0 B），需要清理的主要是
/// 封面图片缓存（flutter_cache_manager 放在临时目录），以及歌词的临时文件。
class CacheService {
  static const limitKey = 'cache.songLimitMb';
  static const daysKey = 'cache.songDays';

  /// 边听边存：在线播放时把音频落到本地，断网也能听。
  static const listenKey = 'cache.listenSave';
  static const listenWifiKey = 'cache.listenSaveWifiOnly';

  static bool? _listenCache;
  static bool? _listenWifiCache;

  /// 边听边存总开关（默认开启）。
  static Future<bool> listenEnabled() async {
    final hit = _listenCache;
    if (hit != null) return hit;
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getBool(listenKey) ?? true;
      _listenCache = v;
      return v;
    } catch (_) {
      return true;
    }
  }

  static Future<void> setListenEnabled(bool value) async {
    _listenCache = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(listenKey, value);
    } catch (_) {}
  }

  /// 仅 WiFi 下自动缓存（默认开启，避免偷跑流量）。
  static Future<bool> listenWifiOnly() async {
    final hit = _listenWifiCache;
    if (hit != null) return hit;
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getBool(listenWifiKey) ?? true;
      _listenWifiCache = v;
      return v;
    } catch (_) {
      return true;
    }
  }

  static Future<void> setListenWifiOnly(bool value) async {
    _listenWifiCache = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(listenWifiKey, value);
    } catch (_) {}
  }

  static Future<Directory?> _tempDir() async {
    try {
      return await getTemporaryDirectory();
    } catch (e) {
      debugPrint('获取缓存目录失败：$e');
      return null;
    }
  }

  static Future<int> _sizeOf(Directory dir, {int depth = 0}) async {
    if (depth > 4) return 0;
    var total = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        try {
          if (entity is File) {
            total += await entity.length();
          } else if (entity is Directory) {
            total += await _sizeOf(entity, depth: depth + 1);
          }
        } catch (_) {}
      }
    } catch (_) {}
    return total;
  }

  /// 全部缓存大小（字节）。
  static Future<int> totalSize() async {
    final dir = await _tempDir();
    if (dir == null) return 0;
    return _sizeOf(dir);
  }

  /// 图片缓存大小（字节）。
  static Future<int> imageSize() async {
    final dir = await _tempDir();
    if (dir == null) return 0;
    var total = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is Directory &&
            entity.path.toLowerCase().contains('cache')) {
          total += await _sizeOf(entity);
        }
      }
    } catch (_) {}
    return total;
  }

  static Future<void> clearAll() async {
    final dir = await _tempDir();
    if (dir == null) return;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('清理缓存失败：$e');
    }
  }

  static Future<void> clearImages() async {
    final dir = await _tempDir();
    if (dir == null) return;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is Directory &&
            entity.path.toLowerCase().contains('cache')) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  // 起播前每次查缓存都要读这两项：SharedPreferences 的读虽然快，
  // 但每次切歌都多一个平台通道往返。这里放内存里，设置改动时同步刷新。
  static int? _limitCache;
  static int? _daysCache;

  static Future<int> songLimitMb() async {
    final cached = _limitCache;
    if (cached != null) return cached;
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getInt(limitKey) ?? 256;
      _limitCache = v;
      return v;
    } catch (_) {
      return 256;
    }
  }

  static Future<void> setSongLimitMb(int value) async {
    _limitCache = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(limitKey, value);
    } catch (_) {}
  }

  static Future<int> songDays() async {
    final cached = _daysCache;
    if (cached != null) return cached;
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getInt(daysKey) ?? 7;
      _daysCache = v;
      return v;
    } catch (_) {
      return 7;
    }
  }

  static Future<void> setSongDays(int value) async {
    _daysCache = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(daysKey, value);
    } catch (_) {}
  }

  static String format(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
