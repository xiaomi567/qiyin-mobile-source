import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// 抖音/汽水网页登录：内嵌 WebView，用户扫码或账号登录后，
/// 从 Cookie 里抓 `sessionid` 回传给账号页。
///
/// 说明：汽水 App 的 passport 接口有 SDK 签名校验（error_code 14/16），
/// 纯 HTTP 拿不到二维码，只能走网页登录通道。
class QishuiWebLoginPage extends StatefulWidget {
  const QishuiWebLoginPage({super.key});

  @override
  State<QishuiWebLoginPage> createState() => _QishuiWebLoginPageState();
}

class _QishuiWebLoginPageState extends State<QishuiWebLoginPage> {
  /// 直接打开汽水网页版，登录后拿到的是汽水域的 sessionid（插件要的就是它）
  static const _start = 'https://music.douyin.com/qishui/';
  static const _red = Color(0xFFFF2D55);

  Timer? _timer;
  bool _saving = false;
  double _progress = 0;

  @override
  void initState() {
    super.initState();
    // 每 2 秒扫一次 Cookie，出现 sessionid 就收工
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _checkCookie());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _checkCookie() async {
    if (_saving) return;
    try {
      final cm = CookieManager.instance();
      for (final host in <String>[
        'https://music.douyin.com',
        'https://api.qishui.com',
        'https://qishui.douyin.com',
        'https://www.douyin.com',
      ]) {
        final cookies = await cm.getCookies(url: WebUri(host));
        for (final c in cookies) {
          if ((c.name == 'sessionid' || c.name == 'sessionid_ss') &&
              c.value.trim().length > 10) {
            _saving = true;
            _timer?.cancel();
            if (mounted) Navigator.of(context).pop(c.value.trim());
            return;
          }
        }
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        foregroundColor: const Color(0xFF1C1C1E),
        title: const Text('抖音扫码登录',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        actions: [
          TextButton(
            onPressed: _checkCookie,
            child: const Text('已完成登录',
                style: TextStyle(color: _red, fontSize: 13.5)),
          ),
        ],
        bottom: _progress > 0 && _progress < 1
            ? PreferredSize(
                preferredSize: const Size.fromHeight(2),
                child: LinearProgressIndicator(
                  value: _progress,
                  minHeight: 2,
                  backgroundColor: Colors.transparent,
                  color: _red,
                ),
              )
            : null,
      ),
      body: InAppWebView(
        initialUrlRequest: URLRequest(url: WebUri(_start)),
        initialSettings: InAppWebViewSettings(
          javaScriptEnabled: true,
          domStorageEnabled: true,
          thirdPartyCookiesEnabled: true,
          sharedCookiesEnabled: true,
          mediaPlaybackRequiresUserGesture: false,
          userAgent:
              'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
        ),
        onProgressChanged: (_, p) => setState(() => _progress = p / 100),
        onLoadStop: (_, __) => _checkCookie(),
      ),
    );
  }
}
