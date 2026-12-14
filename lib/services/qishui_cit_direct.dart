import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/secret.dart';

/// CIT 汽水直连（用户提供的新 key，实测 qs 三档整首）。
///
/// 为什么需要它：
///   · 自建车机网关 /api/qs/audio 对非 VIP 账号只回 30~60 秒试听链；
///   · 服务端 CIT key 池已清空，/lx/url 只能靠酷狗同曲兜底（时有时无）；
///   · CIT 官方直连 API 用 key 自带的 qs 权限，实测 flac/320k/128k
///     全部返回整首（30.8MB / 8.8MB / 2.2MB），稳定可靠。
///
/// 协议（对齐 anime.xisb.cn/cit/lx 脚本 v1.5.3）：
///   POST https://anime.xisb.cn/anime/cit/index.php/music/url
///     ?key=<key>&ver=1.5.3&ts=<秒>&nonce=<16hex>&sign=<hmac>
///   sign = HMAC-SHA256(hexDecode(SIGN_SECRET), "ts|nonce|songId|quality")
///   body = {source:'qs', musicId, quality, name, singer}
///   headers: X-Api-Key, Content-Type: application/json
class QishuiCitDirect {
  QishuiCitDirect._();

  static final QishuiCitDirect instance = QishuiCitDirect._();

  static const String _endpoint =
      'https://anime.xisb.cn/anime/cit/index.php/music/url';

  static String get _key => Secret.citQishuiKey;
  static String get _signSecret => Secret.citQishuiSign;

  /// hex 字符串 → 字节（CIT 签名密钥是 64 位 hex）。
  static Uint8List _hexBytes(String hex) {
    final out = <int>[];
    for (var i = 0; i + 1 < hex.length; i += 2) {
      out.add(int.parse(hex.substring(i, i + 2), radix: 16));
    }
    return Uint8List.fromList(out);
  }

  static String _nonce() {
    const hx = '0123456789abcdef';
    final r = Random.secure();
    return String.fromCharCodes(
      List<int>.generate(16, (_) => hx.codeUnitAt(r.nextInt(16))),
    );
  }

  static final Map<String, _Hit> _cache = <String, _Hit>{};
  static const Duration _ttl = Duration(minutes: 6);

  /// 取汽水整首直链。按用户所选档优先，失败逐级降级到可播档。
  /// 返回 (url, 实际档位)；全失败返回 null。
  static Future<({String url, String quality})?> resolve(
    String songId, {
    required String quality,
    String name = '',
    String artist = '',
  }) async {
    var id = songId.trim();
    final colon = id.lastIndexOf(':');
    if (colon >= 0) id = id.substring(colon + 1).trim();
    if (!RegExp(r'^\d{6,}$').hasMatch(id)) return null;

    final want = _norm(quality);
    final tries = <String>[want];
    for (final q in const ['flac', '320k', '128k']) {
      if (!tries.contains(q)) tries.add(q);
    }

    for (final grade in tries) {
      final ck = '$id|$grade';
      final hit = _cache[ck];
      if (hit != null && hit.at.isAfter(DateTime.now())) {
        return (url: hit.url, quality: grade);
      }
      final got = await _one(id, grade, name: name, artist: artist);
      if (got != null && got.isNotEmpty && got.startsWith('http')) {
        _cache[ck] = _Hit(got, DateTime.now().add(_ttl));
        if (_cache.length > 80) _cache.remove(_cache.keys.first);
        return (url: got, quality: grade);
      }
    }
    return null;
  }

  /// 宿主音质 → CIT qs 档位（qs 只支持 flac / 320k / 128k）。
  static String _norm(String quality) {
    switch (quality) {
      case 'flac':
      case 'flac24bit':
      case 'hires':
      case 'atmos':
      case 'master':
      case 'dts':
      case 'best':
        return 'flac';
      case '128k':
        return '128k';
      default:
        return '320k';
    }
  }

  static Future<String?> _one(
    String id,
    String grade, {
    required String name,
    required String artist,
  }) async {
    try {
      final ts = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
      final nonce = _nonce();
      final msg = utf8.encode('$ts|$nonce|$id|$grade');
      final sign = Hmac(sha256, _hexBytes(_signSecret)).convert(msg).toString();
      final uri = Uri.parse(
        '$_endpoint?key=${Uri.encodeComponent(_key)}'
        '&ver=1.5.3&ts=$ts&nonce=$nonce&sign=$sign',
      );
      final body = utf8.encode(jsonEncode(<String, dynamic>{
        'source': 'qs',
        'musicId': id,
        'quality': grade,
        'name': name,
        'singer': artist,
      }));
      final req = await HttpClient()
          .postUrl(uri)
          .timeout(const Duration(seconds: 5));
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('X-Api-Key', _key);
      // 产品来源标识：CIT 日志按 UA 区分气泡水Pro/栖音手机版（UA 不参与签名校验）
      req.headers.set('User-Agent', 'lx-qiyin/1.48');
      req.headers.contentLength = body.length;
      req.add(body);
      final resp = await req.close().timeout(const Duration(seconds: 8));
      final text = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) return null;
      final j = jsonDecode(text);
      if (j is! Map || int.tryParse('${j['code']}') != 200) return null;
      return '${j['url'] ?? ''}'.trim();
    } catch (_) {
      return null;
    }
  }
}

class _Hit {
  _Hit(this.url, this.at);

  final String url;
  final DateTime at;
}
