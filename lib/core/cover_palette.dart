import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

/// 从封面提取主色，用作播放页背景与强调色。
class CoverPalette {
  CoverPalette._();

  static final Map<String, Color> _cache = <String, Color>{};
  static final Dio _dio = Dio();

  static Future<Color> of(
    String? url, {
    Color fallback = const Color(0xFF51607A),
  }) async {
    if (url == null || url.isEmpty) return fallback;
    final cached = _cache[url];
    if (cached != null) return cached;

    try {
      // 本地曲目（file:// 封面）直接读文件，不再走网络请求。
      final local = _localPath(url);
      final List<int>? data;
      if (local != null) {
        data = await File(local).readAsBytes();
      } else {
        final response = await _dio.get<List<int>>(
          url,
          options: Options(
            responseType: ResponseType.bytes,
            receiveTimeout: const Duration(seconds: 12),
            headers: const {'User-Agent': 'Mozilla/5.0'},
          ),
        );
        data = response.data;
      }
      if (data == null || data.isEmpty) return fallback;

      final codec = await ui.instantiateImageCodec(
        Uint8List.fromList(data),
        targetWidth: 32,
        targetHeight: 32,
      );
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final byteData = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      image.dispose();
      codec.dispose();
      if (byteData == null) return fallback;

      final color = _dominant(byteData.buffer.asUint8List());
      if (_cache.length > 24) _cache.clear();
      _cache[url] = color;
      return color;
    } catch (_) {
      return fallback;
    }
  }

  static Color _dominant(Uint8List rgba) {
    final buckets = <int, _Bucket>{};

    for (var i = 0; i + 3 < rgba.length; i += 4) {
      final alpha = rgba[i + 3];
      if (alpha < 200) continue;

      final r = rgba[i];
      final g = rgba[i + 1];
      final b = rgba[i + 2];
      final max = math.max(r, math.max(g, b));
      final min = math.min(r, math.min(g, b));
      final lightness = (max + min) / 510;
      if (lightness < 0.06 || lightness > 0.95) continue;

      final saturation = max == min
          ? 0.0
          : (max - min) / (255 - (max + min - 255).abs());
      final key = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
      final bucket = buckets.putIfAbsent(key, _Bucket.new);
      bucket
        ..r += r
        ..g += g
        ..b += b
        ..count += 1
        ..score += 1 + saturation * 2.4;
    }

    if (buckets.isEmpty) return const Color(0xFF51607A);

    var best = buckets.values.first;
    for (final bucket in buckets.values) {
      if (bucket.score > best.score) best = bucket;
    }

    final color = Color.fromARGB(
      255,
      (best.r / best.count).round(),
      (best.g / best.count).round(),
      (best.b / best.count).round(),
    );
    return _usable(color);
  }

  /// 已取过色的封面同步返回，供外壳「首帧就是对的颜色」。
  static Color? cached(String? url) {
    if (url == null || url.isEmpty) return null;
    return _cache[url];
  }

  static String? _localPath(String url) {
    if (url.startsWith('file://')) return Uri.tryParse(url)?.toFilePath();
    if (url.startsWith('/')) return url;
    return null;
  }

  /// 澄光皮肤：由封面主色推一组「暖端 → 中间 → 冷端」的渐变三色。
  ///
  /// 保留参考图「左上暖、右下冷蓝」的构图，但两端都掺进封面主色，
  /// 换歌时整屏会跟着变；封面取色失败时回落成接近参考图的暖橙 / 深蓝。
  static List<Color> clearRamp(Color seed) {
    final warm = _tone(Color.lerp(seed, const Color(0xFFFFA96B), 0.46)!, 0.58, 0.56);
    final cool = _tone(Color.lerp(seed, const Color(0xFF123A6B), 0.74)!, 0.56, 0.30);
    // 中间段直接用封面主色（压暗一档），橙 → 专辑色 → 深蓝过渡最自然，
    // 不会在中间拽出一条品红。
    final mid = _tone(seed, 0.46, 0.44);
    return <Color>[warm, mid, cool];
  }

  /// 固定亮度 / 最低饱和度：两端都要「看得出颜色」，又不能把白字吃掉。
  static Color _tone(Color color, double minSat, double lightness) {
    final hsl = HSLColor.fromColor(color);
    return hsl
        .withSaturation(math.max(hsl.saturation, minSat))
        .withLightness(lightness.clamp(0.0, 1.0))
        .toColor();
  }

  /// 让颜色适合做背景：压暗过亮、提亮过暗，保证最低饱和度。
  static Color _usable(Color color) {
    final hsl = HSLColor.fromColor(color);
    var lightness = hsl.lightness;
    // 全屏取色要「看得出颜色」，所以压得更深一点、饱和度更高一点：
    // 太亮会把白字吃掉，太灰则整屏发脏。
    if (lightness > 0.55) lightness = 0.44;
    if (lightness < 0.26) lightness = 0.30;
    return hsl
        .withLightness(lightness)
        .withSaturation(math.max(hsl.saturation, 0.42))
        .toColor();
  }
}

class _Bucket {
  double r = 0;
  double g = 0;
  double b = 0;
  double score = 0;
  int count = 0;
}
