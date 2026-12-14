import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/lyric_overlay.dart';
import '../../services/settings_store.dart';
import '../widgets/page_bg.dart';

/// 状态栏歌词（悬浮窗版）：开关 / 左右 / 上下 / 宽度 / 颜色。
class LyricStatusPage extends StatelessWidget {
  const LyricStatusPage({super.key});

  static const _colors = <int>[
    0xFFD96C5F,
    0xFFE0A060,
    0xFFA8C05A,
    0xFF5FBF7F,
    0xFF3FAF97,
    0xFF5AA9E6,
    0xFF7C7CE0,
    0xFF9B7CE0,
    0xFFDE96C6,
    0xFFE86A9B,
    0xFFE06C6C,
    0xFF5C5C5C,
    0xFFFFFFFF,
  ];

  Future<void> _toggle(BuildContext context, bool value) async {
    final settings = context.read<SettingsStore>();
    final ok = await LyricOverlay.instance.setEnabled(value);
    await settings.setLyricOverlay(ok);
    if (ok) {
      await LyricOverlay.instance.configure(
        x: settings.lyricX,
        y: settings.lyricY,
        width: settings.lyricWidth,
        color: settings.lyricColor,
        fontSize: settings.lyricOverlayFont,
        lines: settings.lyricOverlayLines,
      );
    }
    if (ok || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('需要「显示在其他应用上层」权限：授权后回来再打开')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsStore>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        centerTitle: false,
        title: Text(
          '状态栏歌词（悬浮窗版）',
          style: TextStyle(
            color: scheme.onSurface,
            fontSize: 19,
            fontWeight: FontWeight.w700,
          ),
        ),
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: Icon(Icons.arrow_back_rounded, color: scheme.onSurface),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 40),
        children: [
          _sectionLabel(context, '使用状态栏歌词'),
          Container(
            color: scheme.surface,
            child: SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 18),
              activeThumbColor: const Color(0xFFE0453A),
              value: settings.lyricOverlay,
              onChanged: (v) => _toggle(context, v),
              title: Text(
                '使用状态栏歌词',
                style: text.bodyLarge?.copyWith(fontSize: 15.5),
              ),
              subtitle: const Text('播放时在屏幕上方悬浮显示当前歌词，可拖动'),
            ),
          ),
          const SizedBox(height: 18),
          _sectionLabel(context, '字号与对照布局'),
          Container(
            color: scheme.surface,
            padding: const EdgeInsets.fromLTRB(18, 6, 18, 12),
            child: Column(
              children: [
                _slider(
                  context,
                  label: '字号',
                  value: settings.lyricOverlayFont,
                  min: 10,
                  max: 34,
                  onChanged: (v) {
                    settings.setLyricLayout(fontSize: v);
                    LyricOverlay.instance.configure(fontSize: v);
                  },
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 66,
                      child: Text(
                        '对照行数',
                        style: TextStyle(
                          color: scheme.onSurface,
                          fontSize: 14.5,
                        ),
                      ),
                    ),
                    for (final m in const [2, 3])
                      Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: ChoiceChip(
                          label: Text(m == 2 ? '双行' : '三行'),
                          selected: settings.lyricOverlayLines == m,
                          selectedColor: const Color(0xFFE0453A),
                          labelStyle: TextStyle(
                            color: settings.lyricOverlayLines == m
                                ? Colors.white
                                : scheme.onSurface,
                            fontSize: 13,
                          ),
                          onSelected: (_) {
                            settings.setLyricLayout(lines: m);
                            LyricOverlay.instance.configure(lines: m);
                          },
                        ),
                      ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '双行：原文 + 音译（没有音译时显示翻译）；'
                    '三行：原文 + 音译 + 中文翻译。'
                    '平台未提供音译时该行自动隐藏，不会出现空行。',
                    style: text.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.6,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _sectionLabel(context, '位置与宽度'),
          Container(
            color: scheme.surface,
            padding: const EdgeInsets.fromLTRB(18, 6, 18, 10),
            child: Column(
              children: [
                _slider(
                  context,
                  label: '左右调节',
                  value: settings.lyricX,
                  onChanged: (v) {
                    settings.setLyricLayout(x: v);
                    LyricOverlay.instance.configure(x: v);
                  },
                ),
                _slider(
                  context,
                  label: '上下调节',
                  value: settings.lyricY,
                  onChanged: (v) {
                    settings.setLyricLayout(y: v);
                    LyricOverlay.instance.configure(y: v);
                  },
                ),
                _slider(
                  context,
                  label: '宽度调节',
                  value: settings.lyricWidth,
                  min: 0.3,
                  onChanged: (v) {
                    settings.setLyricLayout(width: v);
                    LyricOverlay.instance.configure(width: v);
                  },
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text('锁定位置', style: text.bodyMedium),
                  subtitle: Text(
                    '开启后拖动不会移动歌词位置，避免误触',
                    style: text.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  value: settings.lyricOverlayLock,
                  onChanged: (v) {
                    settings.setLyricLayout(lock: v);
                    unawaited(
                      LyricOverlay.instance
                          .configure(lock: v)
                          .catchError((_) {}),
                    );
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _sectionLabel(context, '歌词颜色'),
          Container(
            color: scheme.surface,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
            child: Wrap(
              spacing: 16,
              runSpacing: 16,
              children: [
                for (final c in _colors)
                  _dot(
                    context,
                    color: Color(c),
                    selected: settings.lyricColor == c,
                    onTap: () {
                      LyricOverlay.instance.stopRainbow();
                      settings.setLyricLayout(color: c);
                      // 原生悬浮窗尚未就绪时会抛异常，不能让它打断点击回调
                      unawaited(
                        LyricOverlay.instance
                            .configure(color: c)
                            .catchError((_) {}),
                      );
                    },
                  ),
                _rainbowDot(
                  context,
                  settings,
                  selected: settings.lyricColor == 0,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
            child: Text(
              '调整会实时作用到悬浮歌词；悬浮窗本身也可以按住拖动。',
              style: text.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.6,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String value) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 8),
        child: Text(
          value,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 13,
          ),
        ),
      );

  Widget _slider(
    BuildContext context, {
    required String label,
    required double value,
    required ValueChanged<double> onChanged,
    double min = 0,
    double max = 1,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        SizedBox(
          width: 66,
          child: Text(
            label,
            style: TextStyle(color: scheme.onSurface, fontSize: 14.5),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              activeTrackColor: const Color(0xFFE0453A),
              inactiveTrackColor: const Color(0xFFE6E6EA),
              thumbColor: Colors.white,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9),
            ),
            child: Slider(
              min: min,
              max: max,
              value: value.clamp(min, max),
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }

  Widget _dot(
    BuildContext context, {
    required Color color,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? const Color(0xFFE0453A) : Colors.transparent,
            width: 2.5,
          ),
          boxShadow: selected
              ? null
              : [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.06),
                    blurRadius: 4,
                  ),
                ],
        ),
      ),
    );
  }

  Widget _rainbowDot(
    BuildContext context,
    SettingsStore settings, {
    bool selected = false,
  }) {
    return GestureDetector(
      onTap: () {
        // 取一个偏橙的渐变主色（与设计稿最后一颗「彩虹」对应）
        // color = 0 表示「五颜六色」模式，重启后自动恢复
        settings.setLyricLayout(color: 0);
        LyricOverlay.instance.startRainbow();
      },
      child: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? const Color(0xFFE0453A) : Colors.transparent,
            width: 2.5,
          ),
          gradient: const SweepGradient(
            colors: [
              Color(0xFFFF5E5E),
              Color(0xFFFFB25E),
              Color(0xFFFFF05E),
              Color(0xFF5EE08A),
              Color(0xFF5EC8FF),
              Color(0xFF8A5EFF),
              Color(0xFFFF5E5E),
            ],
          ),
        ),
      ),
    );
  }
}
