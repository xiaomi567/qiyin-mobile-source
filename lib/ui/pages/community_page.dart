import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../core/app_config.dart';
import '../../services/platform_service.dart';
import '../widgets/page_bg.dart';

/// 社区：加群交流 / 群号复制。
class CommunityPage extends StatelessWidget {
  const CommunityPage({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = MiuixTheme.of(context).colors;
    return Scaffold(
      backgroundColor: settingsPageBackground(context),
      appBar: AppBar(
        backgroundColor: settingsPageBackground(context),
        elevation: 0,
        centerTitle: true,
        title: Text(
          '社区',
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
          MiuixSmallTitle('社区'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: MiuixCard(
              onPressed: () async {
                final ok = await PlatformService.openUrl(AppConfig.groupUrl);
                if (!ok) {
                  await Clipboard.setData(
                    ClipboardData(text: AppConfig.groupUrl),
                  );
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('无法唤起浏览器，链接已复制')),
                  );
                }
              },
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                child: Row(
                  children: [
                    Icon(
                      Icons.groups_rounded,
                      size: 20,
                      color: colors.onSurfaceVariantSummary,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '加群交流：栖音交流群',
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.open_in_new_rounded,
                      size: 18,
                      color: colors.onSurfaceVariantActions,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            child: MiuixCard(
              onPressed: () async {
                await Clipboard.setData(
                  const ClipboardData(text: AppConfig.groupNo),
                );
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('群号 ${AppConfig.groupNo} 已复制')),
                );
              },
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                child: Row(
                  children: [
                    Icon(
                      Icons.tag_rounded,
                      size: 20,
                      color: colors.onSurfaceVariantSummary,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '群号：${AppConfig.groupNo}',
                        style: TextStyle(
                          color: colors.onSurface,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '复制',
                      style: TextStyle(
                        color: colors.primary,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
