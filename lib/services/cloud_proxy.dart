import 'dart:convert';
import 'dart:io';

import 'cloud_drive_service.dart';

/// 网盘直链的本地转发代理。
///
/// 为什么不把直链直接交给播放器：
/// 夸克 / 123 的下载地址几乎都会 302 到另一条 CDN，ExoPlayer 跟随重定向
/// 时会把自定义的 UA / Referer / Cookie 丢掉，CDN 于是回 403 —— 表现就是
/// 「文件列表能加载、点播放就失败」。
///
/// 这里在 127.0.0.1 起一个极简代理：由它带着完整的头去取流（重定向、Cookie
/// 都在 App 进程内完成），并把播放器的 Range 请求原样透传，播放器只需要连
/// 本机地址，seek 也正常。
class CloudProxy {
  CloudProxy._();

  static final CloudProxy instance = CloudProxy._();

  HttpServer? _server;
  Future<int>? _starting;

  static const _pcUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  static const _mobileUa =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

  Future<int> ensureStarted() async {
    final s = _server;
    if (s != null) return s.port;
    return _starting ??= _start();
  }

  Future<int> _start() async {
    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
      shared: true,
    );
    server.listen(_handle, onError: (Object _) {});
    _server = server;
    return server.port;
  }

  /// 把网盘直链包装成本地代理地址。
  Future<String> wrap(String directUrl, CloudProvider provider) async {
    final port = await ensureStarted();
    final token = Uri.encodeQueryComponent(
      base64Url.encode(utf8.encode(directUrl)),
    );
    return 'http://127.0.0.1:$port/stream?u=$token&p=${provider.key}';
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    HttpClient? client;
    try {
      final raw = req.uri.queryParameters['u'];
      if (raw == null || raw.isEmpty) {
        res.statusCode = 400;
        await res.close();
        return;
      }
      final target = utf8.decode(
        base64Url.decode(base64Url.normalize(raw)),
      );
      final provider = req.uri.queryParameters['p'] == 'quark'
          ? CloudProvider.quark
          : CloudProvider.pan123;

      client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 15)
        ..idleTimeout = const Duration(seconds: 20);

      // 自己跟 302：Dart 自动跳转会把自定义头丢掉，123 的 CDN 于是 403。
      var uri = Uri.parse(target);
      var rs = await _send(client, req, uri, provider);
      // 123 的直链是按「签发时的平台」校验的：download_info 走 android 端，
      // 这里依次换 UA、再去 Referer 各试一次 —— 表现就是「能列文件、播放失败」。
      if (rs.statusCode == 403 || rs.statusCode == 401) {
        await rs.drain<void>();
        rs = await _send(client, req, uri, provider, mobile: true);
      }
      if (rs.statusCode == 403 || rs.statusCode == 401) {
        await rs.drain<void>();
        rs = await _send(client, req, uri, provider, bare: true);
      }
      var hops = 0;
      while (rs.isRedirect && hops < 5) {
        final loc = rs.headers.value(HttpHeaders.locationHeader);
        await rs.drain<void>();
        if (loc == null || loc.isEmpty) break;
        uri = uri.resolve(loc);
        rs = await _send(client, req, uri, provider);
        hops++;
      }

      res.statusCode = rs.statusCode;
      for (final name in const <String>[
        'content-type',
        'content-length',
        'content-range',
        'accept-ranges',
        'etag',
        'last-modified',
      ]) {
        final v = rs.headers.value(name);
        if (v != null) res.headers.set(name, v);
      }
      await res.addStream(rs);
      await res.close();
    } catch (_) {
      try {
        res.statusCode = 502;
        await res.close();
      } catch (_) {}
    } finally {
      client?.close(force: true);
    }
  }

  Future<HttpClientResponse> _send(
    HttpClient client,
    HttpRequest req,
    Uri uri,
    CloudProvider provider, {
    bool mobile = false,
    bool bare = false,
  }) async {
    final rq = await client.openUrl(
      req.method == 'HEAD' ? 'HEAD' : 'GET',
      uri,
    );
    rq.followRedirects = false;
    // 与取直链时用的 UA 保持一致（123 也走桌面 UA，否则 CDN 403）
    rq.headers.set('User-Agent', mobile ? _mobileUa : _pcUa);
    rq.headers.set('Accept', '*/*');
    // 音频不需要压缩，避免上游回 gzip 后长度对不上
    rq.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    // 123 的 CDN 只认网盘自己的 Referer（yun.123pan.com），
    // 陌生 Referer 反而会被 403；bare 模式干脆一个都不发。
    if (!bare) {
      final is123 = !provider.isQuark;
      rq.headers.set(
        'Referer',
        is123 ? 'https://yun.123pan.com/' : 'https://pan.quark.cn/',
      );
      rq.headers.set(
        'Origin',
        is123 ? 'https://yun.123pan.com' : 'https://pan.quark.cn',
      );
    }
    // Cookie 只回给网盘自家域名，CDN 域名带上反而可能被拒
    final host = uri.host.toLowerCase();
    final ownHost = provider.isQuark
        ? host.contains('quark')
        : (host.contains('123pan') || host.contains('123684') ||
            host.contains('123865') || host.contains('123912'));
    if (ownHost) {
      try {
        final ck = await CloudDriveService.instance.cookie(provider);
        if (ck.isNotEmpty) rq.headers.set('Cookie', ck);
      } catch (_) {}
    }
    // Range 必须透传，否则播放器无法拖进度（也不会分段缓冲）
    final range = req.headers.value(HttpHeaders.rangeHeader);
    if (range != null) rq.headers.set(HttpHeaders.rangeHeader, range);
    return rq.close();
  }
}
