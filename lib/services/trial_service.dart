import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';


/// 手机端免费试用计时（**已停用**）。
///
/// 体验卡 / 送一天会员的机制已按需求取消：所有未绑定有效卡密的设备
/// 一律是未激活状态（只保留浮光皮肤 + 基础播放），会员功能必须激活后使用。
/// 这里保留类与接口只为兼容旧存档与外部引用，不再计时、不再限制。
class TrialService extends ChangeNotifier {
  TrialService._();
  static final TrialService instance = TrialService._();

  static const String _startKey = 'trial.startAt';

  /// 免费试用时长：1 天。
  static const Duration duration = Duration(days: 1);

  DateTime? _startAt;
  bool _loaded = false;
  Timer? _expiry;

  /// 体验卡已取消：任何形态都不再启用试用计时。
  bool get enabled => false;

  bool get loaded => _loaded;

  DateTime? get startAt => _startAt;

  /// 已用时长（起点缺失时按 0 算，避免误判成已过期）。
  Duration get used {
    final start = _startAt;
    if (start == null) return Duration.zero;
    final d = DateTime.now().difference(start);
    return d.isNegative ? Duration.zero : d;
  }

  /// 剩余试用时长。
  Duration get remaining {
    final left = duration - used;
    return left.isNegative ? Duration.zero : left;
  }

  /// 试用是否用尽。
  bool get expired => enabled && _loaded && remaining == Duration.zero;

  /// 「28:31」样式的剩余时间，用于设置页展示。
  String get remainingText {
    final d = remaining;
    final m = d.inMinutes;
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  /// 启动时调用一次：读起点（没有就写入当前时间），并把到期定时器挂上。
  Future<void> start() async {
    if (!enabled) {
      _loaded = true;
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getInt(_startKey);
      if (saved == null || saved <= 0) {
        final now = DateTime.now().millisecondsSinceEpoch;
        await prefs.setInt(_startKey, now);
        _startAt = DateTime.fromMillisecondsSinceEpoch(now);
      } else {
        _startAt = DateTime.fromMillisecondsSinceEpoch(saved);
      }
    } catch (e) {
      debugPrint('试用计时初始化失败：$e');
      _startAt ??= DateTime.now();
    }
    _loaded = true;
    _schedule();
    notifyListeners();
  }

  /// 到期那一刻只通知一次，不用每秒刷新整个界面。
  void _schedule() {
    _expiry?.cancel();
    final left = remaining.inMilliseconds;
    if (left <= 0) return;
    _expiry = Timer(Duration(milliseconds: left), notifyListeners);
  }

  /// 激活成功后停掉计时器。
  void stop() {
    _expiry?.cancel();
    _expiry = null;
  }

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }
}
