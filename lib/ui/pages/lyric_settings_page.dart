import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../services/license_service.dart';
import '../../services/settings_store.dart';
import '../widgets/page_bg.dart';
import '../widgets/section_header.dart';
import 'lyric_status_page.dart';
import 'player_page.dart';

/// 歌词设置：字号 / 逐字歌词优先 / 状态栏歌词 / 网易云歌词状态栏。
class LyricSettingsPage extends StatelessWidget {
  const LyricSettingsPage({super.key});

  /// 开关卡片：标题 + 说明 + MiuixSwitch。
  Widget _switchCard(
    BuildContext context, {
    required String title,
    required String desc,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final colors = MiuixTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
      child: MiuixCard(
        onPressed: () => onChanged(!value),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              MiuixSwitch(value: value, onChanged: onChanged),
            ],
          ),
        ),
      ),
    );
  }

  Widget _entryRow(
    BuildContext context, {
    required String title,
    required String desc,
    required VoidCallback onTap,
  }) {
    final colors = MiuixTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
      child: MiuixCard(
        onPressed: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: colors.onSurfaceVariantActions,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsStore>();
    final colors = MiuixTheme.of(context).colors;
    final premium = LicenseService.instance.premium;

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        centerTitle: true,
        title: Text(
          '歌词设置',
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
          SectionHeader('歌词显示'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: MiuixCard(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '歌词字号',
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        for (final option in const [
                          (0, '小'),
                          (1, '中'),
                          (2, '大'),
                        ])
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () =>
                                    settings.setLyricSize(option.$1),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 10,
                                  ),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: settings.lyricSize == option.$1
                                        ? colors.primary
                                        : colors.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    option.$2,
                                    style: TextStyle(
                                      color: settings.lyricSize == option.$1
                                          ? colors.onPrimary
                                          : colors.onSurface,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (premium) ...[
            const SizedBox(height: 14),
            SectionHeader('歌词状态栏'),
            _entryRow(
              context,
              title: '状态栏歌词（悬浮窗版）',
              desc: '开启后歌词贴在状态栏显示，可调左右 / 上下 / 宽度 / 颜色',
              onTap: () => Navigator.of(
                context,
              ).push(appleRoute(const LyricStatusPage())),
            ),
            const SizedBox(height: 10),
            _switchCard(
              context,
              title: '歌词状态栏',
              desc: '状态栏没有歌词时，按歌名 / 歌手从网易云曲库搜索补全，'
                  '各音源歌曲都能显示状态栏歌词',
              value: settings.lyricStatusBarNetease,
              onChanged: (value) => settings.setLyricStatusBarNetease(value),
            ),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22),
              child: Text(
                '提示：歌词状态栏需要通知权限；锁屏界面由系统媒体控制样式决定，'
                '部分机型需展开通知才能看到歌词行。',
                style: TextStyle(
                  color: colors.onSurfaceVariantSummary,
                  fontSize: 11.5,
                  height: 1.6,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
