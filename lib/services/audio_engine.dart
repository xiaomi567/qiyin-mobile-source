import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import 'hx_tuning.dart';
import 'sound_effect.dart';

/// 栖音音频输出引擎：一条内置 DSP 链，挂在 just_audio 的 Android 音效管线上。
///
/// 链路：均衡器（品牌调音 / 手机调音 / 声效预设）
///       → 低频增强 → 声场展宽 → 响度补偿 → 系统输出。
///
/// Android 上优先走原生 `MiuAudioFx`（BassBoost / Virtualizer / LoudnessEnhancer，
/// 且均衡器按频点插值，不再被设备段数限制）；原生不可用时退回 just_audio 的
/// 均衡器 + 响度增强，保证任何平台都不至于「调了没声」。
class SaltFxEngine {
  SaltFxEngine._();

  static const String name = 'SP';
  static const String version = 'Audio Engine';
  static const String build = '3.0.0';

  /// 响度增强上限（dB）。
  static const double maxGainDb = 12;

  static const MethodChannel _fx = MethodChannel('com.miummusic.miu_music/audiofx');

  static AndroidLoudnessEnhancer _loudness = AndroidLoudnessEnhancer();

  static AndroidLoudnessEnhancer get loudness => _loudness;

  static bool enabled = true;
  static double gainDb = 0;
  static int presetIndex = 0;

  /// 品牌调音索引（0 = 不叠加，走声效预设）
  static int hxTuning = 0;

  /// 品牌调音强度（0~1），按比例缩放曲线
  static double hxStrength = 1.0;

  /// 满效阈值：滑块到 30% 就已经是「原品牌 / 原机型」的完整曲线，
  /// 30% 以上不再继续加量。
  ///
  /// 之前是线性映射（100% 才等于原厂），用户把滑块拉到 60% 听着还
  /// 比原机「淡」，只能一路拉满；现在 30% 即满效，再往上只是保持，
  /// 避免过度抬升把低频糊掉、高频刺耳。
  static const double hxFullAt = 0.30;

  /// 实际下发到 DSP 的强度（滑块 0~100% → 内部 0~1）
  static double get hxApplied =>
      (hxStrength / hxFullAt).clamp(0.0, 1.0).toDouble();

  /// 当前音频会话 id（原生 DSP 挂在这上面）
  static int sessionId = 0;

  /// 原生链路是否可用：可用时不再重复挂 just_audio 的均衡器。
  static bool _nativeOk = false;

  /// 创建播放器时挂上（仅 Android 生效，其它平台自动忽略）。
  ///
  /// **每次都要重新 new 一份音效实例**：just_audio 的 AndroidEqualizer /
  /// AndroidLoudnessEnhancer 是「一个实例绑一个音频会话」的，跨播放器复用
  /// 同一个实例时，旧播放器 dispose 会把效果从会话上摘掉，新播放器就会
  /// 静音甚至起播失败——表现正是「一次播放失败触发重建后，所有歌都放不了」。
  static AudioPipeline pipeline() {
    // 修复「PlatformException: Cannot initialize effect engine for ...」：
    // AndroidEqualizer / AndroidLoudnessEnhancer 在部分设备（车机 / 定制 ROM /
    // 无音频硬件的模拟器）上构造时就会向系统申请 effect engine，申请失败直接
    // 抛 PlatformException。该异常发生在 AudioPlayer 构造期，会中断起播、停在
    // 0:00 并弹「操作出了点小问题」。这里逐个安全创建，哪个失败就剔除哪个，
    // 全失败就退回无音效的空管线——宁可暂时没调音，也绝不让播放起不来。
    final effects = <AndroidAudioEffect>[];
    try {
      effects.add(SoundEffectEngine.freshEqualizer());
    } catch (_) {
      // 设备不支持均衡器：跳过
    }
    try {
      _loudness = AndroidLoudnessEnhancer();
      effects.add(_loudness);
    } catch (_) {
      // 设备不支持响度增强：跳过
    }
    return AudioPipeline(androidAudioEffects: effects);
  }

