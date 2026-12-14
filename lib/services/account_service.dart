import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_config.dart';

/// 账号（QQ 邮箱注册 / 登录 / 邮箱验证）。
///
/// 服务端在 [AppConfig.serverBase] 的 /api/account/*；本地只缓存 token 与
/// 最近一次拿到的资料，断网时设置页也能显示头像、注册时间与陪伴天数。
class AccountService extends ChangeNotifier {
  AccountService._();
  static final AccountService instance = AccountService._();

  static const _kToken = 'account.token.v1';
  static const _kUser = 'account.user.v1';

  final Dio _dio = Dio(
    BaseOptions(
      baseUrl: '${AppConfig.serverBase}/api/account',
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 10),
      sendTimeout: const Duration(seconds: 8),
      contentType: Headers.jsonContentType,
    ),
  );

  String _token = '';
  Map<String, dynamic> _user = <String, dynamic>{};
  bool _loaded = false;

  bool get loaded => _loaded;
  bool get loggedIn => _token.isNotEmpty && _user.isNotEmpty;
  String get token => _token;
  Map<String, dynamic> get user => _user;

  String get email => '${_user['email'] ?? ''}';
  String get nick => '${_user['nick'] ?? ''}';
  bool get verified => _user['verified'] == true;

  /// 注册时间。
  DateTime? get createdAt {
    final t = _user['created'];
    if (t is num && t > 0) {
      return DateTime.fromMillisecondsSinceEpoch(t.toInt() * 1000);
    }
    return null;
  }

  /// 陪伴天数：注册当天算第 1 天。
  int get companionDays {
    final c = createdAt;
    if (c == null) return 0;
    final now = DateTime.now();
    final d = DateTime(now.year, now.month, now.day)
        .difference(DateTime(c.year, c.month, c.day))
        .inDays;
    return d < 0 ? 0 : d + 1;
  }

  /// QQ 邮箱头像：从邮箱里取 QQ 号走官方头像接口；非 QQ 邮箱回落首字母。
  String? get avatarUrl {
    final a = '${_user['avatar'] ?? ''}'.trim();
    if (a.isNotEmpty) return a;
    var qq = '${_user['qq'] ?? ''}'.trim();
    if (qq.isEmpty) {
      // 老账号里没存 qq 字段时，直接从邮箱推导，避免头像空着
      final m = RegExp(r'^(\d{4,12})@qq\.com$')
          .firstMatch(email.trim().toLowerCase());
      qq = m?.group(1) ?? '';
    }
    if (qq.isNotEmpty) {
      return 'https://q1.qlogo.cn/g?b=qq&nk=$qq&s=640';
    }
    return null;
  }

  Future<void> load() async {
    if (_loaded) return;
    try {
      final p = await SharedPreferences.getInstance();
      _token = p.getString(_kToken) ?? '';
      final raw = p.getString(_kUser);
      if (raw != null && raw.isNotEmpty) {
        // 只做轻量缓存展示，解析失败就当没登录。
        final map = _decode(raw);
        if (map != null) _user = map;
      }
    } catch (_) {}
    _loaded = true;
    notifyListeners();
    if (_token.isNotEmpty) unawaited(refresh());
  }

  static Map<String, dynamic>? _decode(String raw) {
    try {
      final v = jsonDecode(raw);
      if (v is Map) return Map<String, dynamic>.from(v);
    } catch (_) {}
    return null;
  }

  Future<void> _persist() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (_token.isEmpty) {
        await p.remove(_kToken);
        await p.remove(_kUser);
      } else {
        await p.setString(_kToken, _token);
        await p.setString(_kUser, jsonEncode(_user));
      }
    } catch (_) {}
  }

  Future<void> refresh() async {
    if (_token.isEmpty) return;
    try {
      final r = await _dio.get<dynamic>(
        '/me',
        queryParameters: <String, dynamic>{
          'token': _token,
          // 分享网关只认 query 上的 sharecode，body 里的不算
          'sharecode': AppConfig.shareCode,
        },
      );
      final d = r.data;
      if (d is Map && d['ok'] == true && d['user'] is Map) {
        _user = Map<String, dynamic>.from(d['user'] as Map);
        await _persist();
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<String?> register({
    required String email,
    required String password,
    String nick = '',
  }) async {
    final r = await _post('/register', <String, dynamic>{
      'email': email,
      'password': password,
      'nick': nick,
      'sharecode': AppConfig.shareCode,
    });
    return _consume(r);
  }

  Future<String?> login({
    required String email,
    required String password,
  }) async {
    final r = await _post('/login', <String, dynamic>{
      'email': email,
      'password': password,
      'sharecode': AppConfig.shareCode,
    });
    return _consume(r);
  }

  Future<String?> sendCode() async {
    final r = await _post('/sendcode', <String, dynamic>{
      'email': email,
      'purpose': 'verify',
      'sharecode': AppConfig.shareCode,
    });
    if (r['ok'] == true) return null;
    return '${r['err'] ?? '验证码发送失败'}';
  }

  Future<String?> verify(String code) async {
    final r = await _post('/verify', <String, dynamic>{
      'token': _token,
      'code': code,
      'sharecode': AppConfig.shareCode,
    });
    return _consume(r);
  }

  Future<void> logout() async {
    _token = '';
    _user = <String, dynamic>{};
    await _persist();
    notifyListeners();
  }

  Future<Map<String, dynamic>> _post(
      String path, Map<String, dynamic> body) async {
    try {
      final r = await _dio.post<dynamic>(
        path,
        data: body,
        // 网关（app.workbuddy.host）在 Flask 前面，只会检查 URL 上的
        // sharecode；只放 body 会直接被拦成 HTML「链接不完整」页，
        // 客户端解析失败就显示成「网络异常」。两边都带上最稳。
        queryParameters: <String, dynamic>{'sharecode': AppConfig.shareCode},
      );
      final d = r.data;
      if (d is Map) return Map<String, dynamic>.from(d);
      return <String, dynamic>{'ok': false, 'err': '服务返回异常'};
    } on DioException catch (e) {
      final d = e.response?.data;
      if (d is Map && d['err'] != null) {
        return <String, dynamic>{'ok': false, 'err': '${d['err']}'};
      }
      return <String, dynamic>{'ok': false, 'err': _netErr(e)};
    } catch (_) {
      return <String, dynamic>{'ok': false, 'err': '网络异常，请稍后再试'};
    }
  }

  /// 把底层错误翻译成人话，避免所有失败都显示「网络异常」。
  String _netErr(DioException e) {
    final code = e.response?.statusCode ?? 0;
    if (code == 403) return '请求被网关拒绝（403），请更新到最新版本';
    if (code >= 500) return '服务器开小差了（$code），稍后再试';
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.sendTimeout) {
      return '连接超时，检查网络后重试';
    }
    if (e.type == DioExceptionType.connectionError) return '连不上服务器，检查网络';
    return '网络异常，请稍后再试';
  }

  /// 统一处理返回：成功写入 token / user，失败返回错误文案。
  String? _consume(Map<String, dynamic> r) {
    if (r['ok'] == true && r['token'] is String) {
      _token = r['token'] as String;
      if (r['user'] is Map) {
        _user = Map<String, dynamic>.from(r['user'] as Map);
      }
      unawaited(_persist());
      notifyListeners();
      return null;
    }
    return '${r['err'] ?? '操作失败'}';
  }
}
