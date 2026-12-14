import 'package:dio/dio.dart';

import '../core/app_config.dart';
import '../services/monitor_service.dart';

/// 管理后台异常自动采集器。
///
/// 统一把运行期遇到的各类异常上报到服务端 `/api/report/exception`，
/// 后台网页据此汇总「播放转圈 / 插件识别失败 / 闪退 / 加载超时 / 音源切换报错」。
///
/// 设计原则（与既有监测设施一致）：
/// - 绝不抛异常、绝不影响主流程；上报失败静默丢弃。
/// - 独立 Dio，短超时（3s），避免阻塞。
/// - 同类型异常做 5s 内去重，防止一次故障刷屏式上报。
class ExceptionReporter {
  ExceptionReporter._();
  static final ExceptionReporter instance = ExceptionReporter._();

  static String get _url => AppConfig.exceptionReportUrl;

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 3),
      receiveTimeout: const Duration(seconds: 3),
      sendTimeout: const Duration(seconds: 3),
      contentType: Headers.jsonContentType,
    ),
  );

  final Map<String, int> _lastSent = {};

  /// 上报一条异常。
  /// [type] 取值：spinning / plugin_fail / crash / timeout / source_switch / other
  void report(
    String type,
    String msg, {
    String? stack,
    String? extra,
  }) {
    _send(_url, type, msg, stack: stack, extra: extra);
  }

  /// 闪退 / 未捕获异常（来自 runZonedGuarded / FlutterError.onError）。
  void reportCrash(Object error, StackTrace? stack) {
    _send(
      _url,
      'crash',
      error.toString(),
      stack: stack?.toString(),
    );
  }

  void _send(
    String url,
    String type,
    String msg, {
    String? stack,
    String? extra,
  }) {
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      // 5 秒内同类型去重
      final last = _lastSent[type] ?? 0;
      if (now - last < 5000) return;
      _lastSent[type] = now;

      final mon = MonitorService.instance;
      final payload = <String, dynamic>{
        'type': type,
        'msg': (msg).length > 500 ? msg.substring(0, 500) : msg,
        'stack': (stack ?? '').length > 4000
            ? stack!.substring(0, 4000)
            : (stack ?? ''),
        'extra': (extra ?? '').length > 500
            ? extra!.substring(0, 500)
            : (extra ?? ''),
        'device': mon.deviceId ?? '',
        'ver': AppConfig.versionName,
        'model': mon.modelName ?? '',
        'brand': mon.brandName ?? '',
        'android': mon.androidVer ?? '',
      };
      _dio
          .post(url, data: payload)
          .timeout(const Duration(seconds: 3))
          .catchError(
            (_, __) => Response(requestOptions: RequestOptions(path: url)),
          );
    } catch (_) {
      // 诊断设施自身不能成为崩溃源
    }
  }
}
