import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../core/app_config.dart';
import '../../services/platform_service.dart';

/// 赞助商品页（App 内嵌）。
///
/// 「立即赞助」不再唤起系统浏览器：选档位 → 弹赞赏码 → 支付登记 → 复制
/// 领取 QQ，整条流程都在软件里完成。赞赏码是页面内嵌的 base64 图片，
/// 长按或点右上角「保存」会存到系统相册，方便在微信 / 支付宝「扫一扫」
/// 里从相册选图识别，不用为了扫码把页面丢给外部浏览器。
///
/// 管理页（/license、/sponsor/admin）不允许从这里进入，避免普通用户
/// 在 App 内直接摸到卡密后台；右上角菜单保留「在浏览器打开 / 复制链接」
/// 作为网络异常时的兜底，默认不跳转。
class SponsorShopPage extends StatefulWidget {
  const SponsorShopPage({super.key});

  @override
  State<SponsorShopPage> createState() => _SponsorShopPageState();
}

class _SponsorShopPageState extends State<SponsorShopPage> {
  static const _bg = Color(0xFF0D0E12);
  static const _bar = Color(0xFF171820);
  static const _gold = Color(0xFFFFC24D);

  InAppWebViewController? _web;
  double _progress = 0;
  bool _loaded = false;
  bool _saving = false;
  String? _fatal;

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        duration: const Duration(seconds: 3),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// 返回键：网页还能回退就先回退网页，回不动了才退出本页。
  Future<void> _back() async {
    final web = _web;
    if (web != null) {
      try {
        if (await web.canGoBack()) {
          await web.goBack();
          return;
        }
      } catch (_) {}
    }
    if (mounted) Navigator.of(context).pop();
  }

