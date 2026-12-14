import 'package:dio/dio.dart';

import '../core/app_config.dart';

/// 音源状态遥测：把每次播放的音质请求、插件加载心跳上报给监控网站
/// （https://a27cf1dbf2c75f88d.app.workbuddy.host/dashboard）。
///
/// 纯尽力而为：网络异常全部静默吞掉，绝不影响播放与 UI。
class StatsService {
  StatsService._();
  static final StatsService instance = StatsService._();

  static final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 4),
      receiveTimeout: const Duration(seconds: 4),
      sendTimeout: const Duration(seconds: 4),
      contentType: Headers.jsonContentType,
    ),
  );

  bool get enabled => AppConfig.statsReportUrl.isNotEmpty;

  /// 播放上报节流：同一音源 + 音质 60 秒内只报一次。
  /// 原来每切一首歌都发一次 HTTP，频繁切歌时是明显的卡顿来源。
  final Map<String, int> _lastPlayReport = <String, int>{};

  /// 上报一次音质请求（播放取流时调用）。
  void reportPlay(String bucket, String quality,
      {bool ok = true, String? song}) {
    if (!enabled) return;
    // 落雪源（api.guazi.fun 脚本，含 lx / lx10 / lx15 等实例）不参与统计
    if (bucket.isEmpty || bucket.startsWith('lx')) return;
    // 去重按「歌」而不是只按桶：同一首同档 60 秒内不重复，
    // 但换歌立刻产生一条新事件（监控页看起来才是实时的）。
    final key = '$bucket|$quality|$ok|${song ?? ''}';
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _lastPlayReport[key] ?? 0;
    if (now - last < 60000) return;
    _lastPlayReport[key] = now;
    _post(AppConfig.statsReportUrl, <String, dynamic>{
      'sharecode': AppConfig.shareCode,
      'src': bucket,
      'name': AppConfig.sourceName(bucket),
      'q': quality,
      'ok': ok,
      if (song != null && song.isNotEmpty) 'song': song,
    });
  }

  /// 上报插件加载心跳（bootstrap 完成后调用）。
  void heartbeat(Map<String, String> statuses) {
    if (!enabled) return;
    final names = <String, String>{};
    for (final k in statuses.keys) {
      names[k] = AppConfig.sourceName(k);
    }
    _post(AppConfig.statsHeartbeatUrl, <String, dynamic>{
      'sharecode': AppConfig.shareCode,
      'statuses': statuses,
      'names': names,
    });
  }

  /// 上报备用接口在线状态（备用音源页巡检后调用）。
  void reportBackup(Map<String, Map<String, dynamic>> items) {
    if (!enabled || items.isEmpty) return;
    _post(AppConfig.statsBackupUrl, <String, dynamic>{
      'sharecode': AppConfig.shareCode,
      'items': items,
    });
  }

  /// 读取最近一次上报的接口状态（纯 HTTP，不拉插件、不建 JS 运行时）。
  ///
  /// 备用音源页进入时用它铺数据：避免一进页面就串行巡检四个接口，
  /// 那会让「长按关于」看起来卡住。
  Future<Map<String, Map<String, dynamic>>?> fetchBackupStatus() async {
    if (!enabled) return null;
    try {
      final resp = await _dio
          .get<dynamic>(AppConfig.statsBackupUrl)
          .timeout(const Duration(seconds: 6));
      final data = resp.data;
      if (data is! Map) return null;
      final raw = data['items'];
      if (raw is! Map) return null;
      final out = <String, Map<String, dynamic>>{};
      raw.forEach((key, value) {
        if (value is Map) {
          out['$key'] = value.map((k, v) => MapEntry('$k', v));
        }
      });
      return out;
    } catch (_) {
      return null;
    }
  }

  /// 累计音质请求汇总（服务端从 reports 聚合）：
  /// `{音源: {total, ok, fail, qualities: {档位: 次数}, last}}`。
  Future<Map<String, Map<String, dynamic>>?> fetchQualitySummary() async {
    if (!enabled) return null;
    try {
      final resp = await _dio
          .get<dynamic>(AppConfig.statsBackupUrl)
          .timeout(const Duration(seconds: 6));
      final data = resp.data;
      if (data is! Map) return null;
      final raw = data['quality'];
      if (raw is! Map) return null;
      final out = <String, Map<String, dynamic>>{};
      raw.forEach((key, value) {
        if (value is Map) {
          out['$key'] = value.map((k, v) => MapEntry('$k', v));
        }
      });
      return out;
    } catch (_) {
      return null;
    }
  }

  void _post(String url, Map<String, dynamic> data) {
    // 遥测失败（无网/超时）不影响任何功能，直接忽略。
    _dio.post(url, data: data).catchError((Object _) => Response(
          requestOptions: RequestOptions(path: url),
        ));
  }
}
