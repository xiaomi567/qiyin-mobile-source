import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

/// 桌面歌词：原生悬浮窗（WindowManager + TYPE_APPLICATION_OVERLAY）。
///
/// 权限是「显示在其他应用上层」（SYSTEM_ALERT_WINDOW），必须由用户手动授权：
/// 首次开启会跳系统设置页，回到 App 再开一次即可。
class LyricOverlay {
  LyricOverlay._();

  static final LyricOverlay instance = LyricOverlay._();

  static const _channel = MethodChannel('com.miummusic.miu_music/native');

  /// 开关状态（UI 直接 watch）。
  final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);

  Timer? _rainbowTimer;

  /// 1.51 渐变歌词：当前色相 + 目标色相，逐帧平滑推进而不是硬切。
  double _hue = 0;
  double _targetHue = 0;
  int _hueStep = 0;

  bool get isRainbow => _rainbowTimer != null;

  /// 五颜六色（1.51 升级为「渐变歌词」）：
  /// 每 100ms 把色相朝目标平滑推进一小步，观感上是连续渐变；
  /// 每隔一段时间 / 切歌时换一个目标色相，实现「不同配色」过渡。
  void startRainbow() {
    _rainbowTimer?.cancel();
    _hue = 0;
    _targetHue = 30;
    _hueStep = 0;
    void tick() {
      _hueStep++;
      // 每 ~40 步（4 秒）换一个新目标色相，跨度 90~180 度，配色明显不同。
      if (_hueStep % 40 == 0) {
        _targetHue = (_targetHue + 90 + (_hueStep % 3) * 30) % 360;
      }
      // 沿最短弧线逼近目标，每步最多 6 度 → 渐变顺滑不跳色。
      var diff = _targetHue - _hue;
      if (diff > 180) diff -= 360;
      if (diff < -180) diff += 360;
      _hue = (_hue + diff.clamp(-6.0, 6.0) + 360) % 360;
      final color = HSVColor.fromAHSV(1, _hue, 0.62, 1).toColor();
      configure(color: color.toARGB32());
    }

    tick();
    _rainbowTimer = Timer.periodic(const Duration(milliseconds: 100), (_) => tick());
  }

  /// 切歌 / 播放跳转时调用：把渐变歌词切到一个全新配色区间。
  /// 非渐变模式直接忽略（零开销）。
  void onTrackChanged() {
    if (!isRainbow) return;
    _targetHue = (_hue + 120 + (_hueStep % 4) * 20) % 360;
    _hueStep = 0;
  }

  void stopRainbow() {
    _rainbowTimer?.cancel();
    _rainbowTimer = null;
  }

  Future<bool> canDraw() async {
    try {
      return await _channel.invokeMethod<bool>('overlayCanDraw') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> requestPermission() async {
    try {
      await _channel.invokeMethod('overlayRequest');
    } catch (_) {}
  }

  /// 打开 / 关闭悬浮窗。返回最终状态（无权限时为 false）。
  Future<bool> setEnabled(bool value) async {
    if (value) {
      if (!await canDraw()) {
        await requestPermission();
        enabled.value = false;
        return false;
      }
      try {
        await _channel.invokeMethod('overlayShow', {'text': '桌面歌词已开启'});
      } catch (_) {}
      enabled.value = true;
      return true;
    }
    try {
      await _channel.invokeMethod('overlayHide');
    } catch (_) {}
    enabled.value = false;
    return false;
  }

  /// 推送当前歌词行。未开启时直接忽略（零开销）。
  /// [sub] 为音译（罗马音 / 谐音），[trans] 为中文翻译，由原生按
  /// 双行 / 三行布局拼成多行文本。
  Future<void> update(
    String? text, {
    String? sub,
    String? trans,
  }) async {
    if (!enabled.value) return;
    try {
      await _channel.invokeMethod('overlayUpdate', {
        'text': text ?? '',
        'sub': sub ?? '',
        'trans': trans ?? '',
      });
    } catch (_) {}
  }

  /// 更新位置 / 宽度 / 颜色 / 字号 / 行数（滑杆实时生效，不重建窗口）。
  Future<void> configure({
    double? x,
    double? y,
    double? width,
    int? color,
    double? fontSize,
    int? lines,
    bool? lock,
  }) async {
    try {
      await _channel.invokeMethod('overlayConfig', {
        if (x != null) 'x': x,
        if (y != null) 'y': y,
        if (width != null) 'width': width,
        if (color != null) 'color': color,
        if (fontSize != null) 'fontSize': fontSize,
        if (lines != null) 'lines': lines,
        if (lock != null) 'lock': lock,
      });
    } catch (_) {}
  }

  /// 启动时按设置恢复。
  Future<void> restore(bool on) async {
    if (!on) return;
    if (await canDraw()) {
      try {
        await _channel.invokeMethod('overlayShow', {'text': '桌面歌词已开启'});
        enabled.value = true;
      } catch (_) {}
    }
  }
}