  /// 取页面里的赞赏码（data:image/png;base64,...）存进系统相册。
  /// 不依赖长按回调带回来的 URL，直接从 DOM 读，data URI 也不会被
  /// WebView 截断。
  Future<void> _saveQr() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final web = _web;
      final src = web == null
          ? null
          : await web.evaluateJavascript(
              source: "(function(){var i=document.querySelector('.qr img');"
                  "return i?String(i.src):'';})()",
            );
      final s = src?.toString() ?? '';
      final comma = s.indexOf(',');
      if (!s.startsWith('data:image/') || comma < 0) {
        _toast('页面还没加载好，请稍后再试');
        return;
      }
      final Uint8List bytes = base64Decode(s.substring(comma + 1));
      final ok = await PlatformService.saveImageToGallery(
        bytes,
        name: 'qiyin_sponsor_qr.png',
      );
      _toast(ok
          ? '赞赏码已存到相册，可在微信/支付宝「扫一扫」里从相册选取'
          : '保存失败，可截图后在扫一扫里从相册选取');
    } catch (e) {
      _toast('保存失败，可截图后在扫一扫里从相册选取');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openInBrowser() async {
    final ok = await PlatformService.openUrl(AppConfig.sponsorUrl);
    if (ok) return;
    await Clipboard.setData(ClipboardData(text: AppConfig.sponsorUrl));
    _toast('赞助链接已复制，请粘贴到浏览器打开');
  }

  Future<void> _copyLink() async {
    await Clipboard.setData(ClipboardData(text: AppConfig.sponsorUrl));
    _toast('赞助链接已复制');
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_back());
      },
      child: Scaffold(
        backgroundColor: _bg,
        appBar: AppBar(
          backgroundColor: _bar,
          foregroundColor: Colors.white,
          elevation: 0,
          scrolledUnderElevation: 0,
          leading: IconButton(
            onPressed: _back,
            icon: const Icon(Icons.arrow_back_rounded),
            tooltip: '返回',
          ),
          title: const Text(
            '赞助支持',
            style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
          ),
          centerTitle: true,
          actions: [
            IconButton(
              onPressed: () => _web?.reload(),
              icon: const Icon(Icons.refresh_rounded, size: 21),
              tooltip: '刷新',
            ),
            IconButton(
              onPressed: _saving ? null : _saveQr,
              icon: const Icon(Icons.save_alt_rounded, size: 21),
              tooltip: '保存赞赏码到相册',
            ),
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert_rounded, size: 21),
              color: const Color(0xFF23242E),
              onSelected: (v) {
                if (v == 'browser') unawaited(_openInBrowser());
                if (v == 'copy') unawaited(_copyLink());
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'browser',
                  child: Text('在浏览器打开', style: TextStyle(fontSize: 13.5)),
                ),
                PopupMenuItem(
                  value: 'copy',
                  child: Text('复制赞助链接', style: TextStyle(fontSize: 13.5)),
                ),
              ],
            ),
          ],
          bottom: _progress > 0 && _progress < 1
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(2),
                  child: LinearProgressIndicator(
                    value: _progress,
                    minHeight: 2,
                    backgroundColor: Colors.transparent,
                    color: _gold,
                  ),
                )
              : null,
        ),
        body: Stack(
          children: [
            InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri(AppConfig.sponsorUrl)),
              initialSettings: InAppWebViewSettings(
                javaScriptEnabled: true,
                javaScriptCanOpenWindowsAutomatically: true,
                domStorageEnabled: true,
                databaseEnabled: true,
                thirdPartyCookiesEnabled: true,
                sharedCookiesEnabled: true,
                mediaPlaybackRequiresUserGesture: false,
                supportMultipleWindows: false,
                useShouldOverrideUrlLoading: true,
                mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
                useWideViewPort: false,
                loadWithOverviewMode: false,
                supportZoom: true,
                builtInZoomControls: true,
                displayZoomControls: false,
              ),
              onWebViewCreated: (controller) => _web = controller,
              onProgressChanged: (_, p) {
                if (!mounted) return;
                setState(() => _progress = p / 100.0);
              },
              onLoadStop: (_, __) {
                if (!mounted) return;
                setState(() {
                  _loaded = true;
                  _progress = 1;
                  _fatal = null;
                });
              },
              onReceivedError: (_, request, error) {
                if (!mounted || request.isForMainFrame != true) return;
                setState(() => _fatal = error.description.isEmpty
                    ? '页面加载失败（${error.type}）'
                    : error.description);
              },
              // 长按赞赏码直接存相册，省掉「截图 → 再找图」两步。
              onLongPressHitTestResult: (_, hit) {
                if (hit.type == InAppWebViewHitTestResultType.IMAGE_TYPE ||
                    hit.type ==
                        InAppWebViewHitTestResultType.SRC_IMAGE_ANCHOR_TYPE) {
                  unawaited(_saveQr());
                }
              },
              shouldOverrideUrlLoading: (_, action) async {
                final u = action.request.url?.toString() ?? '';
                if (u.isEmpty) return NavigationActionPolicy.ALLOW;
                final path = Uri.tryParse(u)?.path ?? '';
                // 卡密 / 赞助管理后台不允许在 App 内打开。
                if (path.startsWith('/license') ||
                    path.startsWith('/sponsor/admin')) {
                  _toast('管理页请在浏览器中访问');
                  return NavigationActionPolicy.CANCEL;
                }
                // mqq:// / weixin:// 之类的外部协议交给系统处理。
                if (!u.startsWith('http://') && !u.startsWith('https://')) {
                  unawaited(PlatformService.openUrl(u));
                  return NavigationActionPolicy.CANCEL;
                }
                return NavigationActionPolicy.ALLOW;
              },
            ),
            if (!_loaded && _fatal == null)
              const Positioned.fill(
                child: ColoredBox(
                  color: _bg,
                  child: Center(
                    child: SizedBox(
                      width: 26,
                      height: 26,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: _gold,
                      ),
                    ),
                  ),
                ),
              ),
            if (_fatal != null) _errorView(),
          ],
        ),
      ),
    );
  }

  Widget _errorView() {
    return Positioned.fill(
      child: ColoredBox(
        color: _bg,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.wifi_off_rounded, size: 42, color: _gold),
                const SizedBox(height: 14),
                const Text(
                  '赞助页暂时打不开',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _fatal ?? '',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xFF9A98A6),
                    fontSize: 12.5,
                    height: 1.6,
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: () {
                    setState(() {
                      _fatal = null;
                      _loaded = false;
                      _progress = 0;
                    });
                    _web?.reload();
                  },
                  icon: const Icon(Icons.refresh_rounded, size: 17),
                  label: const Text('重新加载'),
                  style: FilledButton.styleFrom(
                    backgroundColor: _gold,
                    foregroundColor: const Color(0xFF3A2408),
                  ),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _copyLink,
                  child: const Text(
                    '复制赞助链接',
                    style: TextStyle(color: _gold, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
