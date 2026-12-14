import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_config.dart';
import 'secret.dart';

/// 启动追踪（诊断用）：把启动链路上每个关键节点的进度即时上报到服务端，
/// 并同步落一份本地 trace.log。
///
/// 用途：定位「白屏 / 闪退」到底死在哪一步。进程若在两步之间死亡，
/// 服务端收到的最后一条 trace 就是死亡点前最后进入的节点。
///
/// 设计约束：
/// - 所有方法绝不抛异常（诊断设施不能成为新的崩溃源）；
/// - 上报走独立 Dio，超时 3s，失败静默；
/// - 节点名统一小写点分：`main.runApp` / `sandbox.lx.runtime` 等；
/// - start() 之前产生的节点先入待发队列，start() 就绪后整批补发。
class StartupTrace {
  StartupTrace._();

  static final StartupTrace instance = StartupTrace._();

  static final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 3),
      receiveTimeout: const Duration(seconds: 3),
      sendTimeout: const Duration(seconds: 3),
      contentType: Headers.jsonContentType,
    ),
  );

  static const _deviceKey = 'monitor.deviceId'; // 与 MonitorService 共用
  static String get _traceUrl =>
      'https://${Secret.gatewayHost}/api/trace?${Secret.shareParam}';

  String? _deviceId;
  bool _ready = false;
  Timer? _heartbeat;
  File? _logFile;
  final List<String> _fileLines = <String>[];
  final List<Map<String, dynamic>> _unsent = <Map<String, dynamic>>[];

  /// 当前阶段（心跳携带）：每进入一个新节点就更新，用于判断挂死位置。
  String phase = 'init';

  /// 启动：恢复设备号、补传上次未来得及上传的日志、补发待发队列、开启心跳。
  /// 不抛异常；未就绪前的 mark 会进待发队列。
  Future<void> start() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      var id = prefs.getString(_deviceKey);
      if (id == null || id.isEmpty) {
        final rnd = Random.secure();
        final buf = StringBuffer();
        for (var i = 0; i < 4; i++) {
          buf.write(rnd.nextInt(1 << 32).toRadixString(16).padLeft(8, '0'));
        }
        id = '${DateTime.now().millisecondsSinceEpoch.toRadixString(16)}-$buf';
        await prefs.setString(_deviceKey, id);
      }
      _deviceId = id;
    } catch (_) {
      _deviceId ??=
          'sess-${DateTime.now().millisecondsSinceEpoch.toRadixString(16)}';
    }
    try {
      final dir = await getApplicationSupportDirectory();
      _logFile = File('${dir.path}/trace.log');
      // 上次运行未来得及上传的内容，整段补传一次
      if (await _logFile!.exists()) {
        final old = await _logFile!.readAsString();
        if (old.trim().isNotEmpty) {
          _send('tracefile', {
            'log':
                old.length > 6000 ? old.substring(old.length - 6000) : old,
          });
        }
        await _logFile!.writeAsString('', flush: true);
      }
    } catch (_) {}
    _ready = true;
    // 补发 start() 就绪前积压的节点
    if (_unsent.isNotEmpty) {
      final batch = List<Map<String, dynamic>>.from(_unsent);
      _unsent.clear();
      for (final entry in batch) {
        _send(entry['type'] as String, entry['extra'] as Map<String, dynamic>?);
      }
    }
    // 追踪通道就绪锚点：心跳与后续节点都以它为基准
    mark('trace.start');
    _flushFile();
    _heartbeat?.cancel();
    // 心跳只用来兜住「两个节点之间卡死」这种没有 mark 的情形；
    // 15s 一次足够定位，且不会持续耗电/耗流量。
    _heartbeat = Timer.periodic(const Duration(seconds: 15), (_) {
      _send('hb', null);
    });
  }

  /// 记录一个节点。进入某个「可能致命」的操作**之前**调用，
  /// 操作完成后再调用一次 `mark('xxx.done')`，即可用两点夹出死亡点。
  void mark(String step) {
    phase = step;
    final line = '${DateTime.now().millisecondsSinceEpoch ~/ 1000} $step';
    _fileLines.add(line);
    if (_fileLines.length > 400) _fileLines.removeAt(0);
    _enqueue('mark', {'step': step});
    _flushFile();
  }

  /// 记录一次已捕获的异常（不会致命，但说明该节点出了问题）。
  void fail(String step, Object error, [StackTrace? stack]) {
    phase = '$step#fail';
    final msg = '$error';
    _enqueue('mark', {
      'step': step,
      'fail': msg.length > 300 ? msg.substring(0, 300) : msg,
      if (stack != null)
        'stack': '$stack'.length > 800 ? '$stack'.substring(0, 800) : '$stack',
    });
    _flushFile();
  }

  void _enqueue(String type, Map<String, dynamic>? extra) {
    if (_ready) {
      _send(type, extra);
    } else {
      _unsent.add({'type': type, 'extra': extra});
    }
  }

  void _send(String type, Map<String, dynamic>? extra) {
    if (!_ready) return;
    try {
      _dio.post(
        _traceUrl,
        data: <String, dynamic>{
          // 隧道会丢掉 POST 的 query，服务端校验必须能读到 body 里的 sharecode，
          // 否则一律 403（上一版就是因此一条追踪都没收到）。
          'sharecode': AppConfig.shareCode,
          'device': _deviceId ?? 'unknown',
          'ver': AppConfig.versionName,
          'code': AppConfig.versionCode,
          'type': type,
          'phase': phase,
          if (extra != null) ...extra,
        },
      ).catchError((Object _) => Response(
            requestOptions: RequestOptions(path: _traceUrl),
          ));
    } catch (_) {}
  }

  void _flushFile() {
    final file = _logFile;
    if (file == null || _fileLines.isEmpty) return;
    final lines = List<String>.from(_fileLines);
    _fileLines.clear();
    // 异步追加；容量超限时从头截断
    file.writeAsString('${lines.join('\n')}\n', mode: FileMode.append).then((_) async {
      try {
        final len = await file.length();
        if (len > 262144) {
          final text = await file.readAsString();
          await file.writeAsString(text.substring(text.length - 131072),
              flush: true);
        }
      } catch (_) {}
    }).catchError((_) {});
  }

  /// 停止心跳（正常退出时调用，避免无谓上报）。
  void stop() {
    _heartbeat?.cancel();
    _heartbeat = null;
  }
}
