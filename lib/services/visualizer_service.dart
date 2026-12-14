import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// 频谱服务：把系统 Visualizer 采到的 8 段能量暴露给 UI。
///
/// 数据来源有两条：
///  1. 原生 `MiuVisualizer`（绑定 just_audio 的 audioSessionId）通过 EventChannel 推过来 —— 真律动；
///  2. 拿不到（ROM 关了 Visualizer / 桌面端 / iOS）时用 Ticker 生成呼吸曲线 —— 画面不会死。
///
/// 锁屏（原生自绘）与 App 内播放页（Flutter AuroraFlow）读的是同一份数据，
/// 所以解锁那一刻流光的节奏是连续的。
class VisualizerService {
  VisualizerService._();

  static final VisualizerService instance = VisualizerService._();

  static const MethodChannel _ch = MethodChannel('com.miummusic.miu_music/native');
  static const EventChannel _evt = EventChannel('com.miummusic.miu_music/visualizer');

  /// 8 段频段能量（0..1）。
  final ValueNotifier<List<double>> levels =
      ValueNotifier<List<double>>(List<double>.filled(8, 0));

  /// 是否真的在跟着音乐动（false 时是呼吸兜底）。
  bool live = false;

  bool _playing = false;
  bool _inited = false;
  StreamSubscription<dynamic>? _sub;
  Ticker? _ticker;
  double _t = 0;
  int _lastSession = -1;
  DateTime _lastFrame = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> init() async {
    if (_inited) return;
    _inited = true;
    try {
      _sub = _evt.receiveBroadcastStream().listen(
        _onData,
        onError: (_) {},
        cancelOnError: false,
      );
    } catch (_) {}
    _ticker ??= Ticker(_tick)..start();
  }

  void dispose() {
    _sub?.cancel();
    _sub = null;
    _ticker?.dispose();
    _ticker = null;
    _inited = false;
  }

  /// 绑定当前音频会话（切歌后 sessionId 可能变化）。
  Future<void> attach(int? sessionId) async {
    if (sessionId == null || sessionId <= 0) return;
    if (sessionId == _lastSession) return;
    _lastSession = sessionId;
    try {
      await _ch.invokeMethod<void>('vizAttach', {'sessionId': sessionId});
    } catch (_) {}
  }

  void setPlaying(bool playing) {
    _playing = playing;
  }

  void _onData(dynamic event) {
    if (event is! List) return;
    final next = List<double>.generate(
      event.length < 8 ? 8 : 8,
      (i) => i < event.length ? ((event[i] as num).toDouble()) : 0,
      growable: false,
    );
    levels.value = next;
    live = next.reduce(math.max) > 0.01;
    _lastFrame = DateTime.now();
  }

  /// 呼吸兜底：原生频谱不可用 / 暂停时让流光保持流动。
  void _tick(Duration elapsed) {
    // 有真频谱就不再自己造（省电）
    if (live && DateTime.now().difference(_lastFrame).inMilliseconds < 700) return;
    _t += 1 / 60;
    final amp = _playing ? 1.0 : 0.42;
    levels.value = List<double>.generate(8, (i) {
      final p = _t * (1.05 + i * 0.135) + i * 0.7;
      final v = 0.40 +
          0.34 * math.sin(p) +
          0.16 * math.sin(p * 2.3 + i * 1.7) +
          0.08 * math.sin(p * 3.7);
      return (v * amp).clamp(0.0, 1.0);
    }, growable: false);
  }
}
