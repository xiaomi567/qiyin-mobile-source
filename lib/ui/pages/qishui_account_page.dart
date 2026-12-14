import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../plugins/plugin_manager.dart';
import '../../services/qishui_car.dart';
import '../../services/qishui_login.dart';
import '../../services/settings_store.dart';

/// 汽水音乐账号页：抖音扫码登录（未登录 → 二维码 → 已登录三态）。
class QishuiAccountPage extends StatefulWidget {
  const QishuiAccountPage({super.key});

  @override
  State<QishuiAccountPage> createState() => _QishuiAccountPageState();
}

class _QishuiAccountPageState extends State<QishuiAccountPage> {
  static const _red = Color(0xFFFF2D55);
  static const _bg = Color(0xFFF2F4F7);

  QishuiProfile? _profile;
  Timer? _timer;
  int _polls = 0;
  bool _loading = false;
  String _sessionId = '';

  // 车机协议网关扫码（抖音扫码，服务端保存会话）
  QishuiCarQr? _carQr;
  QishuiCarStatus? _carStatus;
  bool _carLoggedIn = false;

  @override
  void initState() {
    super.initState();
    _sessionId = context.read<SettingsStore>().qishuiSessionId;
    // 只认网关里「本设备」的会话：本地残留的旧 sessionid 不再当成已登录，
    // 否则账号在服务端失效后，页面还显示已登录、点重新登录也进不去扫码页。
    _loadCarStatus();
  }

