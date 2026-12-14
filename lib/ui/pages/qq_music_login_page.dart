import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../services/cloud_daily_service.dart';

/// QQ 音乐登录：内嵌官方网页登录页（扫码 / 手机号验证码）。
///
/// QQ 音乐的登录凭据不在 Cookie 的 `userid/token` 上，而是 `uin` +
/// `qm_keyst`（部分场景叫 `qqmusic_key`），并且分散在 `.qq.com` 各子域。
/// 所以这里登录成功后把多个域的 Cookie 合并成一段保存，供云播推荐接口使用。
class QqMusicLoginPage extends StatefulWidget {
  const QqMusicLoginPage({super.key});

  @override
  State<QqMusicLoginPage> createState() => _QqMusicLoginPageState();
}

class _QqMusicLoginPageState extends State<QqMusicLoginPage> {
  static const Color _brand = Color(0xFF12B860);
  static const Color _brandDeep = Color(0xFF0A8F49);

  static const String _pcUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  static const String _mobileUa =
      'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

  static const List<String> _cookieUrls = <String>[
    'https://y.qq.com/',
    'https://i.y.qq.com/',
    'https://u.y.qq.com/',
    'https://c.y.qq.com/',
    'https://music.qq.com/',
    'https://qq.com/',
    'https://ptlogin2.qq.com/',
    'https://ssl.ptlogin2.qq.com/',
    'https://graph.qq.com/',
  ];

