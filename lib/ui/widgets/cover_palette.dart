import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 从封面图里取一个「可以当背景」的主色。
///
/// 只把图缩到 24×24 再采样，几十毫秒就结束；结果按 url 记在内存里，
/// 同一首歌反复进出页面不会重复解码。
class CoverPalette {
  static final Map<String, Color?> _cache = <String, Color?>{};
  static final Set<String> _running = <String>{};

  /// 取不到（网络失败 / 文件损坏）返回 null，调用方按无着色处理。
  static Future<Color?> of(String url) async {
    if (url.isEmpty) return null;
    if (_cache.containsKey(url)) return _cache[url];
    if (!_running.add(url)) return null;
    try {
      final bytes = await _load(url);
      final color = bytes == null ? null : await _dominant(bytes);
      _cache[url] = color;
      return color;
    } catch (_) {
      _cache[url] = null;
      return null;
    } finally {
      _running.remove(url);
    }
  }

  static Future<Uint8List?> _load(String url) async {
    if (url.startsWith('file://')) {
      final f = File(url.substring(7));
      if (!await f.exists()) return null;
      return f.readAsBytes();
    }
    if (url.startsWith('/')) {
      final f = File(url);
      if (!await f.exists()) return null;
      return f.readAsBytes();
    }
    if (!url.startsWith('http')) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.userAgentHeader, 'Mozilla/5.0');
      final res = await req.close().timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return null;
      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in res) {
        builder.add(chunk);
        total += chunk.length;
        if (total > 4 * 1024 * 1024) break; // 封面不会这么大，防跑飞
      }
      return builder.takeBytes();
    } finally {
      client.close(force: true);
    }
  }

  /// 采样算主色：丢掉近黑/近白/灰度像素，按饱和度加权求平均，
  /// 再把结果压到「深一点、艳一点」，直接铺在背景上不会刺眼。
  static Future<Color?> _dominant(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: 24,
      targetHeight: 24,
    );
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    frame.image.dispose();
    codec.dispose();
    if (data == null) return null;

    var r = 0.0, g = 0.0, b = 0.0, weight = 0.0;
    var ar = 0.0, ag = 0.0, ab = 0.0;
    var count = 0;
    final px = data.buffer.asUint8List();
    for (var i = 0; i + 3 < px.length; i += 4) {
      if (px[i + 3] < 40) continue; // 透明像素跳过
      final cr = px[i].toDouble();
      final cg = px[i + 1].toDouble();
      final cb = px[i + 2].toDouble();
      ar += cr;
      ag += cg;
      ab += cb;
      count++;
      final mx = math.max(cr, math.max(cg, cb));
      final mn = math.min(cr, math.min(cg, cb));
      if (mx < 26 || mn > 238) continue; // 纯黑 / 纯白
      final sat = mx == 0 ? 0.0 : (mx - mn) / mx;
      if (sat < 0.18) continue; // 灰度（阴影、白底）
      final w = sat * sat * (mx / 255.0);
      r += cr * w;
      g += cg * w;
      b += cb * w;
      weight += w;
    }
    if (count == 0) return null;

    Color base;
    if (weight < 0.5) {
      // 整张图都是灰白（黑白封面）：退回整体平均色
      base = Color.fromARGB(
        255,
        (ar / count).round(),
        (ag / count).round(),
        (ab / count).round(),
      );
    } else {
      base = Color.fromARGB(
        255,
        (r / weight).round(),
        (g / weight).round(),
        (b / weight).round(),
      );
    }
    return _tone(base);
  }

  static Color _tone(Color c) {
    final hsl = HSLColor.fromColor(c);
    return hsl
        .withSaturation(hsl.saturation.clamp(0.30, 0.72))
        .withLightness(hsl.lightness.clamp(0.26, 0.46))
        .toColor();
  }
}
