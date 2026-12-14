import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../services/qishui_car.dart';

/// 汽水音乐扫码登录（云播推荐 / 我的歌单用）。
///
/// 与「汽水漫游」共用同一套车机网关登录：`/qr/start` 拿二维码、
/// `/qr/check` 轮询，登录态由网关保存，所以这里登完，漫游那边也同步是已登录。
class QishuiQrLoginPage extends StatefulWidget {
  const QishuiQrLoginPage({super.key});

  @override
  State<QishuiQrLoginPage> createState() => _QishuiQrLoginPageState();
}

class _QishuiQrLoginPageState extends State<QishuiQrLoginPage> {
  static const Color _brand = Color(0xFFFF2D55);

  QishuiCarQr? _qr;
  QishuiCarStatus? _status;
  bool _loading = true;
  String _error = '';
  int _polls = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    _timer?.cancel();
    setState(() {
      _loading = true;
      _error = '';
      _qr = null;
      _status = null;
      _polls = 0;
    });
    final qr = await QishuiCar.instance.startQr();
    if (!mounted) return;
    setState(() {
      _loading = false;
      _qr = qr.ok ? qr : null;
      if (!qr.ok) _error = qr.message;
    });
    if (!qr.ok) return;
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  Future<void> _poll() async {
    final qr = _qr;
    if (qr == null) return;
    if (_polls++ > 90) {
      _timer?.cancel();
      setState(
        () => _status = const QishuiCarStatus(
          state: QishuiCarState.expired,
          message: '二维码已过期，请刷新',
        ),
      );
      return;
    }
    final st = await QishuiCar.instance.checkQr(qr.key);
    if (!mounted) return;
    setState(() => _status = st);
    if (st.state == QishuiCarState.confirmed) {
      _timer?.cancel();
      QishuiCar.instance.markLoggedIn(
        QishuiCarUser(nickname: st.nickname, avatar: st.avatar),
      );
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } else if (st.state == QishuiCarState.expired) {
      _timer?.cancel();
    }
  }

  Uint8List? _decodeQr(String dataUrl) {
    try {
      final i = dataUrl.indexOf('base64,');
      final b64 = i >= 0 ? dataUrl.substring(i + 7) : dataUrl;
      return base64Decode(b64);
    } catch (_) {
      return null;
    }
  }

  bool get _expired => _status?.state == QishuiCarState.expired;
  bool get _scanned => _status?.state == QishuiCarState.scanned;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final bytes = _qr == null ? null : _decodeQr(_qr!.image);
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: const Text(
          '汽水音乐 · 扫码登录',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
        centerTitle: true,
        iconTheme: IconThemeData(color: colors.onSurface),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
        children: <Widget>[
          Text(
            '用抖音 App 扫一扫，授权后汽水漫游、云播推荐、我的歌单同时生效',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.6,
              color: colors.onSurfaceVariantSummary,
            ),
          ),
          const SizedBox(height: 20),
          Center(
            child: Container(
              width: 254,
              height: 254,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: const <BoxShadow>[
                  BoxShadow(
                    color: Color(0x14000000),
                    blurRadius: 24,
                    offset: Offset(0, 8),
                  ),
                ],
              ),
              child: _loading
                  ? const Center(
                      child: SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 2.2),
                      ),
                    )
                  : bytes == null
                  ? Center(
                      child: Text(
                        _error.isEmpty ? '二维码加载失败，请刷新' : _error,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 13),
                      ),
                    )
                  : Opacity(
                      opacity: _expired ? 0.25 : 1,
                      child: Image.memory(
                        bytes,
                        width: 222,
                        height: 222,
                        gaplessPlayback: true,
                        errorBuilder: (_, __, ___) => const Center(
                          child: Text('二维码解码失败，请刷新'),
                        ),
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(
                _scanned
                    ? Icons.phonelink_ring_rounded
                    : (_expired
                          ? Icons.error_outline_rounded
                          : Icons.qr_code_scanner_rounded),
                size: 16,
                color: _expired
                    ? const Color(0xFFE05B4D)
                    : (_scanned ? _brand : colors.onSurfaceVariantSummary),
              ),
              const SizedBox(width: 6),
              Text(
                _expired
                    ? '二维码已过期，点下方刷新'
                    : _scanned
                    ? '已扫码，请在手机上点「确认登录」'
                    : '打开抖音 → 搜索框旁「扫一扫」',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: _scanned ? FontWeight.w600 : FontWeight.w500,
                  color: _expired
                      ? const Color(0xFFE05B4D)
                      : (_scanned ? _brand : colors.onSurfaceVariantSummary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 26),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _refresh,
            child: Container(
              height: 50,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(25),
                color: _brand,
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: _brand.withValues(alpha: 0.28),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: const Text(
                '刷新二维码',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '登录凭据由汽水漫游网关统一保存，本机不落 Cookie',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 11.5,
              color: colors.onSurfaceVariantSummary.withValues(alpha: 0.8),
            ),
          ),
        ],
      ),
    );
  }
}
