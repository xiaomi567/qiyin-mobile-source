import 'dart:async';

import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_config.dart';
import '../core/startup_trace.dart';

/// 设备与使用监测：安装量 / 启动次数 / 进出次数 / 使用异常 / 机型统计。
///
/// 数据流向监测页（/monitor）：每台设备分配一个持久化设备号，
/// 冷启动报 launch（首次安装报 install），前后台切换报 enter / exit，
/// 全局错误钩子报 error；机型信息（市场名，如 小米15 / vivo S30）
/// 经原生 MethodChannel 获取后持久化，随每个事件一起上报。
/// 全部尽力而为，失败静默，绝不影响使用。
class MonitorService {
  MonitorService._();
  static final MonitorService instance = MonitorService._();

  static final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 4),
      receiveTimeout: const Duration(seconds: 4),
      sendTimeout: const Duration(seconds: 4),
      contentType: Headers.jsonContentType,
    ),
  );

  static const _deviceKey = 'monitor.deviceId';
  static const _installedKey = 'monitor.installed';
  static const _modelKey = 'monitor.deviceModel';
  static const _brandKey = 'monitor.deviceBrand';
  static const _androidKey = 'monitor.deviceAndroid';
  static const _nativeChannel =
      MethodChannel('com.miummusic.miu_music/native');

  String? _deviceId;
  bool _installed = false;
  Timer? _ping;

  /// 机型信息（获取一次后持久化，避免每次启动都走原生通道）。
  String? _model;
  String? _brand;
  String? _android;

  bool get enabled => AppConfig.monitorEventUrl.isNotEmpty;

  /// 设备号（卡密绑定用）：优先 ANDROID_ID（重装不变），其次随机持久化号。
  String? get deviceId => _deviceId;
  String? get modelName => _model;
  String? get brandName => _brand;
  String? get androidVer => _android;

  /// 取（必要时生成）设备号。卡密「一机一码」必须用重装也不变的号，
  /// 所以先问原生要 ANDROID_ID，拿不到才退回随机号。
  Future<String> ensureDeviceId() async {
    if (_deviceId != null && _deviceId!.isNotEmpty) return _deviceId!;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_deviceKey);
      if (saved != null && saved.isNotEmpty) {
        _deviceId = saved;
        return saved;
      }
    } catch (_) {}
    try {
      final info =
          await _nativeChannel.invokeMapMethod<String, dynamic>('deviceInfo');
      final id = (info?['id'] as String?)?.trim();
      // 部分 ROM 读不到 ANDROID_ID：退到原生的硬件指纹 fid，保证「清数据 /
      // 重装」后设备号不变（否则每次清数据都被当成新设备，体验卡能反复领）。
      final fid = (info?['fid'] as String?)?.trim();
      final stable = (id != null && id.isNotEmpty) ? id : (fid ?? '');
      final model = (info?['model'] as String?)?.trim();
      if (model != null && model.isNotEmpty) _model = model;
      final brand = (info?['brand'] as String?)?.trim();
      if (brand != null && brand.isNotEmpty) _brand = brand;
      final android = (info?['android'] as String?)?.trim();
      if (android != null && android.isNotEmpty) _android = android;
      if (stable.isNotEmpty) {
        _deviceId = 'a-$stable';
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_deviceKey, _deviceId!);
          if (_model != null) await prefs.setString(_modelKey, _model!);
          if (_brand != null) await prefs.setString(_brandKey, _brand!);
          if (_android != null) await prefs.setString(_androidKey, _android!);
        } catch (_) {}
        return _deviceId!;
      }
    } catch (_) {}
    final rnd = Random.secure();
    final buf = StringBuffer();
    for (var i = 0; i < 4; i++) {
      buf.write(rnd.nextInt(1 << 32).toRadixString(16).padLeft(8, '0'));
    }
    _deviceId =
        '${DateTime.now().millisecondsSinceEpoch.toRadixString(16)}-${buf.toString()}';
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_deviceKey, _deviceId!);
    } catch (_) {}
    return _deviceId!;
  }

  /// 启动时调用：取设备号与机型，首启报 install，之后每次冷启动报 launch。
  Future<void> start() async {
    if (!enabled) return;
    StartupTrace.instance.mark('monitor.start');
    try {
      final prefs = await SharedPreferences.getInstance();
      _installed = prefs.getBool(_installedKey) ?? false;
      _model = prefs.getString(_modelKey);
      _brand = prefs.getString(_brandKey);
      _android = prefs.getString(_androidKey);
    } catch (_) {
      // 存储不可用时用会话内随机号，至少本次运行可统计
      _deviceId ??= 'sess-${DateTime.now().millisecondsSinceEpoch.toRadixString(16)}';
    }
    // 设备号：ANDROID_ID 优先（卡密绑定依赖它，重装不变）
    await ensureDeviceId();
    // 机型信息：没有缓存时向原生取一次（市场名优先），失败不影响监测
    if (_model == null || _model!.isEmpty) {
      await _fetchDeviceInfo();
    }
    if (!_installed) {
      _installed = true;
      _report('install');
      _startPing();
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_installedKey, true);
      } catch (_) {}
    } else {
      _report('launch');
    }
  }

  /// 经原生通道取机型信息并持久化。
  Future<void> _fetchDeviceInfo() async {
    try {
      final info =
          await _nativeChannel.invokeMapMethod<String, dynamic>('deviceInfo');
      if (info == null) return;
      final model = (info['model'] as String?)?.trim();
      final brand = (info['brand'] as String?)?.trim();
      final android = (info['android'] as String?)?.trim();
      if (model == null || model.isEmpty) return;
      _model = model;
      _brand = (brand != null && brand.isNotEmpty) ? brand : null;
      _android = (android != null && android.isNotEmpty) ? android : null;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_modelKey, _model!);
      if (_brand != null) await prefs.setString(_brandKey, _brand!);
      if (_android != null) await prefs.setString(_androidKey, _android!);
    } catch (_) {
      // 原生通道不可用（非 Android / 调试环境），机型留空
    }
  }

  /// 进入前台。
  void enter() {
    _report('enter');
    _startPing();
  }

  /// 前台心跳：每 60 秒报一次，让监测页的「当前在线」反映真正在用的人。
  /// 之前只在 install/launch/enter/exit 时上报，事件后 90 秒就不算在线了，
  /// 所以在线数长期是 0。
  void _startPing() {
    _ping?.cancel();
    _ping = Timer.periodic(
      const Duration(seconds: 60),
      (_) => _report('ping'),
    );
  }

  void _stopPing() {
    _ping?.cancel();
    _ping = null;
  }

  /// 退到后台 / 被划掉。
  void exit() {
    _stopPing();
    _report('exit');
  }

  /// 使用过程中产生的错误（Flutter 框架错误 / 未捕获异常 / 崩溃）。
  void error(String message, {String? stack}) {
    final msg = message.length > 400 ? message.substring(0, 400) : message;
    final st = (stack ?? '');
    _report('error', extra: {
      'msg': msg,
      if (st.isNotEmpty) 'stack': st.length > 1500 ? st.substring(0, 1500) : st,
    });
  }

  /// 诊断信息（排查通知栏等问题用）：走已验证可用的设备事件通道。
  void diag(String message) {
    final msg = message.length > 800 ? message.substring(0, 800) : message;
    _report('diag', extra: {'msg': msg});
  }

  void _report(String type, {Map<String, dynamic>? extra}) {
    if (!enabled) return;
    _dio.post(
      AppConfig.monitorEventUrl,
      data: <String, dynamic>{
        'sharecode': AppConfig.shareCode,
        'device': _deviceId ?? 'unknown',
        'type': type,
        'ver': AppConfig.versionName,
        'code': AppConfig.versionCode,
        if (_model != null) 'model': _model,
        if (_brand != null) 'brand': _brand,
        if (_android != null) 'android': _android,
        if (extra != null) ...extra,
      },
    ).catchError((Object _) => Response(
          requestOptions: RequestOptions(path: AppConfig.monitorEventUrl),
        ));
  }
}