  /// 查询网关侧是否已登录（会话由服务端持久化）。
  Future<void> _loadCarStatus() async {
    final u = await QishuiCar.instance.status();
    if (!mounted) return;
    final settings = context.read<SettingsStore>();
    setState(() {
      _carLoggedIn = u != null;
      _profile = u == null
          ? null
          : QishuiProfile(nickname: u.nickname, avatar: u.avatar);
    });
    if (u != null) {
      if (_sessionId.isNotEmpty) await _loadProfile();
      return;
    }
    // 本设备在网关上已无登录态：把本地残留清掉，避免「假已登录」
    if (settings.qishuiSessionId.isNotEmpty) {
      await settings.setQishuiSessionId('');
      await settings.setQishuiCookie('');
      if (mounted) setState(() => _sessionId = '');
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _loadProfile() async {
    final p = await QishuiLogin.instance.fetchProfile(_sessionId);
    if (!mounted) return;
    setState(() => _profile = p);
  }

  Future<void> _createQr() async {
    _timer?.cancel();
    setState(() {
      _loading = true;
      _carQr = null;
      _carStatus = null;
      _polls = 0;
    });
    final qr = await QishuiCar.instance.startQr();
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (qr.ok) {
        _carQr = qr;
      }
    });
    if (!qr.ok) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('二维码获取失败：${qr.message}')));
      return;
    }
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  Future<void> _poll() async {
    final qr = _carQr;
    if (qr == null || !qr.ok) return;
    if (_polls++ > 90) {
      _timer?.cancel();
      setState(
        () => _carStatus = const QishuiCarStatus(
          state: QishuiCarState.expired,
          message: '二维码已过期，请刷新',
        ),
      );
      return;
    }
    final st = await QishuiCar.instance.checkQr(qr.key);
    if (!mounted) return;
    setState(() => _carStatus = st);
    if (st.state == QishuiCarState.confirmed) {
      _timer?.cancel();
      await _onCarSuccess(st);
    } else if (st.state == QishuiCarState.expired) {
      _timer?.cancel();
    }
  }

  /// 网关登录成功：会话已由服务端保存，这里只更新界面。
  Future<void> _onCarSuccess(QishuiCarStatus st) async {
    if (!mounted) return;
    QishuiCar.instance.markLoggedIn(
      QishuiCarUser(nickname: st.nickname, avatar: st.avatar),
    );
    setState(() {
      _carLoggedIn = true;
      _carQr = null;
      _carStatus = null;
      _profile = QishuiProfile(nickname: st.nickname, avatar: st.avatar);
    });
    // 服务端会话已建，刷新页面时 status() 会恢复登录态。
    if (st.nickname.isEmpty) await _loadCarStatus();
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('汽水账号登录成功')));
  }

  Future<void> _onSuccess(String sid, {String? cookie}) async {
    final settings = context.read<SettingsStore>();
    final manager = context.read<PluginManager>();
    await settings.setQishuiSessionId(sid);
    await settings.setQishuiCookie(cookie ?? 'sessionid=$sid');
    await manager.updateQishuiSession(sid);
    if (!mounted) return;
    setState(() {
      _sessionId = sid;
    });
    await _loadProfile();
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('汽水账号登录成功')));
  }

  Future<void> _logout() async {
    final settings = context.read<SettingsStore>();
    final manager = context.read<PluginManager>();
    _timer?.cancel();
    _timer = null;
    // 注销请求可能因为账号已失效 / 网络问题失败，不能让它把后面的
    // 「清本地 + 出二维码」一起带崩。
    try {
      await QishuiCar.instance.logout().timeout(const Duration(seconds: 6));
    } catch (_) {}
    await settings.setQishuiSessionId('');
    await settings.setQishuiCookie('');
    await manager.updateQishuiSession('');
    if (!mounted) return;
    setState(() {
      _sessionId = '';
      _profile = null;
      _carQr = null;
      _carStatus = null;
      _carLoggedIn = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        elevation: 0,
        foregroundColor: const Color(0xFF1C1C1E),
        title: const Text(
          '汽水音乐账号',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 30),
          children: [
            if (_carLoggedIn)
              _loggedIn()
            else if (_carQr != null && _carQr!.ok)
              _qrView()
            else
              _loggedOut(),
          ],
        ),
      ),
    );
  }

  // ---------- 未登录 ----------
  Widget _loggedOut() {
    return Column(
      children: [
        const SizedBox(height: 60),
        Container(
          width: 96,
          height: 96,
          decoration: BoxDecoration(
            color: const Color(0xFFFFE8ED),
            borderRadius: BorderRadius.circular(26),
          ),
          child: const Icon(Icons.qr_code_2_rounded, size: 46, color: _red),
        ),
        const SizedBox(height: 22),
        const Text(
          '已退出汽水账号',
          style: TextStyle(fontSize: 15, color: Color(0xFF6B6B70)),
        ),
        const SizedBox(height: 48),
        _redButton(
          _loading ? '正在获取二维码…' : '获取登录二维码',
          onTap: _loading ? null : _createQr,
        ),
        const SizedBox(height: 14),
        const Text(
          '登录后可解锁汽水完整曲库与个性化推荐',
          style: TextStyle(fontSize: 12, color: Color(0xFF9A9AA0)),
        ),
        const SizedBox(height: 18),
        TextButton(
          onPressed: _pasteCookie,
          child: const Text(
            '粘贴 Cookie 登录',
            style: TextStyle(fontSize: 13.5, color: Color(0xFF9A9AA0)),
          ),
        ),
      ],
    );
  }

  /// 兜底通道：从浏览器复制整段 Cookie 或 sessionid 粘贴进来。
  Future<void> _pasteCookie() async {
    final ctrl = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('粘贴 Cookie 登录', style: TextStyle(fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '浏览器登录汽水后，复制整段 Cookie（或只复制 sessionid）粘贴到下面：',
              style: TextStyle(fontSize: 12.5, color: Color(0xFF6B6B70)),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              maxLines: 4,
              style: const TextStyle(fontSize: 12.5),
              decoration: const InputDecoration(
                hintText: 'sessionid=xxxx 或整段 Cookie',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('确定', style: TextStyle(color: _red)),
          ),
        ],
      ),
    );
    if (raw == null || raw.isEmpty || !mounted) return;
    // 兼容三种粘贴形态：纯 sessionid、`sessionid=xxx; ...` 整段 Cookie、
    // 以及从浏览器开发者工具复制的 JSON（{"sessionid":"xxx"}）。
    var text = raw.trim();
    if (text.startsWith('{')) {
      try {
        final m = jsonDecode(text) as Map;
        for (final k in const <String>[
          'sessionid',
          'session_id',
          'sessionId',
          'sid',
          'cookie',
        ]) {
          if (m[k] != null && '${m[k]}'.trim().isNotEmpty) {
            text = '${m[k]}'.trim();
            break;
          }
        }
      } catch (_) {}
    }
    // 去掉复制时常带的引号与换行
    text = text.replaceAll(RegExp(r'["\n\r\t]'), ' ').trim();
    final sid =
        QishuiLogin.extractSessionId(text) ??
        text
            .replaceFirst(RegExp(r'^session_?id=', caseSensitive: false), '')
            .trim();
    if (sid.length < 10) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('没识别到有效的 sessionid，请检查粘贴内容')),
      );
      return;
    }
    // 先校验再落库：之前是无条件保存，导致「登录不上但显示已登录」。
    final profile = await QishuiLogin.instance.fetchProfile(sid);
    if (!mounted) return;
    if (profile == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('这个 Cookie 无效或已过期：请重新在浏览器登录汽水后复制新的 sessionid'),
        ),
      );
      return;
    }
    await _onSuccess(sid, cookie: text.contains('=') ? text : 'sessionid=$sid');
  }

  // ---------- 二维码 ----------
  Widget _qrView() {
    final qr = _carQr;
    if (qr == null || !qr.ok) return _loggedOut();
    final expired = _carStatus?.state == QishuiCarState.expired;
    final scanned = _carStatus?.state == QishuiCarState.scanned;
    final bytes = _decodeQr(qr.image);
    return Column(
      children: [
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            boxShadow: const [
              BoxShadow(
                color: Color(0x0D000000),
                blurRadius: 18,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: bytes == null
              ? const SizedBox(
                  width: 230,
                  height: 230,
                  child: Center(child: Text('二维码解码失败，请刷新')),
                )
              : Image.memory(
                  bytes,
                  width: 230,
                  height: 230,
                  gaplessPlayback: true,
                  errorBuilder: (_, __, ___) => const SizedBox(
                    width: 230,
                    height: 230,
                    child: Center(child: Text('二维码加载失败，请刷新')),
                  ),
                ),
        ),
        const SizedBox(height: 18),
        Text(
          expired
              ? '二维码已过期，请点下方刷新'
              : scanned
              ? '已扫码，请在手机上确认登录'
              : '请使用抖音扫码，授权登录',
          style: TextStyle(
            fontSize: 14,
            color: expired ? _red : const Color(0xFF6B6B70),
            fontWeight: scanned ? FontWeight.w600 : FontWeight.normal,
          ),
        ),
        if (_carStatus != null && !expired && !scanned)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              _carStatus!.message,
              style: const TextStyle(fontSize: 12, color: Color(0xFF9A9AA0)),
            ),
          ),
        const SizedBox(height: 26),
        _redButton('打开抖音扫一扫', onTap: _openDouyin),
        const SizedBox(height: 16),
        TextButton(
          onPressed: _createQr,
          child: const Text(
            '刷新二维码',
            style: TextStyle(color: _red, fontSize: 14),
          ),
        ),
      ],
    );
  }

  /// 解析 `data:image/png;base64,...`
  Uint8List? _decodeQr(String dataUrl) {
    try {
      final i = dataUrl.indexOf('base64,');
      final b64 = i >= 0 ? dataUrl.substring(i + 7) : dataUrl;
      return base64Decode(b64);
    } catch (_) {
      return null;
    }
  }

  Future<void> _openDouyin() async {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('请打开抖音 → 搜索框旁「扫一扫」，扫描上方二维码')));
  }

  // ---------- 已登录 ----------
  Widget _loggedIn() {
    final nick = _profile?.nickname ?? '汽水账号';
    final avatar = _profile?.avatar ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 10),
        Row(
          children: [
            ClipOval(
              child: SizedBox(
                width: 72,
                height: 72,
                child: avatar.isEmpty
                    ? Container(
                        color: const Color(0xFFDDE3EA),
                        child: const Icon(
                          Icons.person_rounded,
                          size: 38,
                          color: Color(0xFF9AA3AE),
                        ),
                      )
                    : Image.network(
                        avatar,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          color: const Color(0xFFDDE3EA),
                          child: const Icon(
                            Icons.person_rounded,
                            size: 38,
                            color: Color(0xFF9AA3AE),
                          ),
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    nick,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF1C1C1E),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFE0E6),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text(
                      '已登录',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: _red,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 26),
        const Padding(
          padding: EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            '账号管理',
            style: TextStyle(fontSize: 13, color: Color(0xFF8A8A90)),
          ),
        ),
        Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
                child: Row(
                  children: [
                    const Text(
                      '登录成功',
                      style: TextStyle(fontSize: 15, color: Color(0xFF1C1C1E)),
                    ),
                    const Spacer(),
                    Text(
                      'sessionid ${_sessionId.length > 8 ? _sessionId.substring(0, 4) : ''}…${_sessionId.length > 4 ? _sessionId.substring(_sessionId.length - 4) : ''}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Color(0xFF9A9AA0),
                      ),
                    ),
                  ],
                ),
              ),
              _rowItem(
                icon: Icons.refresh_rounded,
                iconBg: const Color(0xFF34A9F5),
                title: '刷新账号状态',
                onTap: () async {
                  await _loadProfile();
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        _profile == null
                            ? '已刷新（账号资料暂不可用）'
                            : '已刷新：${_profile!.nickname}',
                      ),
                    ),
                  );
                },
              ),
              _rowItem(
                icon: Icons.qr_code_scanner_rounded,
                iconBg: const Color(0xFF8E8E93),
                title: '重新登录',
                onTap: () async {
                  await _logout();
                  if (!mounted) return;
                  await _createQr();
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Center(
          child: TextButton(
            onPressed: _logout,
            child: const Text(
              '退出登录',
              style: TextStyle(fontSize: 13.5, color: Color(0xFF9A9AA0)),
            ),
          ),
        ),
      ],
    );
  }

  Widget _rowItem({
    required IconData icon,
    required Color iconBg,
    required String title,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        child: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: iconBg,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, size: 18, color: Colors.white),
            ),
            const SizedBox(width: 13),
            Text(
              title,
              style: const TextStyle(fontSize: 15, color: Color(0xFF1C1C1E)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _redButton(String text, {VoidCallback? onTap}) {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: ElevatedButton(
        onPressed: onTap,
        style: ElevatedButton.styleFrom(
          backgroundColor: _red,
          foregroundColor: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        child: Text(
          text,
          style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}
