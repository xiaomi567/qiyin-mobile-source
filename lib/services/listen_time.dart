import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_config.dart';
import 'account_service.dart';

/// 听歌时长统计 + 排行榜上报。
///
/// 只做两件事：
/// 1. 把播放器推进的秒数累加起来（本地按天记，App 重启不丢）；
/// 2. 未登录时只记本地，登录后把「还没上报的秒数」分批发给服务端，
///    服务端按天入表，日 / 周 / 月 / 总榜都从这张日表算。
///
/// 上报是「攒够 20 秒再发」，一次最多带 10 分钟，避免频繁请求。
class ListenTime extends ChangeNotifier {
  ListenTime._();
  static final ListenTime instance = ListenTime._();

  static const _kToday = 'listen.time.today.v1'; // {day, sec, pending}
  static const _flushEvery = 20; // 攒够多少秒发一次
  static const _maxBatch = 600; // 单次最多带 10 分钟

  String _day = '';
  int _todaySec = 0;
  int _pending = 0;
  int _totalSec = 0; // 本地累计（含未上报），用于「我的」
  bool _loaded = false;
  bool _sending = false;
  Timer? _timer;

  int get todaySec => _todaySec;
  int get totalSec => _totalSec;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_kToday);
      if (raw != null && raw.isNotEmpty) {
        final m = jsonDecode(raw);
        if (m is Map) {
          _day = '${m['day'] ?? ''}';
          _todaySec = (m['sec'] as num?)?.toInt() ?? 0;
          _pending = (m['pending'] as num?)?.toInt() ?? 0;
        }
      }
    } catch (_) {}
    _rollDay();
    _timer ??= Timer.periodic(const Duration(seconds: 30), (_) {
      unawaited(flush());
    });
    notifyListeners();
  }

  /// 跨天自动归零（本地日期变了就把今天清零，pending 保留继续上报）。
  void _rollDay() {
    final d = _todayKey();
    if (_day != d) {
      _day = d;
      _todaySec = 0;
    }
  }

  String _todayKey() {
    final n = DateTime.now();
    return '${n.year.toString().padLeft(4, '0')}-'
        '${n.month.toString().padLeft(2, '0')}-'
        '${n.day.toString().padLeft(2, '0')}';
  }

  /// 播放器每次推进时调用。delta 单位秒，正常为 1；seek 会给出大值，这里夹住。
  void add(int delta) {
    if (delta <= 0) return;
    if (delta > 3) delta = 1; // seek / 缓冲跳变不计入
    _rollDay();
    _todaySec += delta;
    _totalSec += delta;
    _pending += delta;
    if (_pending >= _flushEvery) unawaited(flush());
    // 每秒都 notify 会让设置页整页重建，10 秒一次够用
    if (_todaySec % 10 == 0) notifyListeners();
  }

  /// 把未上报的秒数发给服务端；未登录 / 无网络时留着下次。
  Future<void> flush() async {
    if (_sending || _pending <= 0) return;
    final token = AccountService.instance.token;
    if (token.isEmpty) {
      unawaited(_persist());
      return;
    }
    _sending = true;
    final batch = _pending > _maxBatch ? _maxBatch : _pending;
    try {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 6),
        receiveTimeout: const Duration(seconds: 8),
        contentType: Headers.jsonContentType,
      ));
      final r = await dio.post<dynamic>(
        '${AppConfig.serverBase}/api/rank/report',
        data: <String, dynamic>{
          'token': token,
          'sec': batch,
          'day': _day,
        },
        queryParameters: <String, dynamic>{'sharecode': AppConfig.shareCode},
      );
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        _pending -= batch;
        if (_pending < 0) _pending = 0;
      }
    } catch (_) {
      // 静默失败：下次 tick 继续
    } finally {
      _sending = false;
      unawaited(_persist());
    }
  }

  Future<void> _persist() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
        _kToday,
        jsonEncode({'day': _day, 'sec': _todaySec, 'pending': _pending}),
      );
    } catch (_) {}
  }

  /// 退出登录后要把本地未上报的清掉，避免把 A 的时长记到 B 头上。
  Future<void> reset() async {
    _pending = 0;
    _todaySec = 0;
    _totalSec = 0;
    _day = _todayKey();
    await _persist();
    notifyListeners();
  }
}
