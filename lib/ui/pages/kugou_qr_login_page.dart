import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../services/cloud_music_service.dart';
import 'cloud_music_login_page.dart';

/// 酷狗云盘扫码登录（App 端）。
///
/// 网页登录拿到的是 web token，与云盘接口要的 App token 不通用，所以这里
/// 直接调酷狗扫码登录接口：服务端下发二维码图片，客户端轮询状态，成功后
/// 直接拿到可用的 App token。
class KugouQrLoginPage extends StatefulWidget {
  const KugouQrLoginPage({super.key});

  @override
  State<KugouQrLoginPage> createState() => _KugouQrLoginPageState();
}

class _KugouQrLoginPageState extends State<KugouQrLoginPage> {
  static const Color _brand = Color(0xFF2C6BFF);

  String _key = '';
  String _image = '';
  bool _loading = true;
  String? _error;
  int _status = 1;
  bool _done = false;
  int _authTries = 0;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    _poll?.cancel();
    _authTries = 0;
    setState(() {
      _loading = true;
      _error = null;
      _status = 1;
    });
    try {
      final qr = await CloudMusicService.instance.kugouQrCreate();
      if (!mounted) return;
      setState(() {
        _key = qr.key;
        _image = qr.image;
        _loading = false;
      });
      _startPoll();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '生成二维码失败，请检查网络后重试';
      });
    }
  }

  void _startPoll() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(milliseconds: 1500), (_) {
      unawaited(_check());
    });
  }

  Future<void> _check() async {
    if (_key.isEmpty || _done) return;
    try {
      final st = await CloudMusicService.instance.kugouQrCheck(_key);
      if (!mounted || _done) return;
      if (st.ok) {
        _done = true;
        _poll?.cancel();
        setState(() => _status = 4);
        await Future<void>.delayed(const Duration(milliseconds: 600));
        if (!mounted) return;
        Navigator.of(context).pop(true);
        return;
      }
      if (st.status == 4 && !st.ok) {
        // 授权成功但服务端没给可用 token：再多等两次（换 appid 兜底），
        // 仍不成功就明确报错让用户刷新，不能停在「正在进入」一动不动。
        if (++_authTries >= 3) {
          _poll?.cancel();
          final reason = CloudMusicService.instance.lastKugouQrError;
          setState(() {
            _status = 0;
            _error = reason.isNotEmpty
                ? '扫码已确认，但没拿到可用登录态（$reason），请刷新后重试'
                : '扫码已确认，但没拿到可用登录态，请刷新二维码重试';
          });
        }
        return;
      }
      if (st.expired) {
        _poll?.cancel();
      }
      if (st.status != _status) setState(() => _status = st.status);
    } catch (_) {
      // 轮询期间的偶发网络错误不打扰用户
    }
  }

  String get _hint {
    if (_status == 4) return '已授权，正在进入云盘…';
    if (_status == 2) return '已扫码，请在手机上点「确认登录」';
    if (_status == 0) return '二维码已过期，点下方按钮刷新';
    return '打开酷狗音乐 App，用「扫一扫」扫描二维码';
  }

  Color get _hintColor {
    if (_status == 4) return const Color(0xFF25B36B);
    if (_status == 0) return const Color(0xFFE05B4D);
    if (_status == 2) return _brand;
    return const Color(0xFF8A8F98);
  }

  IconData get _hintIcon {
    if (_status == 4) return Icons.check_circle_rounded;
    if (_status == 0) return Icons.error_outline_rounded;
    if (_status == 2) return Icons.phonelink_ring_rounded;
    return Icons.qr_code_scanner_rounded;
  }

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      backgroundColor: dark ? const Color(0xFF0D1117) : const Color(0xFFF7F8FA),
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 16, 10),
              child: Row(
                children: <Widget>[
                  GestureDetector(
                    onTap: () => Navigator.of(context).maybePop(),
                    child: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: colors.surfaceContainer,
                      ),
                      child: Icon(
                        Icons.arrow_back_ios_new_rounded,
                        size: 18,
                        color: colors.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    '酷狗音乐登录',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: colors.onSurface,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 18, 24, 24),
                child: Column(
                  children: <Widget>[
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: dark ? const Color(0xFF161C24) : Colors.white,
                        borderRadius: BorderRadius.circular(26),
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.06),
                            blurRadius: 24,
                            offset: const Offset(0, 10),
                          ),
                        ],
                      ),
                      child: Column(
                        children: <Widget>[
                          SizedBox(
                            width: 220,
                            height: 220,
                            child: _buildQr(),
                          ),
                          const SizedBox(height: 16),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: <Widget>[
                              Icon(_hintIcon, size: 15, color: _hintColor),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  _hint,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    height: 1.4,
                                    fontWeight: FontWeight.w600,
                                    color: _hintColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    GestureDetector(
                      onTap: _loading ? null : _refresh,
                      child: Container(
                        height: 46,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(23),
                          gradient: const LinearGradient(
                            colors: <Color>[_brand, Color(0xFF1A4FD6)],
                            begin: Alignment.centerLeft,
                            end: Alignment.centerRight,
                          ),
                          boxShadow: <BoxShadow>[
                            BoxShadow(
                              color: _brand.withValues(alpha: 0.3),
                              blurRadius: 16,
                              offset: const Offset(0, 8),
                            ),
                          ],
                        ),
                        child: Text(
                          _status == 0 ? '刷新二维码' : '二维码看不清？点此刷新',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextButton(
                      onPressed: () async {
                        final ok = await Navigator.of(context).push<bool>(
                          MaterialPageRoute<bool>(
                            builder: (_) => const CloudMusicLoginPage(
                              provider: CloudMusicProvider.kugou,
                            ),
                          ),
                        );
                        if (ok == true && context.mounted) {
                          Navigator.of(context).pop(true);
                        }
                      },
                      child: Text(
                        '改用网页账号密码 / 验证码登录',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: colors.onSurfaceVariantSummary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '扫码登录会在本机保存登录凭据，仅用于读取你自己的云盘',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.5,
                        color: colors.onSurfaceVariantSummary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQr() {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.wifi_off_rounded,
              size: 30,
              color: Color(0xFFB0B5BD),
            ),
            const SizedBox(height: 8),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: Color(0xFF8A8F98)),
            ),
          ],
        ),
      );
    }
    if (_status == 0) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.refresh_rounded,
              size: 34,
              color: Color(0xFFB0B5BD),
            ),
            const SizedBox(height: 6),
            const Text(
              '二维码已失效',
              style: TextStyle(fontSize: 12.5, color: Color(0xFF8A8F98)),
            ),
          ],
        ),
      );
    }
    Uint8List? bytes;
    try {
      bytes = base64Decode(_image);
    } catch (_) {
      bytes = null;
    }
    if (bytes == null) {
      return const Center(child: Text('二维码加载失败'));
    }
    return Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true);
  }
}
