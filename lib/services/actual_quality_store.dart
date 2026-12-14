import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 记住「这首歌实际取流拿到的是哪一档」。
///
/// 为什么要单独存：播放页的音质胶囊、音质面板、下载页都只拿得到
/// 「用户偏好档位」，而服务端给回来的可能是降级过的档（会员到期、
/// 该曲没有无损、平台转码）。以前只能等取流那一次网络往返结束才知道，
/// 表现就是「进播放页先显示无损，几秒后才变 320k」，或者干脆一直显示错。
///
/// 这里把每次实际拿到的档位按 uid 记住：
/// * 内存命中 <1μs，播放页首帧就能显示真实档位；
/// * 落盘一份（节流 3 秒写一次），冷启动进播放页 / 断网也记得；
/// * 只存最近 500 首，超出按最后命中时间淘汰。
class ActualQualityStore {
  ActualQualityStore._();

  static final ActualQualityStore instance = ActualQualityStore._();

  static const String _key = 'aq.map.v1';
  static const int _maxEntries = 500;

  /// uid -> 档位 key（汽水五档：hires / flac / atmos / 320k / 128k）
  final Map<String, String> _mem = <String, String>{};

  /// uid -> 最近一次命中时间（epoch ms），用于淘汰
  final Map<String, int> _at = <String, int>{};

  bool _loaded = false;
  bool _dirty = false;
  Timer? _flush;

  /// 冷启动读盘一次（幂等，重复调用直接返回）。
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_key);
      if (raw == null || raw.isEmpty) return;
      final map = jsonDecode(raw);
      if (map is! Map) return;
      map.forEach((k, v) {
        if (v is List && v.length >= 2) {
          final q = '${v[0]}';
          final at = v[1];
          if (q.isEmpty) return;
          _mem['$k'] = q;
          _at['$k'] = at is num ? at.toInt() : 0;
        }
      });
    } catch (_) {}
  }

  /// 拿到这首歌实际下发过的档位；没有记录返回 null。
  String? get(String uid) {
    if (uid.isEmpty) return null;
    return _mem[uid];
  }

  /// 记录实际档位。与已有记录相同时不写盘，避免每首歌都触发一次 IO。
  void put(String uid, String quality) {
    if (uid.isEmpty || quality.isEmpty) return;
    if (_mem[uid] == quality) {
      _at[uid] = DateTime.now().millisecondsSinceEpoch;
      return;
    }
    _mem[uid] = quality;
    _at[uid] = DateTime.now().millisecondsSinceEpoch;
    _dirty = true;
    _scheduleFlush();
  }

  void _scheduleFlush() {
    // 播放时一首接一首地取流，如果每次 put 都立刻写盘会造成连续 IO。
    // 攒 3 秒一起写，退出前由 [_flushNow] 兜一次。
    _flush ??= Timer(const Duration(seconds: 3), () {
      _flush = null;
      unawaited(_flushNow());
    });
  }

  Future<void> _flushNow() async {
    if (!_dirty) return;
    _dirty = false;
    try {
      if (_mem.length > _maxEntries) {
        final keys = _at.keys.toList()
          ..sort((a, b) => (_at[a] ?? 0).compareTo(_at[b] ?? 0));
        for (final k in keys.take(_mem.length - _maxEntries)) {
          _mem.remove(k);
          _at.remove(k);
        }
      }
      final out = <String, List<Object>>{};
      _mem.forEach((k, v) => out[k] = <Object>[v, _at[k] ?? 0]);
      final p = await SharedPreferences.getInstance();
      await p.setString(_key, jsonEncode(out));
    } catch (_) {}
  }
}
