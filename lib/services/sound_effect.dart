import 'package:just_audio/just_audio.dart';

/// 声效预设：用 Android Equalizer 的分段增益近似（0~1 为 maxDecibels 的比例）。
class SoundPreset {
  const SoundPreset({
    required this.name,
    required this.description,
    required this.icon,
    required this.gains,
  });

  final String name;
  final String description;
  final String icon;

  /// 低频 → 高频曲线，按均衡器实际段数循环取样
  final List<double> gains;
}

const List<SoundPreset> kSoundPresets = [
  SoundPreset(
    name: '原声直出',
    description: '不做任何修饰，保留录音原貌',
    icon: 'tune',
    gains: [0, 0, 0, 0, 0],
  ),
  SoundPreset(
    name: '流行音乐',
    description: '饱满节奏与明亮高频',
    icon: 'music',
    gains: [0.45, 0.30, 0.10, 0.25, 0.40],
  ),
  SoundPreset(
    name: '清澈人声',
    description: '减轻低频遮蔽，突出演唱细节',
    icon: 'mic',
    gains: [0.05, 0.10, 0.55, 0.45, 0.30],
  ),
  SoundPreset(
    name: '听书增强',
    description: '削减低频轰鸣，突出对白与咬字',
    icon: 'book',
    gains: [0.0, 0.05, 0.50, 0.35, 0.20],
  ),
  SoundPreset(
    name: '摇滚重音',
    description: '强化鼓点冲击与吉他存在感',
    icon: 'rock',
    gains: [0.60, 0.45, 0.20, 0.40, 0.55],
  ),
  SoundPreset(
    name: '现场大厅',
    description: '保留清晰原声，加入大厅空间与尾音',
    icon: 'hall',
    gains: [0.30, 0.20, 0.15, 0.30, 0.50],
  ),
  SoundPreset(
    name: '震撼重低音',
    description: '强化低频厚度与鼓点量感',
    icon: 'bass',
    gains: [0.85, 0.65, 0.15, 0.10, 0.20],
  ),
];

/// 生效层：把预设映射到 just_audio 的 Android 均衡器。
class SoundEffectEngine {
  SoundEffectEngine._();

  /// 当前生效的均衡器实例。
  ///
  /// **不能跨播放器复用**：just_audio 的 `AndroidEqualizer` 绑定在具体的
  /// 音频会话上，把同一个实例塞给第二只 AudioPlayer 会让新播放器附加音效
  /// 失败甚至整体静音（旧实例被 A 的 dispose 回收后，B 这边就彻底哑掉）。
  /// 播放器重建时用 [freshEqualizer] 换一份新的，旧实例跟着旧播放器回收。
  static AndroidEqualizer _equalizer = AndroidEqualizer();

  static AndroidEqualizer get equalizer => _equalizer;

  /// 为新建的 AudioPlayer 取一份全新的均衡器实例。
  static AndroidEqualizer freshEqualizer() {
    _equalizer = AndroidEqualizer();
    return _equalizer;
  }

  /// 创建播放器时挂上（仅 Android 生效，其它平台自动忽略）。
  static AudioPipeline pipeline() =>
      AudioPipeline(androidAudioEffects: [equalizer]);

  static Future<void> apply(int presetIndex) async {
    final index = presetIndex.clamp(0, kSoundPresets.length - 1);
    await applyCurve(kSoundPresets[index].gains);
  }

  /// 按曲线写均衡器增益。ratio 支持 -1~1，实际 dB = ratio × 12。
  ///
  /// 不再用设备返回的 maxDecibels 换算：部分 ROM 报 ±15dB，但内部限制只有 6dB，
  /// 按 15 换算后再被裁掉，听感就是「拉了曲线没反应」。
  static const double curveRangeDb = 12;

  static Future<void> applyCurve(List<double> gains, {double scale = 1.0}) async {
    try {
      final params = await equalizer.parameters;
      final bands = params.bands;
      if (bands.isEmpty || gains.isEmpty) return;
      final maxDb = params.maxDecibels;
      final minDb = params.minDecibels;
      // 按频段中心位置取样，而不是 i % gains.length：
      // 5 段曲线映射到 10 段设备时，原来会把高频曲线套到中频上。
      for (var i = 0; i < bands.length; i++) {
        final t = bands.length == 1 ? 0.0 : i / (bands.length - 1);
        final pos = t * (gains.length - 1);
        final lo = pos.floor().clamp(0, gains.length - 1);
        final hi = (lo + 1).clamp(0, gains.length - 1);
        final v = gains[lo] + (gains[hi] - gains[lo]) * (pos - lo);
        final ratio = (v * scale).clamp(-1.0, 1.0);
        final db = (ratio * curveRangeDb).clamp(minDb, maxDb).toDouble();
        await bands[i].setGain(db);
      }
    } catch (_) {
      // 非 Android 平台 / 设备不支持均衡器：静默降级，不影响播放
    }
  }
}
