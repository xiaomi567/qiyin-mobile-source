import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../core/app_config.dart';
import 'account_service.dart';

/// 榜单里的一条（听歌时长榜）。
class ListenRankRow {
  const ListenRankRow({
    required this.rank,
    required this.nick,
    required this.avatar,
    required this.sec,
    required this.me,
    this.qq = '',
    this.email = '',
  });

  final int rank;
  final String nick;
  final String avatar;
  final int sec;
  final bool me;
  final String qq;
  final String email;

  /// QQ 邮箱里取出 QQ 号：服务端没给 qq 时用它兜底，保证头像能显示。
  String get _qqNum {
    if (qq.isNotEmpty) return qq;
    final m = RegExp(r'^(\d{4,12})@qq\.com$')
        .firstMatch(email.trim().toLowerCase());
    return m?.group(1) ?? '';
  }

  String get avatarUrl {
    if (avatar.isNotEmpty) return avatar;
    final q = _qqNum;
    if (q.isNotEmpty) return 'https://q1.qlogo.cn/g?b=qq&nk=$q&s=640';
    return '';
  }

  String get durationText => fmtListenDuration(sec);
}

/// 12 小时 34 分 / 34 分钟。
String fmtListenDuration(int sec) {
  if (sec <= 0) return '0 分钟';
  final h = sec ~/ 3600;
  final m = (sec % 3600) ~/ 60;
  if (h > 0) return m > 0 ? '$h 小时 $m 分' : '$h 小时';
  if (m > 0) return '$m 分钟';
  return '$sec 秒';
}

/// 听歌排行榜数据源：日 / 周 / 月 / 总四档共用一个接口。
class ListenRankService extends ChangeNotifier {
  ListenRankService._();
  static final ListenRankService instance = ListenRankService._();

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 12),
  ));

  final Map<String, List<ListenRankRow>> _cache =
      <String, List<ListenRankRow>>{};
  final Map<String, int> _players = <String, int>{};
  final Map<String, int> _meRank = <String, int>{};
  bool _loading = false;
  String _err = '';

  bool get loading => _loading;
  String get err => _err;

  List<ListenRankRow> rowsOf(String period) =>
      _cache[period] ?? const <ListenRankRow>[];
  int playersOf(String period) => _players[period] ?? 0;
  int meRankOf(String period) => _meRank[period] ?? 0;

  Future<void> fetch(String period) async {
    _loading = true;
    _err = '';
    notifyListeners();
    try {
      final r = await _dio.get<dynamic>(
        '${AppConfig.serverBase}/api/rank',
        queryParameters: <String, dynamic>{
          'period': period,
          'token': AccountService.instance.token,
          'limit': '50',
          'sharecode': AppConfig.shareCode,
        },
      );
      final d = r.data;
      if (d is Map && d['ok'] == true) {
        final list = <ListenRankRow>[];
        for (final it in (d['list'] as List? ?? const [])) {
          if (it is! Map) continue;
          list.add(ListenRankRow(
            rank: (it['rank'] as num?)?.toInt() ?? (list.length + 1),
            nick: '${it['nick'] ?? ''}',
            avatar: '${it['avatar'] ?? ''}',
            qq: '${it['qq'] ?? ''}',
            email: '${it['email'] ?? ''}',
            sec: (it['sec'] as num?)?.toInt() ?? 0,
            me: it['me'] == true,
          ));
        }
        _cache[period] = list;
        _players[period] = (d['players'] as num?)?.toInt() ?? list.length;
        final mine = d['me'];
        _meRank[period] =
            mine is Map ? ((mine['rank'] as num?)?.toInt() ?? 0) : 0;
      } else {
        _err = '榜单加载失败';
      }
    } on DioException catch (e) {
      _err = (e.type == DioExceptionType.connectionTimeout ||
              e.type == DioExceptionType.receiveTimeout)
          ? '网络超时，下拉重试'
          : '网络异常，下拉重试';
    } catch (_) {
      _err = '榜单加载失败';
    } finally {
      _loading = false;
      notifyListeners();
    }
  }
}