  late final InAppWebViewController _controller;
  late bool _desktopUa = true;
  double _progress = 0;
  bool _saving = false;
  bool _autoSaved = false;
  bool _detected = false;
  String? _hint;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _poll = Timer.periodic(const Duration(milliseconds: 1800), (_) {
      if (!_detected) unawaited(_checkLogin());
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _reload() async {
    setState(() {
      _progress = 0;
      _hint = null;
    });
    try {
      await _controller.loadUrl(
        urlRequest: URLRequest(url: WebUri('https://y.qq.com/')),
      );
    } catch (_) {}
  }

  Future<void> _toggleUa() async {
    setState(() => _desktopUa = !_desktopUa);
    try {
      await _controller.setSettings(
        settings: InAppWebViewSettings(
          userAgent: _desktopUa ? _pcUa : _mobileUa,
          useShouldOverrideUrlLoading: false,
        ),
      );
    } catch (_) {}
    await _reload();
  }

  /// 把各子域的 Cookie 合并成一段 `k=v; k=v`。
  Future<String> _collectCookie() async {
    final jar = <String, String>{};
    void put(String key, String value) {
      final k = key.trim();
      final v = value.trim();
      if (k.isEmpty || v.isEmpty) return;
      if (k.toLowerCase().startsWith('__')) return;
      final lower = k.toLowerCase();
      if (jar.keys.any((String e) => e.toLowerCase() == lower)) return;
      jar[k] = v;
    }

    for (final url in _cookieUrls) {
      try {
        final list = await CookieManager.instance().getCookies(url: WebUri(url));
        for (final c in list) {
          put(c.name, c.value);
        }
      } catch (_) {}
    }
    try {
      final raw = await _controller.evaluateJavascript(source: 'document.cookie');
      if (raw is String && raw.trim().isNotEmpty) {
        for (final part in raw.split(';')) {
          final i = part.indexOf('=');
          if (i <= 0) continue;
          put(part.substring(0, i), part.substring(i + 1));
        }
      }
    } catch (_) {}
    return jar.entries
        .map((MapEntry<String, String> e) => '${e.key}=${e.value}')
        .join('; ');
  }

  Future<void> _checkLogin({bool manual = false}) async {
    if (_saving) return;
    final raw = await _collectCookie();
    final ok = CloudDailyService.instance.looksValid(
      CloudDailyProvider.qq,
      raw,
    );
    if (ok != _detected && mounted) {
      setState(() {
        _detected = ok;
        if (ok) _hint = null;
      });
    }
    if (ok && !_autoSaved && !_saving) {
      _autoSaved = true;
      Future<void>.delayed(const Duration(milliseconds: 1200), () {
        if (mounted && !_saving) unawaited(_save(auto: true));
      });
    }
    if (manual && !ok) {
      if (!mounted) return;
      setState(() => _hint = '还没检测到登录态：请先在页面上完成扫码或验证码登录');
    }
  }

  Future<void> _save({bool auto = false}) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _hint = null;
    });
    try {
      final raw = await _collectCookie();
      if (raw.trim().isEmpty) {
        if (!mounted) return;
        setState(() {
          _saving = false;
          _hint = '没读到任何凭据：请先在网页上完成扫码或验证码登录';
        });
        return;
      }
      if (!CloudDailyService.instance.looksValid(CloudDailyProvider.qq, raw)) {
        setState(() => _saving = false);
        if (auto) return;
        final go = await _confirmForce();
        if (go != true || !mounted) return;
        setState(() => _saving = true);
      }
      await CloudDailyService.instance.setCookie(CloudDailyProvider.qq, raw);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _hint = '保存失败：$e';
      });
    }
  }

  Future<bool?> _confirmForce() {
    return showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('没识别到登录态'),
        content: const Text(
          '没从网页里找到 QQ 音乐的登录凭据（uin / qm_keyst），可能还没登录成功。\n'
          '仍然保存当前凭据吗？',
          style: TextStyle(fontSize: 13.5, height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('继续登录'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('仍然保存'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Scaffold(
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFF0D1117)
          : const Color(0xFFF7F8FA),
      body: SafeArea(
        bottom: false,
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
              child: Row(
                children: <Widget>[
                  _circleButton(
                    colors,
                    Icons.arrow_back_ios_new_rounded,
                    () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'QQ音乐登录',
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                            color: colors.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '用 QQ 音乐 App 扫码，或切到「手机号验证码」登录',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: colors.onSurfaceVariantSummary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _circleButton(
                    colors,
                    _desktopUa
                        ? Icons.smartphone_rounded
                        : Icons.desktop_windows_rounded,
                    _toggleUa,
                    tip: _desktopUa ? '切到手机版' : '切到电脑版',
                  ),
                  const SizedBox(width: 8),
                  _circleButton(colors, Icons.refresh_rounded, _reload),
                ],
              ),
            ),
            SizedBox(
              height: 2,
              child: LinearProgressIndicator(
                value: _progress == 0 ? null : _progress,
                minHeight: 2,
                backgroundColor: Colors.transparent,
                valueColor: const AlwaysStoppedAnimation<Color>(_brand),
              ),
            ),
            Expanded(
              child: Stack(
                children: <Widget>[
                  InAppWebView(
                    initialUrlRequest: URLRequest(
                      url: WebUri('https://y.qq.com/'),
                    ),
                    initialSettings: InAppWebViewSettings(
                      userAgent: _pcUa,
                      javaScriptEnabled: true,
                      domStorageEnabled: true,
                      thirdPartyCookiesEnabled: true,
                      sharedCookiesEnabled: true,
                      useShouldOverrideUrlLoading: false,
                      supportMultipleWindows: false,
                      mediaPlaybackRequiresUserGesture: false,
                    ),
                    onWebViewCreated: (InAppWebViewController controller) {
                      _controller = controller;
                    },
                    onProgressChanged: (_, int progress) {
                      if (mounted) setState(() => _progress = progress / 100);
                    },
                    onLoadStop: (_, __) => unawaited(_checkLogin()),
                  ),
                  if (_hint != null)
                    Positioned(
                      top: 12,
                      left: 16,
                      right: 16,
                      child: _banner(colors, _hint!),
                    ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
              decoration: BoxDecoration(
                color: colors.surfaceContainer,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(22),
                ),
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Icon(
                              _detected
                                  ? Icons.check_circle_rounded
                                  : Icons.info_outline_rounded,
                              size: 15,
                              color: _detected ? const Color(0xFF25B36B) : _brand,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              _detected ? '已登录，正在读取每日推荐…' : '扫码 / 验证码登录后自动识别',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: _detected
                                    ? const Color(0xFF25B36B)
                                    : colors.onSurface,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '凭据只保存在本机，用于读取你自己的每日推荐',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: colors.onSurfaceVariantSummary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  GestureDetector(
                    onTap: _saving ? null : _save,
                    child: Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 22),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(22),
                        gradient: const LinearGradient(
                          colors: <Color>[_brand, _brandDeep],
                          begin: Alignment.centerLeft,
                          end: Alignment.centerRight,
                        ),
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: _brand.withValues(alpha: 0.32),
                            blurRadius: 14,
                            offset: const Offset(0, 6),
                          ),
                        ],
                      ),
                      child: _saving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text(
                              '完成登录',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _circleButton(
    MiuixColors colors,
    IconData icon,
    VoidCallback onTap, {
    String? tip,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Tooltip(
        message: tip ?? '',
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: colors.surfaceContainer,
          ),
          child: Icon(icon, size: 18, color: colors.onSurface),
        ),
      ),
    );
  }

  Widget _banner(MiuixColors colors, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF1C232C)
            : Colors.white,
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 11.5, color: colors.onSurface),
      ),
    );
  }
}
