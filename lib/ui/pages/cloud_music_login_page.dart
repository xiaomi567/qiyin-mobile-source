import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../services/cloud_music_service.dart';
import 'cloud_music_page.dart';

/// 云盘账号登录：内嵌官方网页登录页。
///
/// 网易云 / 酷狗 的网页登录本身就同时提供「扫码登录」与「手机验证码登录」，
/// 直接复用官方页面比自研二维码轮询更稳（不会被风控、不需要签名算法），
/// 登录成功后从 WebView 的 Cookie 仓库里取出整段 Cookie 保存。
class CloudMusicLoginPage extends StatefulWidget {
  const CloudMusicLoginPage({super.key, required this.provider});

  final CloudMusicProvider provider;

  @override
  State<CloudMusicLoginPage> createState() => _CloudMusicLoginPageState();
}

class _CloudMusicLoginPageState extends State<CloudMusicLoginPage> {
  static const String _pcUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  static const String _mobileUa =
      'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36';

  late final InAppWebViewController _controller;
  late bool _desktopUa = true;
  double _progress = 0;
  bool _saving = false;
  bool _autoSaved = false;
  bool _detected = false;
  bool _slow = false;
  String? _hint;
  Timer? _poll;
  int _routeIndex = 0;

  CloudMusicProvider get _provider => widget.provider;

  /// 从网络请求里顺带抓到的凭据，持久保存到本次页面生命周期。
  final Map<String, String> _harvested = <String, String>{};

  List<String> get _routes => _provider == CloudMusicProvider.netease
      ? const <String>['https://music.163.com/#/login', 'https://music.163.com/']
      : const <String>[
          'https://www.kugou.com/?login=1',
          'https://www.kugou.com/',
        ];

  List<String> get _cookieUrls => _provider == CloudMusicProvider.netease
      ? const <String>[
          'https://music.163.com/',
          'https://music.163.com',
          'https://m.music.163.com/',
        ]
      : const <String>[
          'https://www.kugou.com/',
          'https://m.kugou.com/',
          'https://login.kugou.com/',
          'https://passport.kugou.com/',
          'https://user.kugou.com/',
          'https://t1.kugou.com/',
          'https://wwwapi.kugou.com/',
        ];

  String get _title => _provider == CloudMusicProvider.netease
      ? '网易云音乐登录'
      : '酷狗音乐登录';

  String get _subtitle => _provider == CloudMusicProvider.netease
      ? '用网易云 App 扫码，或切到「手机号验证码」登录'
      : '用酷狗 App 扫码，或切到「手机号验证码」登录';

