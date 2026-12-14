import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../../services/settings_store.dart';
import '../widgets/page_bg.dart';

/// 外观与显示：主题模式 + 自定义壁纸。
class AppearancePage extends StatefulWidget {
  const AppearancePage({super.key});

  @override
  State<AppearancePage> createState() => _AppearancePageState();
}

class _AppearancePageState extends State<AppearancePage> {
  bool _busy = false;

  /// 自选强调色的色相（0~360），默认品牌蓝。
  double _hue = 217;

  static const List<Color> _accentPresets = <Color>[
    Color(0xFF3482FF),
    Color(0xFF1F9D55),
    Color(0xFF0FA3A3),
    Color(0xFF7C5CFF),
    Color(0xFFB07CFF),
    Color(0xFFE0525E),
    Color(0xFFF0872D),
    Color(0xFFD9A400),
    Color(0xFF6B7280),
    Color(0xFFE85D9E),
  ];

  static Color _hueColor(double hue) =>
      HSLColor.fromAHSL(1, hue % 360, 0.62, 0.52).toColor();

  Future<void> _pickWallpaper() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final picked = await FilePicker.pickFile(
        dialogTitle: '选择壁纸',
        type: FileType.image,
      );
      final path = picked?.path;
      if (path == null || !mounted) return;
      // 复制到应用私有目录，避免相册原图被删后壁纸失效
      final dir = await getApplicationSupportDirectory();
      final ext = path.contains('.') ? path.split('.').last : 'jpg';
      final target = File(
        '${dir.path}/wallpaper_${DateTime.now().millisecondsSinceEpoch}.$ext',
      );
      await File(path).copy(target.path);
      if (!mounted) return;
      await context.read<SettingsStore>().setWallpaper(target.path);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('壁纸已应用')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('设置壁纸失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearWallpaper() async {
    await context.read<SettingsStore>().setWallpaper('');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已恢复默认背景')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsStore>();
    final colors = MiuixTheme.of(context).colors;
    final hasWallpaper =
        settings.wallpaperPath.isNotEmpty &&
        File(settings.wallpaperPath).existsSync();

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
          '外观与显示',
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
          MiuixSmallTitle('主题模式'),
          MiuixCard(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MiuixText(
                    '选择应用配色，立即生效',
                    style: MiuixTheme.of(context).textStyles.footnote2,
                    color: colors.onSurfaceVariantSummary,
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _Pill(
                        label: '浅色',
                        selected: settings.themeMode == ThemeMode.light,
                        onTap: () => settings.setThemeMode(ThemeMode.light),
                      ),
                      _Pill(
                        label: '深色',
                        selected: settings.themeMode == ThemeMode.dark,
                        onTap: () => settings.setThemeMode(ThemeMode.dark),
                      ),
                      _Pill(
                        label: '跟随系统',
                        selected: settings.themeMode == ThemeMode.system,
                        onTap: () => settings.setThemeMode(ThemeMode.system),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          MiuixSmallTitle('强调色'),
          MiuixCard(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MiuixText(
                    settings.accentMode == 'custom'
                        ? '固定使用选中的强调色，按钮、开关、选中态都会跟着变'
                        : '跟随当前歌曲封面自动取色：换歌时整套配色一起变',
                    style: MiuixTheme.of(context).textStyles.footnote2,
                    color: colors.onSurfaceVariantSummary,
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _Pill(
                        label: '跟随封面（动态取色）',
                        selected: settings.accentMode != 'custom',
                        onTap: () => settings.setAccentMode('cover'),
                      ),
                      _Pill(
                        label: '自选强调色',
                        selected: settings.accentMode == 'custom',
                        onTap: () => settings.setAccentMode('custom'),
                      ),
                    ],
                  ),
                  if (settings.accentMode == 'custom') ...[
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        for (final c in _accentPresets)
                          _ColorDot(
                            color: c,
                            selected: settings.accentColor == c.toARGB32(),
                            onTap: () => settings.setAccentColor(c.toARGB32()),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Text(
                          '自定义',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: colors.onSurfaceVariantSummary,
                          ),
                        ),
                        Expanded(
                          child: Slider(
                            value: _hue,
                            min: 0,
                            max: 360,
                            divisions: 72,
                            activeColor: _hueColor(_hue),
                            onChanged: (v) {
                              setState(() => _hue = v);
                            },
                            onChangeEnd: (v) => settings
                                .setAccentColor(_hueColor(v).toARGB32()),
                          ),
                        ),
                        Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: _hueColor(_hue),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: Colors.black.withValues(alpha: 0.08),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          MiuixSmallTitle('底部导航栏'),
          MiuixCard(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '不缩小底栏',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 3),
                        MiuixText(
                          settings.dockNoShrink
                              ? '底栏常驻展开，滑动页面也不会收成一个圆'
                              : '滑动页面时，底栏向左收成一个圆',
                          style: MiuixTheme.of(context).textStyles.footnote2,
                          color: colors.onSurfaceVariantSummary,
                        ),
                      ],
                    ),
                  ),
                  Switch.adaptive(
                    value: settings.dockNoShrink,
                    activeThumbColor: colors.primary,
                    onChanged: (v) => settings.setDockNoShrink(v),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          MiuixSmallTitle('自定义壁纸'),
          MiuixCard(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (hasWallpaper)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: ImageFiltered(
                          imageFilter: ui.ImageFilter.blur(
                            sigmaX: settings.wallpaperBlur,
                            sigmaY: settings.wallpaperBlur,
                          ),
                          child: Image.file(
                          File(settings.wallpaperPath),
                          height: 120,
                          width: double.infinity,
                          fit: BoxFit.cover,
                        ),
                        ),
                      ),
                    ),
                  MiuixText(
                    hasWallpaper
                        ? '当前已启用自定义壁纸，显示在「发现」页背景'
                        : '选择一张图片作为「发现」页背景，建议竖版浅色图',
                    style: MiuixTheme.of(context).textStyles.footnote2,
                    color: colors.onSurfaceVariantSummary,
                  ),
                  const SizedBox(height: 12),
                  if (hasWallpaper) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        const Text(
                          '模糊程度',
                          style: TextStyle(fontSize: 13),
                        ),
                        Expanded(
                          child: Slider(
                            value: settings.wallpaperBlur,
                            min: 0,
                            max: 30,
                            divisions: 30,
                            label: '${settings.wallpaperBlur.round()}',
                            onChanged: (v) => settings.setWallpaperBlur(v),
                          ),
                        ),
                        SizedBox(
                          width: 30,
                          child: Text(
                            '${settings.wallpaperBlur.round()}',
                            textAlign: TextAlign.end,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: Colors.grey,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    MiuixButton(
                      onPressed: _busy ? null : _clearWallpaper,
                      child: const Text('恢复默认'),
                    ),
                  ] else
                    MiuixButton(
                      onPressed: _busy ? null : _pickWallpaper,
                      child: const Text('选择图片'),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 强调色色块：选中时加一圈主色描边 + 勾。
class _ColorDot extends StatelessWidget {
  const _ColorDot({
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? Colors.white : Colors.black.withValues(alpha: 0.06),
            width: selected ? 3 : 1,
          ),
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: color.withValues(alpha: 0.45),
                    blurRadius: 10,
                    spreadRadius: 1,
                  ),
                ]
              : null,
        ),
        child: selected
            ? const Icon(Icons.check_rounded, size: 18, color: Colors.white)
            : null,
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? colors.primary : colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(18),
        ),
        child: MiuixText(
          label,
          style: MiuixTheme.of(context).textStyles.footnote2,
          color: selected ? colors.onPrimary : colors.onSurface,
        ),
      ),
    );
  }
}
