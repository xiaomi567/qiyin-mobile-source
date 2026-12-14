import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../services/player_service.dart';
import '../../services/settings_store.dart';
import '../../services/sound_effect.dart';
import '../widgets/page_bg.dart';

/// 声效（声学调音）：预设卡片，选择后立即作用于播放。
class SoundEffectPage extends StatelessWidget {
  const SoundEffectPage({super.key});

  static const Map<String, IconData> _icons = {
    'tune': Icons.tune_rounded,
    'music': Icons.music_note_rounded,
    'mic': Icons.mic_rounded,
    'book': Icons.menu_book_rounded,
    'rock': Icons.electric_bolt_rounded,
    'hall': Icons.account_balance_rounded,
    'bass': Icons.graphic_eq_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsStore>();
    final colors = MiuixTheme.of(context).colors;
    final current = settings.soundEffect.clamp(0, kSoundPresets.length - 1);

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
          '声效',
          style: TextStyle(
            color: colors.onSurface,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 6, 18, 40),
        children: [
          Row(
            children: [
              Text(
                '声学调音',
                style: TextStyle(
                  color: colors.onSurface,
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  current == 0 ? '原声直出' : kSoundPresets[current].name,
                  style: TextStyle(
                    color: colors.primary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            current == 0 ? '未启用音效，点击卡片开启' : '已生效，切换卡片立即换风格',
            style: TextStyle(
              color: colors.onSurfaceVariantSummary,
              fontSize: 12.5,
            ),
          ),
          const SizedBox(height: 16),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 0.92,
            ),
            itemCount: kSoundPresets.length,
            itemBuilder: (context, index) {
              final preset = kSoundPresets[index];
              final selected = index == current;
              return GestureDetector(
                onTap: () async {
                  await settings.setSoundEffect(index);
                  if (!context.mounted) return;
                  await context.read<PlayerService>().applySoundEffect(index);
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('已切换声效：${preset.name}'),
                      duration: const Duration(seconds: 1),
                    ),
                  );
                },
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: colors.surfaceContainer,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: selected ? colors.primary : Colors.transparent,
                      width: 1.4,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x0A000000),
                        blurRadius: 10,
                        offset: Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: colors.primary.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          _icons[preset.icon] ?? Icons.tune_rounded,
                          size: 20,
                          color: colors.primary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        preset.name,
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        preset.description,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurfaceVariantSummary,
                          fontSize: 11.5,
                          height: 1.45,
                        ),
                      ),
                      const Spacer(),
                      if (selected)
                        Row(
                          children: [
                            Icon(
                              Icons.check_circle_rounded,
                              size: 13,
                              color: colors.primary,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '使用中',
                              style: TextStyle(
                                color: colors.primary,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
