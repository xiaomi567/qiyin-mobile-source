import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../services/settings_store.dart';
import '../widgets/page_bg.dart';

/// 音频输出：通路 / 位深 / 采样率。
class AudioOutputPage extends StatelessWidget {
  const AudioOutputPage({super.key});

  Future<void> _pick(
    BuildContext context, {
    required String title,
    required String current,
    required Map<String, String> options,
    required ValueChanged<String> onSelected,
  }) {
    final colors = MiuixTheme.of(context).colors;
    return showModalBottomSheet<void>(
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
                title,
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            for (final entry in options.entries)
              ListTile(
                dense: true,
                title: Text(
                  entry.value,
                  style: TextStyle(
                    color: entry.key == current
                        ? colors.primary
                        : colors.onSurface,
                    fontSize: 14,
                    fontWeight:
                        entry.key == current ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
                trailing: entry.key == current
                    ? Icon(Icons.check_rounded, size: 18, color: colors.primary)
                    : null,
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  onSelected(entry.key);
                },
              ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  Widget _optionRow(
    BuildContext context, {
    required String title,
    required String desc,
    required String value,
    required Map<String, String> options,
    required ValueChanged<String> onSelected,
  }) {
    final colors = MiuixTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
      child: MiuixCard(
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _pick(
            context,
            title: title,
            current: value,
            options: options,
            onSelected: onSelected,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        desc,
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
                  options[value] ?? value,
                  style: TextStyle(
                    color: colors.primary,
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
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsStore>();
    final colors = MiuixTheme.of(context).colors;

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        centerTitle: true,
        title: Text(
          '音频输出',
          style: TextStyle(color: colors.onSurface, fontSize: 17),
        ),
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded, color: colors.onSurface),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.only(top: 6, bottom: 40),
        children: [
          MiuixSmallTitle('输出参数'),
          _optionRow(
            context,
            title: '输出通道',
            desc: '选择 Android 音频输出通路',
            value: settings.outputChannel,
            options: const {
              'auto': '自动',
              'mono': '单声道',
              'stereo': '立体声',
            },
            onSelected: (v) => context
                .read<SettingsStore>()
                .setOutputOption('settings.outputChannel', v),
          ),
          _optionRow(
            context,
            title: '输出位深',
            desc: '指定输出 PCM 位深；自动则跟随音源和系统',
            value: settings.outputBitDepth,
            options: const {
              'auto': '自动',
              '16': '16bit',
              '24': '24bit',
              '32': '32bit',
            },
            onSelected: (v) => context
                .read<SettingsStore>()
                .setOutputOption('settings.outputBitDepth', v),
          ),
          _optionRow(
            context,
            title: '输出采样率',
            desc: '指定输出采样率；自动则跟随音源和系统',
            value: settings.outputSampleRate,
            options: const {
              'auto': '自动',
              '44100': '44100 Hz',
              '48000': '48000 Hz',
              '96000': '96000 Hz',
              '192000': '192000 Hz',
            },
            onSelected: (v) => context
                .read<SettingsStore>()
                .setOutputOption('settings.outputSampleRate', v),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 10, 22, 0),
            child: Text(
              '以上参数在音源与设备支持时生效；选择「自动」则跟随音源与系统。',
              style: TextStyle(
                color: colors.onSurfaceVariantSummary,
                fontSize: 11.5,
                height: 1.6,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
