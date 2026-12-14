import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../services/audio_engine.dart';
import '../../services/hx_tuning.dart';
import '../../services/player_service.dart';
import '../../services/settings_store.dart';
import '../widgets/page_bg.dart';

/// SP音频输出：均衡器 + 响度增强的 DSP 链，实时作用于播放。
class AudioEnginePage extends StatelessWidget {
  const AudioEnginePage({super.key});

  static const Map<String, String> _outputs = {
    'auto': '自动',
    'audiotrack': 'AudioTrack',
    'aaudio': 'AAudio',
    'opensl': 'OpenSL ES',
    'direct': '直通',
  };

  Future<void> _pickOutput(BuildContext context, SettingsStore settings) async {
    final colors = MiuixTheme.of(context).colors;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: colors.surfaceContainer,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Text(
                '输出通路',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            for (final entry in _outputs.entries)
              ListTile(
                dense: true,
                title: Text(
                  entry.value,
                  style: TextStyle(
                    color: entry.key == settings.engineOutput
                        ? colors.primary
                        : colors.onSurface,
                    fontSize: 14,
                    fontWeight: entry.key == settings.engineOutput
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                ),
                trailing: entry.key == settings.engineOutput
                    ? Icon(Icons.check_rounded, size: 18, color: colors.primary)
                    : null,
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  context.read<SettingsStore>().setEngineOutput(entry.key);
                },
              ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  Widget _chainChip(
    MiuixColors colors, {
    required IconData icon,
    required String label,
    required bool active,
  }) {
    final tint = active ? colors.primary : colors.onSurfaceVariantSummary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: active
            ? colors.primary.withValues(alpha: 0.12)
            : colors.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(11),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: tint),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: tint,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _infoRow(MiuixColors colors, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(color: colors.onSurfaceVariantSummary, fontSize: 13),
          ),
          const Spacer(),
          Text(
            value,
            style: TextStyle(
              color: colors.onSurface,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsStore>();
    final colors = MiuixTheme.of(context).colors;
    final on = settings.engineEnabled;
    final gain = settings.engineGain;
    final presetOn = settings.soundEffect > 0;
    final boostOn = gain > 0.05;

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded, color: colors.onSurface),
        ),
        title: Text(
          'SP音频输出',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 40),
        children: [
          // 引擎主卡
          Container(
            padding: const EdgeInsets.fromLTRB(18, 16, 16, 16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.lerp(colors.primary, Colors.black, 0.55)!,
                  Color.lerp(colors.primary, Colors.black, 0.28)!,
                  colors.primary,
                ],
              ),
              boxShadow: [
                BoxShadow(
                  color: colors.primary.withValues(alpha: 0.24),
                  blurRadius: 22,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.graphic_eq_rounded,
                        color: Colors.white,
                        size: 23,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Text(
                                'SP',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.4,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.22),
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: const Text(
                                  'OUTPUT',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            on ? '引擎运行中 · DSP 链已接管输出' : '引擎已关闭 · 音频直出',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.78),
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch.adaptive(
                      value: on,
                      activeTrackColor: Colors.white,
                      activeThumbColor: colors.primary,
                      onChanged: (value) async {
                        await settings.setEngineEnabled(value);
                        if (!context.mounted) return;
                        await context.read<PlayerService>().applyAudioEngine(
                              enabled: value,
                              gainDb: settings.engineGain,
                            );
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                // DSP 链路
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _chainChip(
                      colors,
                      icon: Icons.equalizer_rounded,
                      label: '均衡器',
                      active: on && (presetOn || settings.hxTuning > 0),
                    ),
                    Icon(Icons.chevron_right_rounded,
                        size: 15, color: Colors.white.withValues(alpha: 0.7)),
                    _chainChip(
                      colors,
                      icon: Icons.volume_up_rounded,
                      label: '响度增强',
                      active: on && boostOn,
                    ),
                    Icon(Icons.chevron_right_rounded,
                        size: 15, color: Colors.white.withValues(alpha: 0.7)),
                    _chainChip(
                      colors,
                      icon: Icons.speaker_rounded,
                      label: _outputs[settings.engineOutput] ?? '自动',
                      active: on,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          MiuixSmallTitle('响度增强'),
          MiuixCard(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        '增益',
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        gain <= 0.05 ? '关闭' : '+${gain.toStringAsFixed(1)} dB',
                        style: TextStyle(
                          color: on ? colors.primary : colors.onSurfaceVariantSummary,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    value: gain,
                    max: SaltFxEngine.maxGainDb,
                    divisions: 24,
                    label: '+${gain.toStringAsFixed(1)} dB',
                    onChanged: on ? (v) => settings.setEngineGain(v) : null,
                    onChangeEnd: on
                        ? (v) => context.read<PlayerService>().applyAudioEngine(
                              enabled: true,
                              gainDb: v,
                            )
                        : null,
                  ),
                  Text(
                    '按 Android LoudnessEnhancer 提升整体响度，0 dB 为不处理；'
                    '对已经压得很满的母带请不要加太多，容易削波。',
                    style: TextStyle(
                      color: colors.onSurfaceVariantSummary,
                      fontSize: 11.5,
                      height: 1.55,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              settings.hxTuning > 0
                  ? '均衡器当前跟随「栖音调音Pro」：${hxTunings[settings.hxTuning.clamp(0, hxTunings.length - 1)].name}'
                  : presetOn
                      ? '均衡器当前跟随「声效」：${settings.soundEffect} 号预设'
                      : '均衡器当前为原声直出；到「声效」或「栖音调音Pro」里选一个即可叠加',
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 11.5,
                height: 1.5,
              ),
            ),
          ),
          const SizedBox(height: 18),
          MiuixSmallTitle('输出通路'),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: MiuixCard(
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: on ? () => _pickOutput(context, settings) : null,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '音频通路',
                              style: TextStyle(
                                color: colors.onSurface,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'AAudio / AudioTrack 低延迟，直通则跳过系统混音',
                              style: TextStyle(
                                color: colors.onSurfaceVariantSummary,
                                fontSize: 12,
                                height: 1.45,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        _outputs[settings.engineOutput] ?? '自动',
                        style: TextStyle(
                          color: on ? colors.primary : colors.onSurfaceVariantSummary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 20,
                        color: colors.onSurfaceVariantSummary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          MiuixSmallTitle('引擎信息'),
          MiuixCard(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Column(
                children: [
                  _infoRow(
                    colors,
                    '引擎版本',
                    'SP Audio Output ${SaltFxEngine.version} · build ${SaltFxEngine.build}',
                  ),
                  Divider(height: 1, color: colors.surfaceContainerHighest),
                  _infoRow(colors, 'DSP 链路', '均衡器 → 响度增强 → 输出'),
                  Divider(height: 1, color: colors.surfaceContainerHighest),
                  _infoRow(
                    colors,
                    '位深 / 采样率',
                    '${settings.outputBitDepth == 'auto' ? '自动' : '${settings.outputBitDepth}bit'}'
                        ' · ${settings.outputSampleRate == 'auto' ? '跟随音源' : '${settings.outputSampleRate} Hz'}',
                  ),
                  Divider(height: 1, color: colors.surfaceContainerHighest),
                  _infoRow(colors, '生效范围', '本地与在线播放全部生效'),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
            child: Text(
              'SP音频输出为音频效果引擎：均衡器与响度增强均由 Android 系统音效接口实现，'
              '不支持时自动降级为直出，不会影响播放；输出通路为偏好设置，切换后下一首生效。',
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 11.5,
                height: 1.65,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
