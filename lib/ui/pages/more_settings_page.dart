import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';
import 'package:provider/provider.dart';

import '../../services/settings_store.dart';
import 'backup_page.dart';
import 'cache_page.dart';
import 'log_page.dart';
import '../widgets/page_bg.dart';
import '../widgets/section_header.dart';
import 'player_page.dart';

/// 更多设置：缓存 / 数据与日志。
class MoreSettingsPage extends StatefulWidget {
  const MoreSettingsPage({super.key});

  @override
  State<MoreSettingsPage> createState() => _MoreSettingsPageState();
}

class _MoreSettingsPageState extends State<MoreSettingsPage> {

  /// 入口行：图标 + 标题 + 右侧箭头。
  Widget _entryRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    String? trailing,
    required VoidCallback onTap,
  }) {
    final colors = MiuixTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
      child: MiuixCard(
        onPressed: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, size: 18, color: colors.primary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (trailing != null)
                Text(
                  trailing,
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 12.5,
                  ),
                ),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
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

    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        centerTitle: true,
        title: Text(
          '更多',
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
          SectionHeader('存储'),
          _entryRow(
            context,
            icon: Icons.storage_rounded,
            title: '缓存',
            trailing: '管理',
            onTap: () => Navigator.of(context).push(
              appleRoute(const CachePage()),
            ),
          ),
          const SizedBox(height: 14),
          SectionHeader('数据与日志'),
          _entryRow(
            context,
            icon: Icons.backup_outlined,
            title: '数据备份与恢复',
            onTap: () => Navigator.of(context).push(
              appleRoute(const BackupPage()),
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: MiuixCard(
              onPressed: () {
                final value = !settings.autoBackup;
                settings.setAutoBackup(value);
              },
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
                            '自动备份',
                            style: TextStyle(
                              color: colors.onSurface,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '每天自动备份一次音乐库与设置',
                            style: TextStyle(
                              color: colors.onSurfaceVariantSummary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    MiuixSwitch(
                      value: settings.autoBackup,
                      onChanged: (value) => settings.setAutoBackup(value),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          _entryRow(
            context,
            icon: Icons.description_outlined,
            title: '日志',
            onTap: () => Navigator.of(context).push(
              appleRoute(const LogPage()),
            ),
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: MiuixCard(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  '本播放器无广告。如果你喜欢这款音乐软件，愿意支持后续持续迭代开发，'
                  '欢迎赞助。所有赞助资金将用于服务器、音源接口、UI 设计与功能开发，'
                  '感谢每一份支持，你的鼓励是更新的动力。',
                  style: TextStyle(
                    color: colors.onSurfaceVariantSummary,
                    fontSize: 12.5,
                    height: 1.7,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
        ],
      ),
    );
  }
}