  @override
  void initState() {
    super.initState();
    _poll = Timer.periodic(const Duration(milliseconds: 1600), (_) {
      if (!_detected) unawaited(_checkLogin());
    });
    Future<void>.delayed(const Duration(seconds: 12), () {
      if (!mounted) return;
      if (!_detected && _progress < 0.95) setState(() => _slow = true);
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
      _slow = false;
      _hint = null;
    });
    try {
      await _controller.loadUrl(
        urlRequest: URLRequest(url: WebUri(_routes[_routeIndex])),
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

  Future<void> _nextRoute() async {
    if (_routeIndex >= _routes.length - 1) return;
    _routeIndex++;
    await _reload();
  }

  /// 从 WebView 的 Cookie 仓库 + document.cookie + localStorage 里拼出凭据。
  ///
  /// 酷狗官网登录后凭据不一定落在 userid/token 上，可能是 KugooID+t 或
  /// 复合 KuGoo 串，字段也可能只存在 localStorage 里，所以这里做全量收集，
  /// 归一化交给 CloudMusicService.normalizeKugouCookie 统一处理。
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

    // 当前页面的 cookie（含 HttpOnly 之外的脚本可读项）
    try {
      final raw = await _controller.evaluateJavascript(source: 'document.cookie');
      if (raw is String && raw.trim().isNotEmpty) _mergeCookieText(jar, raw);
    } catch (_) {}

    // 登录过程中网络请求 / 响应里出现的 userid + token（最可靠的一路）
    try {
      final blob = await _controller.evaluateJavascript(
        source: '(window.__miuCred || []).join("\\n@@\\n")',
      );
      if (blob is String && blob.isNotEmpty) {
        // 优先取「同一条响应里 uid + token 齐全」的那条，避免跨请求拼错
        String? pair;
        final fallback = <String, String>{};
        for (final seg in blob.split('\n@@\n')) {
          final one = <String, String>{};
          _harvestText(seg, one);
          if (one.length >= 2) {
            pair = seg;
            _harvested.addAll(one);
            break;
          }
          fallback.addAll(one);
        }
        if (pair == null && fallback.length >= 2) _harvested.addAll(fallback);
      }
    } catch (_) {}

    // 页面渲染内容里的 userid / token（网页把登录信息内联在 HTML 里时会命中）
    try {
      final page = await _controller.evaluateJavascript(source: _pageProbe);
      if (page is String && page.isNotEmpty) _harvestText(page, jar);
    } catch (_) {}

    // localStorage 里常存 user_info / token（酷狗、网易云都会）
    try {
      final js = await _controller.evaluateJavascript(source: _localStorageProbe);
      if (js is String && js.trim().isNotEmpty && js.trim() != 'null') {
        final picked = jsonDecode(js);
        if (picked is Map) {
          for (final e in picked.entries) {
            put('${e.key}', '${e.value}');
          }
        }
      }
    } catch (_) {}

    // 网络请求里抓到的凭据优先级最高，覆盖 Cookie / 存储里的同名项
    _harvested.forEach((String k, String v) {
      jar.removeWhere((String e, _) => e.toLowerCase() == k.toLowerCase());
      jar[k] = v;
    });

    return jar.entries
        .map((MapEntry<String, String> e) => '${e.key}=${e.value}')
        .join('; ');
  }

  void _mergeCookieText(Map<String, String> jar, String raw) {
    for (final part in raw.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      final k = part.substring(0, idx).trim();
      final v = part.substring(idx + 1).trim();
      if (k.isEmpty || v.isEmpty) continue;
      final lower = k.toLowerCase();
      if (jar.keys.any((String e) => e.toLowerCase() == lower)) continue;
      jar[k] = v;
    }
  }

  static const String _pageProbe = r"""
(function () {
  var out = [];
  function push(v) {
    try { if (v) out.push(typeof v === 'string' ? v : JSON.stringify(v)); } catch (e) {}
  }
  try { if (window.__INITIAL_STATE__) push(window.__INITIAL_STATE__); } catch (e) {}
  try { if (window.__NUXT__) push(window.__NUXT__); } catch (e) {}
  try { if (window.g_user) push(window.g_user); } catch (e) {}
  try { if (window.userInfo) push(window.userInfo); } catch (e) {}
  try {
    var h = document.documentElement.innerHTML.slice(0, 300000);
    var i = h.search(/userid/i);
    if (i >= 0) out.push(h.slice(Math.max(0, i - 300), i + 500));
    var j = h.search(/kugouid/i);
    if (j >= 0) out.push(h.slice(Math.max(0, j - 300), j + 500));
  } catch (e) {}
  return out.join('\n@@\n').slice(0, 40000);
})()
""";

  static const String _hookJs = r"""
(function () {
  if (window.__miuHook) return 'ok';
  window.__miuHook = 1;
  window.__miuCred = window.__miuCred || [];
  function grab(t) {
    if (!t) return;
    t = String(t);
    if (t.length > 30000) t = t.slice(0, 30000);
    if (t.indexOf('userid') < 0 && t.indexOf('token') < 0 && t.indexOf('"t"') < 0) return;
    if (window.__miuCred.length < 60) window.__miuCred.push(t);
  }
  try {
    var of = window.fetch;
    if (of) {
      window.fetch = function () {
        var p = of.apply(this, arguments);
        try {
          p.then(function (r) {
            try { r.clone().text().then(grab); } catch (e) {}
          });
        } catch (e) {}
        return p;
      };
    }
  } catch (e) {}
  try {
    var XO = XMLHttpRequest.prototype.open;
    var XS = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function (m, u) {
      this.__miuUrl = u;
      return XO.apply(this, arguments);
    };
    XMLHttpRequest.prototype.send = function (b) {
      try {
        if (b) grab(b);
        if (this.__miuUrl) grab(String(this.__miuUrl).slice(0, 2000));
      } catch (e) {}
      this.addEventListener('load', function () {
        try { grab(this.responseText); } catch (e) {}
      });
      return XS.apply(this, arguments);
    };
  } catch (e) {}
  return 'ok';
})()
""";

  static const String _localStorageProbe = r"""
(function () {
  var out = {};
  function setIf(k, v) {
    if (!v) return;
    var s = String(v);
    if (s.length > 400) return;
    if (!out[k]) out[k] = s;
  }
  function dig(obj) {
    if (!obj || typeof obj !== 'object') return;
    for (var key in obj) {
      if (!Object.prototype.hasOwnProperty.call(obj, key)) continue;
      var val = obj[key];
      var lk = String(key).toLowerCase();
      if (val && typeof val === 'object') { dig(val); continue; }
      if (val === null || val === undefined) continue;
      if (lk === 'userid' || lk === 'user_id' || lk === 'kugouid') setIf('userid', val);
      if (lk === 'token' || lk === 'kugootoken') setIf('token', val);
      if (lk === 't') setIf('token', val);
      if (lk === 'dfid' || lk === 'kg_dfid') setIf('dfid', val);
      if (lk === 'mid' || lk === 'kg_mid') setIf('mid', val);
    }
  }
  try {
    for (var i = 0; i < localStorage.length; i++) {
      var k = localStorage.key(i) || '';
      var v = localStorage.getItem(k) || '';
      var lk = k.toLowerCase();
      if (lk === 'userid' || lk === 'user_id' || lk === 'kugouid') setIf('userid', v);
      if (lk === 'token' || lk === 't') setIf('token', v);
      if (lk === 'dfid' || lk === 'kg_dfid') setIf('dfid', v);
      if (lk === 'mid' || lk === 'kg_mid') setIf('mid', v);
      if (v.length && v.length < 4000 && (v.charAt(0) === '{' || v.charAt(0) === '[')) {
        try { dig(JSON.parse(v)); } catch (e) {}
      }
    }
  } catch (e) {}
  return JSON.stringify(out);
})()
""";

  /// 注入 XHR / fetch 钩子，把登录接口的响应攒到 window.__miuCred。
  /// 酷狗网页登录成功时，返回的 JSON 里必然带 userid 与 token，
  /// 这是拿身份最稳的一路（比只读 Cookie 靠谱得多）。
  Future<void> _injectHook() async {
    try {
      await _controller.evaluateJavascript(source: _hookJs);
    } catch (_) {}
  }

  void _harvestUrl(String url) {
    if (url.isEmpty) return;
    final jar = <String, String>{};
    _harvestText(url, jar);
    // 必须成对才算数：单独抓到的 userid 或 token 可能来自不同请求，
    // 拼在一起会得到「uid 与 token 不匹配」的无效登录态。
    if (jar.length < 2) return;
    _harvested.addAll(jar);
  }

  /// 从任意文本（URL、JSON、表单体）里抠出 userid / token。
  void _harvestText(String text, Map<String, String> jar) {
    if (text.isEmpty) return;
    String find(List<String> keys, {bool hex = false}) {
      for (final k in keys) {
        // "userid":123 / userid=123 / "key":"value"
        final quoted = RegExp(
          '"?${RegExp.escape(k)}"\\s*[:=]\\s*"?'
          '${hex ? r'([0-9a-zA-Z]{24,128})' : r'(\d{1,12})'}',
        ).firstMatch(text);
        if (quoted != null) return quoted.group(1)!;
        if (hex) {
          final q2 = RegExp(
            '[?&;]${RegExp.escape(k)}=([0-9a-zA-Z]{24,128})',
          ).firstMatch(text);
          if (q2 != null) return q2.group(1)!;
        }
      }
      return '';
    }

    final uid = find(<String>['userid', 'kugouid', 'user_id']);
    final token = find(<String>['token'], hex: true);
    if (uid.isNotEmpty && uid != '0') jar['userid'] = uid;
    if (token.isNotEmpty) jar['token'] = token;
    // 只在 URL 的 ?t= 里认令牌；JSON 里的 "t" 常见于歌曲 hash，误用会判登录失效
    if (token.isEmpty) {
      final q = RegExp(r'[?&]t=([0-9a-zA-Z]{24,128})').firstMatch(text);
      if (q != null) jar['token'] = q.group(1)!;
    }
  }

  Future<void> _checkLogin({bool manual = false}) async {
    if (_saving) return;
    final raw = await _collectCookie();
    final ok = _isLoggedIn(raw);
    if (ok != _detected && mounted) {
      setState(() {
        _detected = ok;
        if (ok) _hint = null;
      });
    }
    // 首次检测到登录态就自动保存返回，避免用户反复戳「完成登录」却不动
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

  bool _isLoggedIn(String raw) =>
      CloudMusicService.instance.looksValid(_provider, raw);

  Future<void> _save({bool auto = false}) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _hint = null;
    });
    try {
      final raw = await _collectCookie();
      if (!_isLoggedIn(raw)) {
        if (!mounted) return;
        if (raw.trim().isEmpty) {
          setState(() {
            _saving = false;
            _hint = '没读到任何凭据：请先在网页上完成扫码或验证码登录';
          });
          return;
        }
        // 凭据字段千奇百怪，找不到明确登录态时给用户一次自己决定的机会，
        // 不允许直接卡在登录页——否则会出现“点了完成登录但不动”。
        setState(() => _saving = false);
        if (auto) return;
        final go = await _confirmForce();
        if (go != true || !mounted) return;
        setState(() => _saving = true);
      }
      await CloudMusicService.instance.setCookie(_provider, raw);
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
        content: Text(
          '没从网页里找到 ${_provider.label} 的登录凭据，可能还没登录成功。\n'
          '仍要用当前凭据进入云盘吗？（若确实没登录，会提示登录失效）',
          style: const TextStyle(fontSize: 13.5, height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('继续登录'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('仍然进入'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final brand = _provider.brand;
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
                          _title,
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                            color: colors.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _subtitle,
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
                valueColor: AlwaysStoppedAnimation<Color>(brand),
              ),
            ),
            Expanded(
              child: Stack(
                children: <Widget>[
                  InAppWebView(
                    initialUrlRequest: URLRequest(url: WebUri(_routes[0])),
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
                    onLoadStart: (_, WebUri? url) {
                      unawaited(_injectHook());
                    },
                    onLoadStop: (_, __) {
                      unawaited(_injectHook());
                      unawaited(_checkLogin());
                    },
                    shouldInterceptRequest:
                        (InAppWebViewController controller,
                            WebResourceRequest request) async {
                      _harvestUrl(request.url.toString());
                      return null;
                    },
                  ),
                  if (_slow)
                    Positioned(
                      top: 12,
                      left: 16,
                      right: 16,
                      child: _banner(
                        colors,
                        '页面加载较慢，可点右上角刷新，或换手机版试试',
                        trailing: '换线路',
                        onTap: _nextRoute,
                      ),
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
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(22)),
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
                              color: _detected ? const Color(0xFF25B36B) : brand,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              _detected ? '已登录，正在进入云盘…' : '扫码 / 验证码登录后自动识别',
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
                          '凭据只保存在本机，用于读取你自己的云盘',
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
                        gradient: LinearGradient(
                          colors: <Color>[brand, _provider.brandDeep],
                          begin: Alignment.centerLeft,
                          end: Alignment.centerRight,
                        ),
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: brand.withValues(alpha: 0.32),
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

  Widget _banner(
    MiuixColors colors,
    String text, {
    String? trailing,
    VoidCallback? onTap,
  }) {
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
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 11.5, color: colors.onSurface),
            ),
          ),
          if (trailing != null)
            GestureDetector(
              onTap: onTap,
              child: Text(
                trailing,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: _provider.brand,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