  /// 把原生 DSP 挂到当前音频会话上（播放器每次重建会话都要重挂）。
  static Future<void> attachSession(int? id) async {
    if (id == null || id <= 0) return;
    sessionId = id;
    try {
      await _fx.invokeMethod<void>('attach', {'sessionId': id});
      _nativeOk = true;
    } catch (_) {
      _nativeOk = false;
    }
    await _push();
  }

  /// 统一配置入口：开关 / 增益 / 声效预设 / 调音，一次做完。
  static Future<void> configure({
    bool? enabled,
    double? gainDb,
    int? presetIndex,
    int? hxTuning,
    double? hxStrength,
  }) async {
    if (enabled != null) SaltFxEngine.enabled = enabled;
    if (gainDb != null) SaltFxEngine.gainDb = gainDb.clamp(0.0, maxGainDb);
    if (presetIndex != null) {
      SaltFxEngine.presetIndex = presetIndex.clamp(0, kSoundPresets.length - 1);
    }
    if (hxTuning != null) {
      SaltFxEngine.hxTuning = hxTuning.clamp(0, hxTunings.length - 1);
    }
    if (hxStrength != null) {
      SaltFxEngine.hxStrength = hxStrength.clamp(0.0, 1.0).toDouble();
    }
    await _push();
  }

  /// 当前生效的曲线 / 硬件参数（调音优先于声效预设）。
  static List<double> get _curve {
    final brand = hxTuning;
    if (brand > 0) return hxTunings[brand].gains;
    return kSoundPresets[presetIndex].gains;
  }

  static HxTuning? get _tuning =>
      hxTuning > 0 ? hxTunings[hxTuning] : null;

  /// 基础响度：用户手动增益 + 调音自带的响度补偿（两者叠加，上限 12dB）。
  static double get _loudnessDb {
    final t = _tuning;
    final extra = t == null ? 0.0 : t.loudness * hxApplied;
    return (gainDb + extra).clamp(0.0, maxGainDb).toDouble();
  }

  static Future<void> _push() async {
    if (!enabled) {
      try {
        await SoundEffectEngine.equalizer.setEnabled(false);
        await loudness.setEnabled(false);
        if (_nativeOk) await _fx.invokeMethod<void>('apply', {'enabled': false});
      } catch (_) {}
      return;
    }

    final t = _tuning;
    final curve = _curve;
    final hasCurve = hxTuning > 0 ? hxApplied > 0.01 : presetIndex > 0;

    // 1) 原生链路：曲线 + 硬件低频 / 声场 / 响度
    if (_nativeOk) {
      try {
        await _fx.invokeMethod<void>('apply', {
          'enabled': true,
          'strength': hxApplied,
          'curve': curve,
          'bass': t?.bass ?? 0,
          'virtual': t?.virtual ?? 0,
          'loudness': _loudnessDb,
        });
        // 原生已经在跑，别让 just_audio 的均衡器再叠一遍（会双重染色 + 削顶）
        await SoundEffectEngine.equalizer.setEnabled(false);
        await loudness.setEnabled(false);
        return;
      } catch (_) {
        _nativeOk = false;
      }
    }

    // 2) 退回 just_audio：先开效果再写电平，否则部分 ROM 会把电平重置
    try {
      final eq = SoundEffectEngine.equalizer;
      if (hasCurve) {
        await eq.setEnabled(true);
        await SoundEffectEngine.applyCurve(
          curve,
          scale: hxTuning > 0 ? hxApplied : 1.0,
        );
      } else {
        await eq.setEnabled(false);
      }
      final db = _loudnessDb;
      await loudness.setTargetGain(db);
      await loudness.setEnabled(db > 0.05);
    } catch (_) {
      // 非 Android 平台 / 设备不支持音频效果：静默降级，不影响播放
    }
  }
}
