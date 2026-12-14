import 'package:flutter/material.dart';
import 'dart:async';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../services/xiaoai_service.dart';

/// 小米账号登录：内嵌 WebView，登录完成后从 Cookie 里取
/// `userId` + `serviceToken`（小爱 mina 网关认这两个）。
///
/// 两个坑都在这页上：
/// 1. 登录入口必须带 `sid=micoapi` —— mina 网关只认这个服务签发的
///    serviceToken，`sid=passport` 抓到的 token 一律 401。
/// 2. 页面如果带着「已登录」的旧 Cookie 打开，小米会直接把它甩到
///    `api2.mina.mi.com/sts`（无 sign 时是空响应），表现就是**白屏、
///    根本输不了账号**。所以进页先清掉旧的小米 Cookie，强制走完整登录。
class XiaoaiLoginPage extends StatefulWidget {
  const XiaoaiLoginPage({super.key});

  @override
  State<XiaoaiLoginPage> createState() => _XiaoaiLoginPageState();
}

class _XiaoaiLoginPageState extends State<XiaoaiLoginPage> {
  /// 直接走「小米登录 + micoapi」入口。
  ///
  /// 这条是小米账号自己的登录接口：登录成功那一刻，小米就会把
  /// **micoapi 的 serviceToken** 写进 `.mina.mi.com` 域的 Cookie，
  /// 不需要再换票、也不需要米家云。之前用 passport 入口登录，
  /// 拿到的是 passport 的票，换 micoapi 时十有八九被风控挡回来。
  ///
  /// 万一这个入口在 WebView 里白屏，右上角「切换入口」可退回 passport。
  String _entry = 'micoapi';

  String get _loginUrl =>
      'https://account.xiaomi.com/pass/serviceLogin?sid=$_entry&_locale=zh_CN';

  static const List<String> _cookieHosts = [
    'https://account.xiaomi.com',
    'https://passport.xiaomi.com',
    'https://sts.api.io.mi.com',
    'https://api.mina.mi.com',
    'https://api2.mina.mi.com',
    'https://m.mi.com',
    'https://www.mi.com',
  ];

  InAppWebViewController? _web;

  double _progress = 0;
  bool _saving = false;
  bool _detected = false;
  bool _autoDone = false;
  bool _ready = false;

