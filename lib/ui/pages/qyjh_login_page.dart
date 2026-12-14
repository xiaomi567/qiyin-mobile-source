import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../core/app_config.dart';
import 'player_page.dart';

/// 聚合源账号登录：内嵌服务端网页（QQ 扫码 / 网易云 · 酷狗 Cookie）。
///
/// 为什么放在网页而不是 App 原生：cookie 只存服务端，客户端脚本启动时
/// 自动拉取注入（[QishuiLogin] 那套要写本地，这里换账号只需网页点一下）。
class QyjhLoginPage extends StatefulWidget {
  const QyjhLoginPage({super.key});

  @override
  State<QyjhLoginPage> createState() => _QyjhLoginPageState();
}

class _QyjhLoginPageState extends State<QyjhLoginPage> {
  InAppWebViewController? _controller;
  double _progress = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('聚合源账号登录'),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _controller?.reload(),
          ),
        ],
      ),
      body: Stack(
        children: [
          InAppWebView(
            initialUrlRequest: URLRequest(url: WebUri(AppConfig.qyjhLoginUrl)),
            initialSettings: InAppWebViewSettings(
              javaScriptEnabled: true,
              domStorageEnabled: true,
              databaseEnabled: true,
              useHybridComposition: true,
              supportZoom: false,
              transparentBackground: false,
              mediaPlaybackRequiresUserGesture: false,
            ),
            onWebViewCreated: (c) => _controller = c,
            onProgressChanged: (c, p) {
              if (mounted) setState(() => _progress = p / 100);
            },
          ),
          if (_progress < 1)
            Align(
              alignment: Alignment.topCenter,
              child: LinearProgressIndicator(
                value: _progress == 0 ? null : _progress,
                minHeight: 2,
              ),
            ),
        ],
      ),
    );
  }
}

/// 打开聚合源账号登录页（音源配置页 AppBar 用）。
Future<void> openQyjhLogin(BuildContext context) {
  return Navigator.of(context).push(appleRoute<void>(const QyjhLoginPage()));
}
