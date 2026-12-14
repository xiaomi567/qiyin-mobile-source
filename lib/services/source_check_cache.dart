import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 音源检测结果的「落盘快照」。
///
/// 背景：备用音源页原来每次进来都是空白，点一次「检测」要等 10~30 秒
/// （搜索 + 逐曲取流），退出软件再打开又得重新跑一遍，体感极慢。
/// 这里把最近一次检测的**结论行**（副标题）+ 时间写进 prefs，
/// 进页面立刻显示上次结果，同时在后台静默刷新，用户不用再等首次检测。
class CheckSnapshot {
  const CheckSnapshot({
    required this.subtitle,
    required this.ok,
    required this.at,
    this.song = '',
  });

  /// 直接显示在行内的结论，例如「完整版可用 · 晴天 · 812ms」。
  final String subtitle;
  final bool ok;
  final DateTime at;

  /// 最近一次实测的曲名（弹窗 / 提示用）。
  final String song;

  /// 5 分钟内的结论才算「当前有效」；更老的只是历史，展示时必须标明。
  bool get fresh =>
      DateTime.now().difference(at) < const Duration(minutes: 5);

  /// 行内结论：新鲜结果直接显示，过期结果明确写成「上次实测」，
  /// 不把几分钟前的一次成功当成此刻还可用（不做假结果）。
  String get displaySubtitle => fresh
      ? '$subtitle · $ageLabel'
      : '上次实测（$ageLabel）：$subtitle';

  String get ageLabel {
    final d = DateTime.now().difference(at);
    if (d.inMinutes < 1) return '刚刚';
    if (d.inMinutes < 60) return '${d.inMinutes} 分钟前';
    if (d.inHours < 24) return '${d.inHours} 小时前';
    return '${d.inDays} 天前';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        's': subtitle,
        'ok': ok,
        'at': at.millisecondsSinceEpoch,
        'song': song,
      };

  static CheckSnapshot? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final s = '${raw['s'] ?? ''}';
    final at = (raw['at'] as num?)?.toInt() ?? 0;
    if (s.isEmpty || at <= 0) return null;
    return CheckSnapshot(
      subtitle: s,
      ok: raw['ok'] == true,
      at: DateTime.fromMillisecondsSinceEpoch(at),
      song: '${raw['song'] ?? ''}',
    );
  }
}

/// 内置音源（华为 / Apple Music / JOOX / 网易云 / Embeat）的检测快照中心。
///
/// 单例 + [ChangeNotifier]：页面订阅它，检测结果无论是「手动点检测」
/// 还是「后台静默刷新」，副标题都会实时更新，不用退出软件重进。
class SourceCheckCache extends ChangeNotifier {
  SourceCheckCache._();

  static final SourceCheckCache instance = SourceCheckCache._();

  static const String _prefKey = 'check.snapshot.v1';

  static const String huawei = 'hw';
  static const String apple = 'apple';
  static const String joox = 'joox';
  static const String netease = 'netease';
  static const String kugou = 'kugou';
  static const String embit = 'embit';

  final Map<String, CheckSnapshot> _snapshots = {};
  final Map<String, bool> _running = {};

  bool _loaded = false;
  bool get loaded => _loaded;

  bool running(String key) => _running[key] == true;

  CheckSnapshot? snapshot(String key) => _snapshots[key];

  bool get anyRunning => _running.values.any((v) => v);

  /// 冷启动读一次（几十毫秒，纯本地）。
  Future<void> init() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_prefKey);
      if (raw != null && raw.isNotEmpty) {
        final m = jsonDecode(raw);
        if (m is Map) {
          for (final entry in m.entries) {
            final snap = CheckSnapshot.fromJson(entry.value);
            if (snap != null) _snapshots['${entry.key}'] = snap;
          }
        }
      }
    } catch (_) {}
    notifyListeners();
  }

  void markRunning(String key, bool value) {
    _running[key] = value;
    notifyListeners();
  }

  Future<void> save(
    String key, {
    required String subtitle,
    required bool ok,
    String song = '',
  }) async {
    final snap = CheckSnapshot(
      subtitle: subtitle,
      ok: ok,
      at: DateTime.now(),
      song: song,
    );
    _snapshots[key] = snap;
    _running[key] = false;
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
        _prefKey,
        jsonEncode(<String, dynamic>{
          for (final e in _snapshots.entries) e.key: e.value.toJson(),
        }),
      );
    } catch (_) {}
  }

  /// 某项是否该在进页面时后台刷新：没结果 → 刷；超过 5 分钟 → 刷。
  /// 从 15 分钟收紧到 5 分钟，真实结果更快回到界面上。
  bool staleOf(String key) {
    final s = _snapshots[key];
    if (s == null) return true;
    return DateTime.now().difference(s.at) > const Duration(minutes: 5);
  }
}