  static const String _mobileUa =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/120.0.0.0 Mobile Safari/537.36';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _prepare());
  }

  /// 清掉旧的小米登录 Cookie，保证登录页一定是「输入账号」的状态。
  Future<void> _prepare() async {
    final cm = CookieManager.instance();
    for (final u in _cookieHosts) {
      try {
        final list = await cm.getCookies(url: WebUri(u));
        for (final c in list) {
          await cm.deleteCookie(url: WebUri(u), name: c.name);
        }
      } catch (_) {}
    }
    if (mounted) setState(() => _ready = true);
  }

  /// 只看 host，不能用 contains('sts') —— 登录页的 callback 参数里就带着
  /// `api2.mina.mi.com/sts`，那样会把登录页本身拦成空白页。
  bool _isMinaHost(String url) {
    try {
      return Uri.parse(url).host.endsWith('mina.mi.com');
    } catch (_) {
      return false;
    }
  }

  /// 小米退出登录时会写一个 `serviceToken=EXP` 的墓碑 Cookie。
  /// 之前没过滤，抓到它当 token，网关必然 401（诊断里那个「令牌：EXP」就是它）。
  static bool _validToken(String v) {
    final t = v.trim();
    if (t.isEmpty || t == 'EXP' || t == 'null') return false;
    return t.length >= 16;
  }

  /// 逐域抓 Cookie，凑出 userId / serviceToken / passToken。
  /// 同名 Cookie 可能有好几个（不同 path / 过期墓碑），取最长的那个有效值。
  ///
  /// `passToken` 才是关键：小爱网关不认 passport 的 serviceToken，
  /// 必须用 passToken 去 `serviceLogin?sid=micoapi` 换出 micoapi 的票。
  Future<({String userId, String token, String passToken})> _grab() async {
    var userId = '';
    var cUserId = '';
    var token = '';
    var pass = '';
    for (final u in _cookieHosts) {
      try {
        final cookies = await CookieManager.instance().getCookies(
          url: WebUri(u),
        );
        for (final c in cookies) {
          // 小爱 / 米家的网关认的是 cUserId，不是 userId；
          // 之前只抓 userId，换票时小米认不出登录态，票就换不出来（=401）。
          if (c.name == 'cUserId') {
            final v = c.value.trim();
            if (v.isNotEmpty && v != 'null' && v.length >= 3) {
              cUserId = v;
            }
          }
          if (c.name == 'userId') {
            final v = c.value.trim();
            if (v.isNotEmpty && v != 'null' && v.length > userId.length) {
              userId = v;
            }
          }
          if (c.name == 'serviceToken' &&
              _validToken(c.value) &&
              c.value.length > token.length) {
            token = c.value.trim();
          }
          if (c.name == 'passToken' &&
              _validToken(c.value) &&
              c.value.length > pass.length) {
            pass = c.value.trim();
          }
        }
      } catch (_) {}
    }
    // 注意：小米换票认的是数字 userId（MiService 的 token 文件就是
    // {"userId": 123456789, "passToken": "V1:..."}），cUserId 只作兜底。
    return (
      userId: userId.isNotEmpty ? userId : cUserId,
      token: token,
      passToken: pass,
    );
  }

  /// 只有 mina 域上有 serviceToken 才说明拿到了小爱用的那张票。
  Future<bool> _hasMinaToken() async {
    for (final u in const [
      'https://api2.mina.mi.com',
      'https://api.mina.mi.com',
    ]) {
      try {
        final cookies = await CookieManager.instance().getCookies(
          url: WebUri(u),
        );
        for (final c in cookies) {
          if (c.name == 'serviceToken' && c.value.isNotEmpty) return true;
        }
      } catch (_) {}
    }
    return false;
  }

  /// 取 mina 域上真正的 serviceToken 值（空 = 还没换到票）。
  Future<String> _minaToken() async {
    var best = '';
    for (final u in const [
      'https://api2.mina.mi.com',
      'https://api.mina.mi.com',
    ]) {
      try {
        final cookies = await CookieManager.instance().getCookies(
          url: WebUri(u),
        );
        for (final c in cookies) {
          if (c.name == 'serviceToken' &&
              _validToken(c.value) &&
              c.value.length > best.length) {
            best = c.value.trim();
          }
        }
      } catch (_) {}
    }
    return best;
  }

  Future<void> _check() async {
    final hit = await _hasMinaToken();
    if (hit != _detected && mounted) setState(() => _detected = hit);
  }

  /// 登录完成就自动抓 Cookie 保存，不用再点按钮。
  ///
  /// 判据：account 域上同时有 userId + (passToken 或 serviceToken)。
  /// 进页面时 `_prepare()` 已经把旧 Cookie 清干净了，所以这时候抓到
  /// 的一定是本次登录刚下发的。
  Future<void> _autoGrabIfReady() async {
    if (_saving || _autoDone) return;
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (!mounted || _saving || _autoDone) return;
    final c = await _grab();
    if (c.userId.isEmpty) return;
    if (c.token.isEmpty && c.passToken.isEmpty) return;
    _autoDone = true;
    await _finish();
  }

  /// 走到 mina 换票地址 = 登录已经成功，抓一次 Cookie 就收尾。
  /// 票可能晚几十毫秒才落到 CookieStore，重试几次。
  Future<void> _autoFinish() async {
    if (_autoDone || _saving) return;
    _autoDone = true;
    for (var i = 0; i < 4; i++) {
      final c = await _grab();
      if (c.userId.isNotEmpty &&
          (c.token.isNotEmpty || c.passToken.isNotEmpty)) {
        if (mounted) await _finish();
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    _autoDone = false;
  }

  Future<void> _finish() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final c = await _grab();
      if (c.userId.isEmpty || (c.token.isEmpty && c.passToken.isEmpty)) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('还没拿到小米登录态，请先在页面里完成登录')),
        );
        return;
      }
      await XiaoaiService.instance.saveLogin(
        c.userId,
        c.token,
        passToken: c.passToken,
      );
      // micoapi 入口下，mina 域的 serviceToken 在登录时就已经下发了，直接用
      final mina = await _minaToken();
      if (mina.isNotEmpty && mina != c.token) {
        await XiaoaiService.instance.saveLogin(
          c.userId,
          mina,
          passToken: c.passToken,
        );
      }
      // 登录完 WebView 会跳到 mina 的换票地址，那一跳常返回 4xx（浏览器报
      // 「网页无法打开」），但 Cookie 其实已经下发；这里再用同一个登录态
      // 主动换一次 micoapi 的票，换不到就用现有的，反正下面会验证。
      await XiaoaiService.instance.repairToken();
      // 存完立刻验一次设备列表：通了才算真的打通，别让用户回去再踩一次 401
      String? err;
      try {
        await XiaoaiService.instance.devices();
      } catch (e) {
        err = '$e'.replaceFirst('Exception: ', '');
      }
      if (!mounted) return;
      if (err == null) {
        Navigator.of(context).pop(true);
      } else {
        // 不要只闪一句 snackbar：把能复制的诊断一起摆出来，方便定位。
        String diag = '';
        try {
          diag = await XiaoaiService.instance.diagnose();
        } catch (_) {}
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('登录态已保存，但设备列表仍失败'),
            content: SingleChildScrollView(
              child: SelectableText(
                '$err\n\n$diag',
                style: const TextStyle(fontSize: 12, height: 1.6),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('知道了'),
              ),
            ],
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('保存登录失败：$e')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 底部「获取 Cookie」：等 3 秒再抓，避免登录跳转还没落 cookie。
  Future<void> _grabCookie() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await Future<void>.delayed(const Duration(milliseconds: 3000));
      await _finish();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 手动粘贴 Cookie（最稳的兜底）。
  ///
  /// 小米的登录态全是 HttpOnly Cookie，WebView 抓取受 WebView 版本、
  /// 内核、跳转时机影响很大 —— 抓不到时，直接从已经能登录的客户端
  /// （浏览器 F12 / LX-X Music 的设置页）把整段 Cookie 拷过来粘上，
  /// 一样能用，且没有任何中间环节会丢字段。
  Future<void> _pasteCookie() async {
    final ctrl = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('粘贴小米 Cookie'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '把整段 Cookie 粘进来即可（形如 userId=123; serviceToken=xxx; '
              'passToken=V1:xxx）。'
              '登录过小米账号的浏览器里，按 F12 → Network → 任意 '
              'account.xiaomi.com 请求 → Request Headers 里的 Cookie 就是。',
              style: TextStyle(fontSize: 12.5, height: 1.55),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              maxLines: 5,
              minLines: 3,
              decoration: const InputDecoration(
                hintText: 'userId=...; serviceToken=...',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              style: const TextStyle(fontSize: 12.5),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text),
            child: const Text('保存并验证'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (raw == null || raw.trim().isEmpty) return;

    var userId = '';
    var token = '';
    var pass = '';
    for (final part in raw.split(RegExp(r';\s*'))) {
      final i = part.indexOf('=');
      if (i <= 0) continue;
      final k = part.substring(0, i).trim();
      final v = part.substring(i + 1).trim();
      if (v.isEmpty) continue;
      if (k == 'userId' || k == 'cUserId') {
        if (userId.isEmpty) userId = v;
      } else if (k == 'serviceToken' && _validToken(v)) {
        token = v;
      } else if (k == 'passToken' && _validToken(v)) {
        pass = v;
      }
    }
    if (userId.isEmpty || (token.isEmpty && pass.isEmpty)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('这段 Cookie 里没找到 userId / serviceToken，检查是否粘全'),
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await XiaoaiService.instance.saveLogin(
        userId,
        token,
        passToken: pass,
      );
      if (token.isEmpty) await XiaoaiService.instance.repairToken();
      String? err;
      try {
        await XiaoaiService.instance.devices();
      } catch (e) {
        err = '$e'.replaceFirst('Exception: ', '');
      }
      if (!mounted) return;
      if (err == null) {
        Navigator.of(context).pop(true);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已保存，但设备列表仍失败：$err')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 在 micoapi / passport 两个登录入口之间切换。
  ///
  /// micoapi 是首选（登录即得小爱要的票）；若在 WebView 里白屏，
  /// 切到 passport 至少能登进去，登录后再由服务端换票。
  Future<void> _switchEntry() async {
    setState(() {
      _entry = _entry == 'micoapi' ? 'passport' : 'micoapi';
      _autoDone = false;
      _detected = false;
    });
    try {
      await _web?.loadUrl(
        urlRequest: URLRequest(url: WebUri(_loginUrl)),
      );
    } catch (_) {}
  }

  /// 退出登录：清掉小米 Cookie，重新走登录页。
  Future<void> _logoutAndReset() async {
    setState(() {
      _detected = false;
      _autoDone = false;
      _ready = false;
    });
    await _prepare();
  }

  @override
  Widget build(BuildContext context) {
    const orange = Color(0xFFFF6900);
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 0,
        centerTitle: true,
        title: const Text(
          '小米账号登录',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            color: Color(0xFF1A1A1A),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : _pasteCookie,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
            child: const Text(
              '粘贴',
              style: TextStyle(fontSize: 13, color: Color(0xFFFF6900)),
            ),
          ),
          TextButton(
            onPressed: _saving ? null : _switchEntry,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: Text(
              _entry == 'micoapi' ? '切换入口' : '用 micoapi',
              style: const TextStyle(fontSize: 13, color: Color(0xFF666666)),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: TextButton.icon(
              onPressed: _saving ? null : _logoutAndReset,
              icon: const Icon(Icons.logout_rounded, size: 15, color: orange),
              label: const Text(
                '退出登录',
                style: TextStyle(fontSize: 13, color: orange),
              ),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_progress > 0 && _progress < 1)
            LinearProgressIndicator(
              value: _progress,
              minHeight: 2,
              color: orange,
              backgroundColor: orange.withValues(alpha: 0.12),
            ),
          Expanded(
            child: !_ready
                ? const Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.4),
                    ),
                  )
                : InAppWebView(
                    initialUrlRequest: URLRequest(url: WebUri(_loginUrl)),
                    initialSettings: InAppWebViewSettings(
                      javaScriptEnabled: true,
                      domStorageEnabled: true,
                      databaseEnabled: true,
                      thirdPartyCookiesEnabled: true,
                      sharedCookiesEnabled: true,
                      mixedContentMode:
                          MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
                      useWideViewPort: true,
                      loadWithOverviewMode: true,
                      supportZoom: true,
                      displayZoomControls: false,
                      userAgent: _mobileUa,
                    ),
                    onProgressChanged: (controller, progress) {
                      if (!mounted) return;
                      setState(() => _progress = progress / 100.0);
                    },
                    onLoadStop: (controller, url) async {
                      await _check();
                      // 登录成功后自动抓一次并保存（不用手点「获取 Cookie」）
                      if (!_autoDone && !_saving) {
                        unawaited(_autoGrabIfReady());
                      }
                      final u = '${url ?? ''}';
                      if (!_autoDone && _isMinaHost(u) && !_saving) {
                        await _autoFinish();
                      }
                    },
                    onWebViewCreated: (controller) => _web = controller,
                    // 放行所有跳转：micoapi 登录成功后小米会 302 到
                    // api2.mina.mi.com/sts，那一跳的 set-cookie 才是
                    // 我们要的 serviceToken，拦掉就永远拿不到票。
                    shouldOverrideUrlLoading: (controller, action) async {
                      final u = action.request.url?.toString() ?? '';
                      if (_isMinaHost(u)) unawaited(_autoFinish());
                      return NavigationActionPolicy.ALLOW;
                    },
                    onReceivedHttpError: (controller, request, error) async {
                      final u = request.url.toString();
                      if (_isMinaHost(u)) {
                        unawaited(_autoFinish());
                      }
                    },
                    onReceivedError: (controller, request, error) async {
                      final u = request.url.toString();
                      if (_isMinaHost(u)) {
                        unawaited(_autoFinish());
                      }
                    },
                  ),
          ),
          // 底部固定区：提示 + 获取 Cookie
          Container(
            padding: EdgeInsets.fromLTRB(
              16,
              12,
              16,
              12 + MediaQuery.of(context).padding.bottom,
            ),
            decoration: const BoxDecoration(color: Colors.white),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF1F0),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 1),
                        child: Icon(
                          Icons.error_outline_rounded,
                          size: 15,
                          color: Color(0xFFE5484D),
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          '请等待登录完全完成后再获取Cookie，否则会获取失败（约等待3秒）',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            color: Color(0xFFE5484D),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: FilledButton(
                    onPressed: _saving ? null : _grabCookie,
                    style: FilledButton.styleFrom(
                      backgroundColor: orange,
                      disabledBackgroundColor: orange.withValues(alpha: 0.4),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(23),
                      ),
                    ),
                    child: Text(
                      _saving ? '获取中…' : '获取Cookie',
                      style: const TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
