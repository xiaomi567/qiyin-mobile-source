import 'dart:async';

import 'package:dio/dio.dart';

import '../services/monitor_service.dart';
import 'app_config.dart';

/// 云端音源开关。
///
/// 管理页（/sources）可以随时停用某个音源，客户端定期拉取这份配置后
/// 立即在「搜索 / chip / 换源」三个入口过滤掉，不需要发版。
///
/// 拉取失败时保持上一次的结果（不因为一次网络抖动把所有音源都放开）。
class RemoteSources {
  RemoteSources._();
  static final RemoteSources instance = RemoteSources._();

  final Set<String> _off = <String>{};

  /// 栖音汽水总开关（云端 /qsmon 控制）。关闭后 2 秒内本机停止搜索/取流。
  bool _qishuiOn = true;
  bool get qishuiOn => _qishuiOn;

  /// 三平台聚合源（栖音聚合源V8）各自开关，云端 /aggmon 控制。
  final Map<String, bool> _aggOn = <String, bool>{
    'wy': true,
    'kg': true,
    'qq': true,
  };

  /// 把曲目 source（wy / kg / qq / tx / 带前缀的 qt:wy …）归一成聚合源 key。
  static String? aggKey(String source) {
    var s = source.trim().toLowerCase();
    final i = s.lastIndexOf(':');
    if (i >= 0) s = s.substring(i + 1);
    if (s.isEmpty) return null;
    if (s == 'wy' || s == 'netease' || s.startsWith('wy')) return 'wy';
    if (s == 'kg' || s == 'kugou' || s.startsWith('kg')) return 'kg';
    if (s == 'qq' || s == 'tx' || s.startsWith('qqmusic')) return 'qq';
    return null;
  }

  /// 某个聚合源此刻是否允许使用（默认允许，配置没下发不误伤）。
  bool aggOn(String source) {
    final k = aggKey(source);
    if (k == null) return true;
    return _aggOn[k] ?? true;
  }

  /// 全部聚合源的开关快照（调试 / 界面用）。
  Map<String, bool> get aggMap => Map<String, bool>.unmodifiable(_aggOn);

  DateTime? _at;
  bool _loading = false;
  Timer? _timer;

  /// 是否已经成功拉到过一次配置。
  bool get loaded => _at != null;

  /// 当前被云端停用的音源 id（wy / tx / kg …）。
  Set<String> get off => Set<String>.unmodifiable(_off);

  bool allowed(String id) => !_off.contains(id);

  /// 搜索 / 换源前调用：距上次同步超过 [maxAge] 就先拉一次，
  /// 保证「管理页刚停用的源，下一次搜索立刻搜不到」。
  Future<void> ensureFresh({
    Duration maxAge = const Duration(seconds: 2),
  }) async {
    final at = _at;
    if (at != null && DateTime.now().difference(at) < maxAge) return;
    await refresh();
  }

  /// 启动时调用：立刻拉一次，之后每 2 秒刷新（后台关源 2 秒内生效）。
  Future<void> start() async {
    await refresh();
    _timer?.cancel();
    _timer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(refresh()),
    );
  }

  Future<void> refresh() async {
    if (_loading) return;
    _loading = true;
    try {
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 6),
          receiveTimeout: const Duration(seconds: 6),
          headers: const {'Accept': 'application/json'},
        ),
      );
      // 带上设备号：控制台按「设备」拉黑后，即使换了 IP 也能立刻停用
      final dev = MonitorService.instance.deviceId ?? '';
      final url = dev.isEmpty
          ? AppConfig.sourcesEndpoint
          : '${AppConfig.sourcesEndpoint}&dev=$dev';
      final resp = await dio.get<dynamic>(url);
      final data = resp.data;
      if (data is Map && data['off'] is List) {
        _off
          ..clear()
          ..addAll(
            (data['off'] as List)
                .map((e) => '$e'.trim())
                .where((e) => e.isNotEmpty),
          );
        if (data['qishui'] is bool) {
          _qishuiOn = data['qishui'] as bool;
        } else {
          _qishuiOn = !_off.contains('sd');
        }
        // 被拉黑：立刻视为汽水关闭，播放/搜索都停
        if (data['blocked'] == true) {
          _qishuiOn = false;
          for (final k in _aggOn.keys.toList()) {
            _aggOn[k] = false;
          }
        }
        final agg = data['agg'];
        if (agg is Map) {
          for (final k in _aggOn.keys.toList()) {
            final v = agg[k];
            if (v is bool) _aggOn[k] = v;
          }
        }
        _at = DateTime.now();
      }
    } catch (_) {
      // 静默失败：保留上次配置
    } finally {
      _loading = false;
    }
  }
}
