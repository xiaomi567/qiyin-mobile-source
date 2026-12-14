import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/secret.dart';

/// Apple Music 直链桥。
///
/// 为什么需要它：LX 脚本（CIT / ikun 这类）后端对 `source=am` 通常只回
/// Apple 官方的 HLS（`.m3u8` + `cbcs` 加密分片 + FairPlay `skd://` 密钥）。
/// 这种流播放器解不了 —— 看上去「取到了链」，实际点了没声或者直接失败。
/// 真正能播的是服务端解密后再签发的 `play.php` 直链（Content-Length 真实、
/// 支持 Range，下载页也才算得准体积）。
///
/// 所以 Apple Music 的取流一律先走这里：拿 trackId 直接换三档直链，
/// 拿不到（网络 / 服务端临时异常）再退回脚本自己的路子。
///
/// 服务端有一个「首次冷启动」特性：没人听过的曲子第一次请求会回
/// `429 生成中`，且这条响应要等 40 秒以上才回来。起播路径上不能等这么久，
/// 所以单档只给 6 秒；没换到就**后台预热一次**，用户第二次点同一首已经
/// 命中服务端缓存，秒开。
class AppleMusicDirect {
  AppleMusicDirect._();

  static const String _endpoint =
      'https://anime.xisb.cn/cit/v1/index.php/music/url';
  /// 网关 Key 密文存储，运行时还原，避免明文泄露在包里。
  static String get _apiKey => Secret.citApiKey;

  /// 直链有效期由服务端控制（约 1 小时），本地只做短缓存：
  /// 同一首反复起播 / 下载探测体积时不必重复换链。
  static final Map<String, _Hit> _cache = <String, _Hit>{};
  static const Duration _ttl = Duration(minutes: 8);

  /// 起播总预算：再多就会顶到上层 9 秒的取流硬超时。
  static const Duration _budget = Duration(milliseconds: 7000);

  /// 首档（无损）的独占窗口：超过这个时间就不再等它，直接降档出声。
  static const Duration _headWait = Duration(milliseconds: 2500);

  /// 单档最多等多久（缓存命中通常 0.3 秒内回）。
  static const Duration _perTry = Duration(milliseconds: 4500);

  /// 后台预热的并发上限：免得连点十几首把出站连接堆满。
  static int _warming = 0;

  static Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    'X-Api-Key': _apiKey,
    'User-Agent':
        'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36',
  };

  /// 宿主音质 → 服务端档位。Apple Music 只有三档：
  /// 无损（ALAC / FLAC）、320K（AAC 256）、128K（AAC 64）。
  static String _norm(String quality) {
    switch (quality) {
      case 'flac':
      case 'flac24bit':
      case 'hires':
      case 'master':
      case 'atmos':
      case 'atmos_plus':
        return 'flac';
      case '128k':
        return '128k';
      default:
        return '320k';
    }
  }

  /// 依次尝试 [qualities]，第一个换到直链的档位即为结果。
  ///
  /// 顺序由调用方给（首选档在前），这里不并发：高档没版权时服务端
  /// 会立刻回错误码，比竞速更省时间，也避免 320K 抢在无损前面回包。
  static Future<AppleMusicUrl?> resolve(
    String trackId,
    List<String> qualities,
  ) async {
    final id = trackId.trim();
    if (id.isEmpty) return null;
    final list = qualities.isEmpty
        ? const ['flac', '320k', '128k']
        : qualities;
    final order = <String>[];
    for (final q in list) {
      final nq = _norm(q);
      if (!order.contains(nq)) order.add(nq);
    }
    final first = order.first;
    final watch = Stopwatch()..start();
    // 无损（首档）只给 2.5 秒窗口：服务端对没生成过的曲子会挂着回
    // 「生成中」，一挂就是 40 秒，起播绝不能被它拖住。拿不到就立刻落到
    // 320K —— 320K 是即时转码，通常 0.3~4 秒内就回，先让歌出声；
    // 无损丢到后台预热，下次点同一首再拿真无损。
    final head = await _one(id, first, _headWait);
    if (head != null) return head;
    for (final nq in order.skip(1)) {
      final left = _budget.inMilliseconds - watch.elapsedMilliseconds;
      if (left < 1200) break;
      final wait = left < _perTry.inMilliseconds
          ? Duration(milliseconds: left)
          : _perTry;
      final hit = await _one(id, nq, wait);
      if (hit != null) {
        // 降档出声了：顺手把首档（无损）放后台生成，下次就能听到原档。
        _prewarm(id, first);
        return hit;
      }
    }
    // 一档都没换到：多半是服务端还在生成第一份。放后台等它，下次点
    // 同一首就直接命中，不再重复这一轮等待。
    _prewarm(id, first);
    return null;
  }

  static Future<AppleMusicUrl?> _one(
    String id,
    String quality,
    Duration wait,
  ) async {
    final key = '$id|$quality';
    final cached = _cache[key];
    if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
      return AppleMusicUrl(url: cached.url, quality: cached.quality);
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client
          .postUrl(Uri.parse(_endpoint))
          .timeout(wait);
      _headers.forEach(req.headers.set);
      final payload = utf8.encode(
        jsonEncode({'source': 'am', 'musicId': id, 'quality': quality}),
      );
      // 显式给长度：服务端不接受 chunked 请求体，缺这行会回 400。
      req.headers.contentLength = payload.length;
      req.add(payload);
      final resp = await req.close().timeout(wait);
      final body =
          await resp.transform(utf8.decoder).join().timeout(wait);
      if (resp.statusCode != 200) return null;
      final json = jsonDecode(body);
      if (json is! Map) return null;
      final code = json['code'];
      final url = '${json['url'] ?? ''}'.trim();
      if (code != 200 || url.isEmpty || !url.startsWith('http')) {
        if (code == 429) {
          debugPrint('Apple Music 直链生成中：$id / $quality');
        }
        return null;
      }
      _cache[key] = _Hit(url, quality, DateTime.now().add(_ttl));
      // 缓存别无限长：偶尔起播几十首也不会把内存堆起来。
      if (_cache.length > 60) {
        _cache.removeWhere((_, v) => !v.expiresAt.isAfter(DateTime.now()));
        if (_cache.length > 60) _cache.remove(_cache.keys.first);
      }
      return AppleMusicUrl(url: url, quality: quality);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// 后台预热：等几十秒让服务端把这份音频生成完，再取一次写进缓存。
  /// 失败就算了，纯粹是给「第二次点同一首」提速。
  static void _prewarm(String id, String quality) {
    if (_warming >= 2) return;
    _warming++;
    Future<void>.delayed(const Duration(seconds: 25), () async {
      try {
        await _one(id, quality, const Duration(seconds: 90));
      } catch (_) {
        // 预热失败不影响任何可见路径。
      } finally {
        _warming--;
      }
    });
  }
}

class AppleMusicUrl {
  const AppleMusicUrl({required this.url, required this.quality});

  final String url;

  /// 实际拿到的档位（flac / 320k / 128k），播放页与下载页据此显示。
  final String quality;
}

class _Hit {
  _Hit(this.url, this.quality, this.expiresAt);

  final String url;
  final String quality;
  final DateTime expiresAt;
}
